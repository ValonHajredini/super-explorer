using System.Text.Json;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>One computer the person trusted or blocked (§14.10): its full ID, the name it had, since when.</summary>
public sealed class SuperDropTrustEntry
{
    public const int MaxNameLength = 80;

    public SuperDropId Id { get; }
    public string Name { get; internal set; }
    public DateTimeOffset Since { get; }
    /// <summary>§16.7: questions from this trusted computer are accepted without a card. Never for a blocked entry.</summary>
    public bool AcceptWithoutAsking { get; internal set; }
    /// <summary>§14.12: the computer's public key (65 bytes, X9.63), kept only when it hashes to <see cref="Id"/>.</summary>
    public byte[]? Key { get; private set; }

    public SuperDropTrustEntry(SuperDropId id, string name, DateTimeOffset since, bool acceptWithoutAsking = false, byte[]? key = null)
    {
        Id = id;
        Name = Stored(name);
        Since = since;
        AcceptWithoutAsking = acceptWithoutAsking;
        Key = Checked(key, id);
    }

    /// <summary>A name as it is kept: cleaned the way every name from the wire is, at most 80 characters.</summary>
    public static string Stored(string name)
    {
        var clean = SuperDropName.Clean(name);
        return clean.Length <= MaxNameLength ? clean : clean[..MaxNameLength];
    }

    /// <summary>The key only when it is the one the ID is the hash of.</summary>
    public static byte[]? Checked(byte[]? key, SuperDropId id) =>
        key is { Length: 65 } && key[0] == 4 && SuperDropId.FromPublicKey(key) == id ? key.ToArray() : null;

    /// <summary>Records a key proved on a line. True when the entry now holds it.</summary>
    public bool SetKey(byte[] candidate)
    {
        var ok = Checked(candidate, Id);
        if (ok is null) return false;
        Key = ok;
        return true;
    }

    internal void DropKeyAndSwitch() { Key = null; AcceptWithoutAsking = false; }
}

/// <summary>What reading the file found (§14.10).</summary>
public sealed record SuperDropTrustReading(SuperDropTrustBook Book, bool IsUnreadable, int LostEntries)
{
    /// <summary>Something the person has to be told: the lists are not what was saved.</summary>
    public bool IsDamaged => IsUnreadable || LostEntries > 0;
}

/// <summary>
/// The two lists (§14.10). A computer is in at most one; each list holds at most 2000. Reading is lenient: a damaged entry is dropped, a damaged
/// file is two empty lists - it never throws and never makes anybody trusted.
/// </summary>
public sealed class SuperDropTrustBook
{
    public const int MaxEntries = 2000;

    private readonly List<SuperDropTrustEntry> _trusted = [];
    private readonly List<SuperDropTrustEntry> _blocked = [];

    public IReadOnlyList<SuperDropTrustEntry> Trusted => _trusted;
    public IReadOnlyList<SuperDropTrustEntry> Blocked => _blocked;

    public SuperDropTrustBook() { }

    public SuperDropTrustBook(IEnumerable<SuperDropTrustEntry> trusted, IEnumerable<SuperDropTrustEntry> blocked)
    {
        _trusted.AddRange(trusted);
        _blocked.AddRange(blocked);
        Normalize();
    }

    /// <summary>No computer twice; a computer on both lists is blocked (the safer reading); a blocked entry holds no key and no switch.</summary>
    private void Normalize()
    {
        var seen = new HashSet<SuperDropId>();
        var blocked = _blocked.Where(e => seen.Add(e.Id)).Take(MaxEntries).ToList();
        var trusted = _trusted.Where(e => seen.Add(e.Id)).Take(MaxEntries).ToList();
        _blocked.Clear();
        _blocked.AddRange(blocked);
        _trusted.Clear();
        _trusted.AddRange(trusted);
        foreach (var e in _blocked) e.DropKeyAndSwitch();
    }

    public bool IsTrusted(SuperDropId id) => _trusted.Any(e => e.Id == id);
    public bool IsBlocked(SuperDropId id) => _blocked.Any(e => e.Id == id);
    public SuperDropTrustEntry? TrustedEntry(SuperDropId id) => _trusted.FirstOrDefault(e => e.Id == id);

