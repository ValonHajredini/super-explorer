using System.Security.Cryptography;
using System.Text;

namespace SuperExplorer.Core.SuperDrop;

public enum SuperDropGovernorDecision { Hold, Add, DropLast }

/// <summary>
/// How many lines one transfer uses at once (§15.4), decided by measuring and never by a guess about the network. Pure: the clock (seconds) and the numbers are handed in.
/// Begin with one line. After <c>startAfter</c> seconds, if files that nobody began are left and what is left would still take longer than <c>minRemaining</c> seconds at the speed
/// measured, add a line. <c>interval</c> seconds after each added line compare the speed with the speed just before: grown by at least <c>minGain</c> (10 %) keep it (and add the next one while the
/// same conditions hold, up to <c>maxLines</c>); else take that line away and settle (until <see cref="Reset"/>). Taking a line away never loses a file (§15.5).
/// </summary>
public sealed class SuperDropLineGovernor(int maxLines = 4, double startAfter = 0.5, double interval = 1.0, double minGain = 0.10, double minRemaining = 1.0)
{
    private readonly int _max = Math.Clamp(maxLines, 1, 4);
    private double? _begin;
    private double _markTime;
    private long _markBytes;
    private double _rateBefore;
    private bool _testing;

    public int MaxLines => _max;
    /// <summary>A line was taken away because it did not help: nothing is added any more.</summary>
    public bool Settled { get; private set; }

    /// <summary>Start measuring again (a better road came or one went): a line count that was right for the old road says nothing about the new one.</summary>
    public void Reset(double now, long bytes)
    {
        Settled = false;
        _testing = false;
        _begin = now;
        _markTime = now;
        _markBytes = bytes;
        _rateBefore = 0;
    }

    /// <summary>Called about every 0.25 s while the files go out. <paramref name="lines"/>: lines carrying the transfer now. <paramref name="bytes"/>: all bytes sent so far on every line.</summary>
    public SuperDropGovernorDecision Tick(double now, int lines, long bytes, int unstartedFiles, long remainingBytes)
    {
        if (_begin is null) Reset(now, bytes);
        if (_max <= 1) return SuperDropGovernorDecision.Hold;
        var elapsed = now - _markTime;
        var rate = elapsed > 0 ? (bytes - _markBytes) / elapsed : 0;
        if (_testing)
        {
            if (elapsed < interval) return SuperDropGovernorDecision.Hold;
            _testing = false;
            if (rate >= _rateBefore * (1 + minGain)) return Add(now, lines, rate, bytes, unstartedFiles, remainingBytes);
            Settled = true;
            _markTime = now;
            _markBytes = bytes;
            return SuperDropGovernorDecision.DropLast;
        }
        if (Settled) return SuperDropGovernorDecision.Hold;
        if (lines == 1 && now - (_begin ?? now) < startAfter) return SuperDropGovernorDecision.Hold;
        if (lines > 1 && elapsed < interval) return SuperDropGovernorDecision.Hold;
        return Add(now, lines, rate, bytes, unstartedFiles, remainingBytes);
    }

    private SuperDropGovernorDecision Add(double now, int lines, double rate, long bytes, int unstarted, long remaining)
    {
        if (lines >= _max || unstarted < 1 || rate <= 0)
        {
            _markTime = now;
            _markBytes = bytes;
            return SuperDropGovernorDecision.Hold;
        }
        if (remaining / rate < minRemaining) return SuperDropGovernorDecision.Hold; // a transfer that is nearly over gains nothing from one more connection
        _rateBefore = rate;
        _testing = true;
        _markTime = now;
        _markBytes = bytes;
        return SuperDropGovernorDecision.Add;
    }

    /// <summary>The caller reports the moment a line really came up (the connection takes a moment), so the window starts there.</summary>
    public void LineAdded(double now, long bytes)
    {
        _markTime = now;
        _markBytes = bytes;
    }
}