    /// <summary>Both pressed "They match" (§14.5). Keeps the date of an earlier trust; a blocked computer is unblocked by it.</summary>
    public void Trust(SuperDropId id, string name, DateTimeOffset now, byte[]? key = null)
    {
        _blocked.RemoveAll(e => e.Id == id);
        if (TrustedEntry(id) is { } known)
        {
            known.Name = SuperDropTrustEntry.Stored(name);
            if (key is not null) known.SetKey(key);
        }
        else if (_trusted.Count < MaxEntries) _trusted.Add(new SuperDropTrustEntry(id, name, now, key: key));
    }

    /// <summary>§14.12: a key proved on an authenticated line for a computer that is trusted. True when the book changed.</summary>
    public bool NoteKey(SuperDropId id, byte[] key)
    {
        var entry = TrustedEntry(id);
        if (entry is null || (entry.Key is not null && entry.Key.AsSpan().SequenceEqual(key))) return false;
        return entry.SetKey(key);
    }

    public void StopTrusting(SuperDropId id) => _trusted.RemoveAll(e => e.Id == id);

    /// <summary>§16.7: nothing happens for a computer that is not trusted.</summary>
    public void SetAcceptWithoutAsking(SuperDropId id, bool on)
    {
        if (TrustedEntry(id) is { } e) e.AcceptWithoutAsking = on;
    }

    public void Block(SuperDropId id, string name, DateTimeOffset now)
    {
        _trusted.RemoveAll(e => e.Id == id);
        if (!IsBlocked(id) && _blocked.Count < MaxEntries) _blocked.Add(new SuperDropTrustEntry(id, name, now));
    }

    public void Unblock(SuperDropId id) => _blocked.RemoveAll(e => e.Id == id);

    /// <summary>A trusted computer that renames itself keeps its place (§14.9). True when something changed.</summary>
    public bool NoteName(SuperDropId id, string name)
    {
        var stored = SuperDropTrustEntry.Stored(name);
        if (TrustedEntry(id) is not { } e || e.Name == stored || stored.Length == 0) return false;
        e.Name = stored;
        return true;
    }

    /// <summary>§14.9: a computer that is NOT trusted but calls itself what a trusted one is called. Returns that trusted entry, or null.</summary>
    public SuperDropTrustEntry? Lookalike(SuperDropId id, string name)
    {
        if (IsTrusted(id)) return null;
        var key = NameKey(name);
        return key.Length == 0 ? null : _trusted.FirstOrDefault(e => NameKey(e.Name) == key);
    }

    /// <summary>The collision key of a cleaned name (§11.5).</summary>
    public static string NameKey(string name) => SuperDropNameKey.Of(SuperDropName.Clean(name));

    // --- JSON

    public string ToJson() => SuperDropStoreJson.Write(w =>
    {
        w.WriteStartObject();
        foreach (var (key, list) in new[] { ("trusted", _trusted), ("blocked", _blocked) })
        {
            w.WriteStartArray(key);
            foreach (var e in list)
            {
                w.WriteStartObject();
                w.WriteString("id", e.Id.Text);
                w.WriteString("name", e.Name);
                w.WriteNumber("since", SuperDropStoreJson.ToSeconds(e.Since));
                if (e.AcceptWithoutAsking) w.WriteBoolean("acceptWithoutAsking", true);
                if (e.Key is { } k) w.WriteString("key", Convert.ToHexString(k).ToLowerInvariant());
                w.WriteEndObject();
            }
            w.WriteEndArray();
        }
        w.WriteEndObject();
    });

    private static SuperDropTrustEntry? ReadEntry(JsonElement e)
    {
        if (e.ValueKind != JsonValueKind.Object) return null;
        if (!SuperDropId.TryParse(SuperDropStoreJson.Str(e, "id"), out var id)) return null;
        byte[]? key = null;
        if (SuperDropStoreJson.Str(e, "key") is { } hex)
        {
            try { key = Convert.FromHexString(hex); } catch (FormatException) { key = null; }
        }
        return new SuperDropTrustEntry(id!, SuperDropStoreJson.Str(e, "name") ?? "", SuperDropStoreJson.Seconds(SuperDropStoreJson.Num(e, "since")),
            SuperDropStoreJson.Bool(e, "acceptWithoutAsking") ?? false, key);
    }

    /// <summary>Reads a file; null or empty text is a missing file (two empty lists, nothing to report). Never throws.</summary>
    public static SuperDropTrustReading Read(string? json)
    {
        if (json is null) return new(new(), false, 0);
        var root = SuperDropStoreJson.Parse(json, out var doc);
        using (doc)
        {
            if (root is not { ValueKind: JsonValueKind.Object } obj) return new(new(), true, 0);
            var lists = new List<SuperDropTrustEntry>[2] { [], [] };
            var lost = 0;
            var names = new[] { "trusted", "blocked" };
            for (var i = 0; i < 2; i++)
            {
                if (!obj.TryGetProperty(names[i], out var arr) || arr.ValueKind == JsonValueKind.Null) continue;
                if (arr.ValueKind != JsonValueKind.Array) return new(new(), true, 0);
                foreach (var item in arr.EnumerateArray())
                {
                    if (ReadEntry(item) is { } entry) lists[i].Add(entry); else lost++;
                }
            }
            return new(new SuperDropTrustBook(lists[0], lists[1]), false, lost);
        }
    }
}

/// <summary>
/// Where the lists live. **The app writes; the login helper only reads** (<c>readOnly</c>). A damaged file is kept as a copy before the app writes over
/// it (once: the first evidence stays), so nothing is guessed and nothing is lost unseen (§14.10).
/// </summary>
public sealed class SuperDropTrustStore
{
    public const string Name = "superdrop-trust";
    public const string DamagedCopyName = "superdrop-trust.damaged";

    private readonly ISuperDropJsonFiles _files;
    public bool ReadOnly { get; }

    public SuperDropTrustStore(ISuperDropJsonFiles files, bool readOnly = false)
    {
        _files = files;
        ReadOnly = readOnly;
    }

    public SuperDropTrustReading Read() => SuperDropTrustBook.Read(_files.Read(Name));
    public SuperDropTrustBook Book() => Read().Book;

    /// <summary>Changes the lists and writes them. A read-only store changes and writes nothing.</summary>
    public SuperDropTrustBook Update(Action<SuperDropTrustBook> change)
    {
        var reading = Read();
        var book = reading.Book;
        if (ReadOnly) return book;
        var before = book.ToJson();
        change(book);
        if (book.ToJson() == before) return book;
        if (reading.IsDamaged && _files.Read(Name) is { } original && _files.Read(DamagedCopyName) is null) _files.Write(DamagedCopyName, original);
        _files.Write(Name, book.ToJson());
        return book;
    }
}

/// <summary>What a computer is allowed to do when it asks (§14.10–§14.11).</summary>
public readonly record struct SuperDropAdmission(SuperDropAdmissionKind Kind, int WaitSeconds = 0)
{
    public static readonly SuperDropAdmission Show = new(SuperDropAdmissionKind.Show);
    public static readonly SuperDropAdmission Blocked = new(SuperDropAdmissionKind.Blocked);
    public static SuperDropAdmission Limited(int waitSeconds) => new(SuperDropAdmissionKind.Limited, waitSeconds);
}

public enum SuperDropAdmissionKind { Show, Blocked, Limited }

/// <summary>How often strangers may ask (§14.8): 3 per computer, 12 in all, in any 600 seconds. Trusted computers are never limited. The clock is handed in.</summary>
public sealed class SuperDropStrangerLimits
{
    public const int PerComputer = 3, AllStrangers = 12, WindowSeconds = 600;

    private readonly object _lock = new();
    private readonly Dictionary<SuperDropId, List<DateTimeOffset>> _each = new();
    private readonly List<DateTimeOffset> _all = [];
    private readonly int _perComputer, _allMax;
    private readonly TimeSpan _window;

    public SuperDropStrangerLimits(int perComputer = PerComputer, int allStrangers = AllStrangers, int windowSeconds = WindowSeconds)
    {
        _perComputer = perComputer;
        _allMax = allStrangers;
        _window = TimeSpan.FromSeconds(windowSeconds);
    }

    /// <summary>A question from a stranger: records it and answers null, or says how many seconds until it may ask (nothing is recorded then).</summary>
    public int? Admit(SuperDropId id, DateTimeOffset now)
    {
        lock (_lock)
        {
            var cutoff = now - _window;
            _all.RemoveAll(d => d <= cutoff);
            foreach (var key in _each.Keys.ToList())
            {
                _each[key].RemoveAll(d => d <= cutoff);
                if (_each[key].Count == 0) _each.Remove(key);
            }
            var waits = new List<double>();
            if (_each.TryGetValue(id, out var mine) && mine.Count >= _perComputer) waits.Add((mine[0] + _window - now).TotalSeconds);
            if (_all.Count >= _allMax) waits.Add((_all[0] + _window - now).TotalSeconds);
            if (waits.Count > 0) return Math.Min(86400, Math.Max(1, (int)Math.Ceiling(waits.Max())));
            if (!_each.TryGetValue(id, out var list)) _each[id] = list = [];
            list.Add(now);
            _all.Add(now);
            return null;
        }
    }
}