/// <summary>
/// The files of one transfer that no line has begun (§15.4): every line takes the next one when it is free, so a fast line carries more files than a slow one and no file is sent twice.
/// A file a lost line had under way goes back and is taken first. Thread-safe.
/// </summary>
public sealed class SuperDropWorkList
{
    private readonly object _lock = new();
    private readonly bool[] _isFile;
    private readonly HashSet<int> _skipped = [];
    private readonly List<int> _givenBack = [];
    private int _next;

    /// <summary><c>isFile[i]</c>: the list's entry <c>i</c> is a file; the work is the files from <paramref name="first"/> on (a resumed transfer starts there).</summary>
    public SuperDropWorkList(IReadOnlyList<bool> isFile, int first = 0)
    {
        _isFile = isFile.ToArray();
        _next = Math.Max(0, first);
    }

    public int? Take()
    {
        lock (_lock)
        {
            if (_givenBack.Count > 0)
            {
                var back = _givenBack[0];
                _givenBack.RemoveAt(0);
                return back;
            }
            while (_next < _isFile.Length && (!_isFile[_next] || _skipped.Contains(_next))) _next++;
            return _next < _isFile.Length ? _next++ : null;
        }
    }

    /// <summary>A line was lost with <paramref name="index"/> under way: it is taken again, before the others (§15.5).</summary>
    public void GiveBack(int index)
    {
        lock (_lock)
        {
            if (_givenBack.Contains(index)) return;
            _givenBack.Add(index);
            _givenBack.Sort();
        }
    }

    /// <summary>The receiver will not take this file (§13.6): it is not sent.</summary>
    public void Skip(int index) { lock (_lock) _skipped.Add(index); }

    /// <summary>Files nobody has begun (what the governor asks).</summary>
    public int Unstarted
    {
        get
        {
            lock (_lock)
            {
                var count = _givenBack.Count;
                for (var i = _next; i < _isFile.Length; i++) if (_isFile[i] && !_skipped.Contains(i)) count++;
                return count;
            }
        }
    }

    public bool IsEmpty => Unstarted == 0;
}

/// <summary>What a transfer's first receiving session offers an extra line (§15.2). Called on the extra line's own context.</summary>
public interface ISuperDropLaneHost { }

public enum SuperDropJoinKind { Joined, Refused }

public readonly record struct SuperDropJoinResult(SuperDropJoinKind Kind, ISuperDropLaneHost? Host = null, int Lane = 0);

/// <summary>
/// Who may join which transfer (§15.2): a transfer is registered when its receiver says <c>accept</c>, with the ID of the computer it was agreed with and a token only the two computers know.
/// A join is checked here and nowhere else. Wrong transfer, wrong computer, wrong token, no lane free, a finished transfer: all the same answer on the wire (<c>error unknown</c>) and nothing is written.
/// </summary>
public sealed class SuperDropLaneRegistry
{
    public const int MaxLines = 4;
    private sealed class Entry
    {
        public required string Token;
        public required SuperDropId Peer;
        public required ISuperDropLaneHost Host;
        public HashSet<int> Used = [0];
        public int Cap = MaxLines;
    }

    private readonly object _lock = new();
    private readonly Dictionary<string, Entry> _entries = new(StringComparer.Ordinal);

    public void Register(string id, string token, SuperDropId peer, ISuperDropLaneHost host, int cap = MaxLines)
    {
        lock (_lock) _entries[id] = new Entry { Token = token, Peer = peer, Host = host, Cap = Math.Clamp(cap, 1, MaxLines) };
    }

    /// <summary>The transfer is over (finished, cancelled, paused): no line joins it any more. Only the session that registered it may take it away (a newer line may have taken it over, §13.7).</summary>
    public void Unregister(string id, ISuperDropLaneHost host)
    {
        lock (_lock) if (_entries.TryGetValue(id, out var e) && ReferenceEquals(e.Host, host)) _entries.Remove(id);
    }