/// <summary>
/// The one decision both the app and the helper take before a question or a pairing request is shown (§14.10): the mode of this network first
/// (a refusal looks like a limit, §16.4), blocked next, a trusted computer is let through, a stranger is counted.
/// </summary>
public sealed class SuperDropAdmitter
{
    public SuperDropTrustStore Store { get; }
    public SuperDropStrangerLimits Limits { get; }
    private readonly Func<DateTimeOffset> _clock;
    private readonly Func<SuperDropVisibility> _mode;

    public SuperDropAdmitter(SuperDropTrustStore store, Func<DateTimeOffset> clock, Func<SuperDropVisibility>? mode = null, SuperDropStrangerLimits? limits = null)
    {
        Store = store;
        Limits = limits ?? new SuperDropStrangerLimits();
        _clock = clock;
        _mode = mode ?? (() => SuperDropVisibility.Everyone);
    }

    /// <summary>§19.4: asked when a line comes up, before this computer says anything of itself. Nothing is counted. Show = go on.</summary>
    public SuperDropAdmission Peek(SuperDropId id)
    {
        var book = Store.Book();
        if (!SuperDropVisibilityGate.Allows(_mode(), id, book)) return SuperDropAdmission.Limited(SuperDropVisibilityGate.RefusalWaitSeconds);
        return book.IsBlocked(id) ? SuperDropAdmission.Blocked : SuperDropAdmission.Show;
    }

    public SuperDropAdmission Admit(SuperDropId id)
    {
        var book = Store.Book();
        if (!SuperDropVisibilityGate.Allows(_mode(), id, book)) return SuperDropAdmission.Limited(SuperDropVisibilityGate.RefusalWaitSeconds);
        if (book.IsBlocked(id)) return SuperDropAdmission.Blocked;
        if (book.IsTrusted(id)) return SuperDropAdmission.Show;
        return Limits.Admit(id, _clock()) is { } wait ? SuperDropAdmission.Limited(wait) : SuperDropAdmission.Show;
    }
}

/// <summary>The words of trust (§14), in one place for the app, the helper and the tests. Windows says "PC".</summary>
public static class SuperDropTrustText
{
    public static string CodeLine(string code, string computer) => $"Code {code} — check that {computer} shows the same";
    public static string AskThemLine(string code) => $"Ask them to check code {code}";
    public static string LookalikeWarning(string trustedName) => $"Not the {trustedName} you trust";
    public static string Mismatch(string computer) => $"The codes don’t match. Someone may be between you and {computer}. Nothing was trusted.";
    public static string PairingTimedOut(string computer) => $"Trusting {computer} timed out. Nothing was trusted.";
    public static string PairingFailed(string computer) => $"Trusting {computer} didn’t work. Nothing was trusted.";
    public static string WaitingForThem(string computer) => $"Waiting for {computer} to confirm…";
    public static string TrustedLine(string computer) => $"{computer} is now a computer you trust.";

    /// <summary>"OFFICE-PC isn’t taking more questions from you right now. Try again in 9 minutes."</summary>
    public static string Limited(string computer, int waitSeconds)
    {
        var minutes = Math.Max(1, (int)Math.Ceiling(waitSeconds / 60.0));
        var when = minutes == 1 ? "1 minute" : $"{minutes} minutes";
        return $"{computer} isn’t taking more questions from you right now. Try again in {when}.";
    }

    public static string RequestTitle(string computer) => $"{computer} wants to trust this PC";

    /// <summary>The extra lines of a question's notification: the check, the warning, the code. Never a preview of the file.</summary>
    public static IReadOnlyList<string> NotificationLines(SuperDropQuestionInfo question)
    {
        var lines = new List<string>();
        if (question.Trusted) lines.Add("A computer you trust");
        if (question.Lookalike.Length > 0) lines.Add(LookalikeWarning(question.Lookalike));
        if (question.Code.Length > 0 && !question.Trusted) lines.Add(CodeLine(question.Code, question.Sender));
        return lines;
    }
}