    public SuperDropJoinResult Join(string id, string token, SuperDropId peer)
    {
        lock (_lock)
        {
            if (!_entries.TryGetValue(id, out var e) || e.Peer != peer || !SameToken(e.Token, token) || e.Cap <= 1) return new(SuperDropJoinKind.Refused);
            for (var lane = 1; lane < e.Cap; lane++)
            {
                if (e.Used.Contains(lane)) continue;
                e.Used.Add(lane);
                return new(SuperDropJoinKind.Joined, e.Host, lane);
            }
            return new(SuperDropJoinKind.Refused);
        }
    }

    /// <summary>The token a line shows against the one that was handed out: every byte is looked at whatever the first difference is (§15.3).</summary>
    public static bool SameToken(string expected, string shown)
    {
        var a = Encoding.UTF8.GetBytes(expected);
        var b = Encoding.UTF8.GetBytes(shown);
        var padded = new byte[a.Length];
        Array.Copy(b, padded, Math.Min(b.Length, a.Length));
        return CryptographicOperations.FixedTimeEquals(a, padded) & a.Length == b.Length;
    }

    /// <summary>An extra line ended: its lane may be used again.</summary>
    public void Leave(string id, int lane, ISuperDropLaneHost host)
    {
        lock (_lock) if (_entries.TryGetValue(id, out var e) && ReferenceEquals(e.Host, host)) e.Used.Remove(lane);
    }

    /// <summary>Lines in use for a transfer, the first included.</summary>
    public int Count(string id) { lock (_lock) return _entries.TryGetValue(id, out var e) ? e.Used.Count : 0; }

    /// <summary>A fresh line token: 32 lower-case hex digits from the random source handed in (§15.3).</summary>
    public static string NewToken(ISuperDropRandom? random = null)
    {
        var bytes = new byte[16];
        (random ?? SuperDropSystemRandom.Instance).Fill(bytes);
        return Convert.ToHexStringLower(bytes);
    }
}

/// <summary>The words about what an offer holds (§9.4), shared by the question card and the notification. Every name is the sender's text and is reduced to a plain name here.</summary>
public static class SuperDropOfferText
{
    /// <summary>A name from the sender as a plain name: the last '/' component, controls and overrides removed, leading dots removed, "File" for nothing, at most 255 bytes.</summary>
    public static string SafeName(string raw)
    {
        var slash = raw.LastIndexOf('/');
        var text = slash >= 0 ? raw[(slash + 1)..] : raw;
        return SuperDropNameRules.Mac.Component(text, true).Name;
    }

    /// <summary>"a file" for one file, else "1,000 items" (files plus folders).</summary>
    public static string What(SuperDropMessage.Offer offer) => offer.IsOneFile ? "a file" : Formatting.ItemCount(offer.ItemCount);

    /// <summary>The title of the question: "“Maya’s PC” wants to send you 1,000 items".</summary>
    public static string Question(string sender, SuperDropMessage.Offer offer) => $"“{sender}” wants to send you {What(offer)}";

    public static IReadOnlyList<(string Name, bool IsFolder)> TopNames(SuperDropMessage.Offer offer) => offer.Items.Select(i => (SafeName(i.Name), i.IsFolder)).ToList();

    /// <summary>"Photos, notes.txt and 5 more": at most <paramref name="limit"/> names.</summary>
    public static string NameList(SuperDropMessage.Offer offer, int limit = 3)
    {
        var names = TopNames(offer).Select(n => n.Name).ToList();
        var shown = string.Join(", ", names.Take(limit));
        var more = Math.Max(0, offer.Top - Math.Min(limit, names.Count));
        return more == 0 ? shown : $"{shown} and {more} more";
    }

    /// <summary>"2 links were not sent", or null when the sender left none out (§9.9).</summary>
    public static string? Links(int count) => count switch { < 1 => null, 1 => "1 link was not sent", _ => $"{count} links were not sent" };

    /// <summary>What one name stands for in a sentence after the transfer: the name of the one thing that was picked, else "3 items".</summary>
    public static string Label(SuperDropMessage.Offer offer) => offer.Top == 1 ? SafeName(offer.Name) : Formatting.ItemCount(offer.Top);
}
