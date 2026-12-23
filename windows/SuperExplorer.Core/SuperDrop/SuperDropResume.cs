using System.Text.Json.Serialization;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>What a transfer whose line broke needs to go on (§13): the numbers, as constants; the clock is always handed in.</summary>
public static class SuperDropResume
{
    /// <summary>After this long without contact both sides say so and ask the person (§13.8).</summary>
    public static readonly TimeSpan ContactLimit = TimeSpan.FromHours(24);
    /// <summary>A held transfer whose last contact is older than this is removed at launch whatever the person chose (§13.5).</summary>
    public static readonly TimeSpan KeepLimit = TimeSpan.FromDays(30);
    /// <summary>A ping goes out this often once the transfer is accepted; a line silent for <see cref="DeadSeconds"/> is dead (§13.2).</summary>
    public const double PingSeconds = 5, DeadSeconds = 15;
    public const double MinimumRetrySeconds = 5;
    public static readonly IReadOnlyList<double> BackoffSeconds = [5, 10, 20, 40, 60];
    /// <summary>The record of progress is replaced at the latest after this many seconds / bytes of data (§13.5).</summary>
    public const double RecordSeconds = 5;
    public const long RecordBytes = 32L * 1024 * 1024;
    /// <summary>With resume agreed, an unanswered question stays open this long (§9.6 stays 120 s without it); the answer time itself is the receiver's.</summary>
    public const int AnswerSeconds = 120;

    /// <summary>The wait before attempt number <paramref name="attempt"/> (0 = the first retry), in seconds.</summary>
    public static double RetryDelay(int attempt) => BackoffSeconds[Math.Clamp(attempt, 0, BackoffSeconds.Count - 1)];

    /// <summary>The sender's progress after a <c>have</c> (§13.4 rule 5): the sizes of the file entries before <c>next</c> that count (pass 0 for folders, links and skipped files), plus <c>at</c>.</summary>
    public static long BytesAfterHave(IReadOnlyList<long> sizes, int next, long at)
    {
        long total = 0;
        for (var i = 0; i < sizes.Count && i < next; i++) total = unchecked(total + sizes[i]);
        return unchecked(total + at);
    }

    public static bool IsExpired(DateTimeOffset contact, DateTimeOffset now, TimeSpan? limit = null) => now - contact >= (limit ?? ContactLimit);
}

/// <summary>What the receiver writes once, when the person says yes (<c>list.json</c> in the holder): the offer and the list as they came (§13.5).</summary>
public sealed class SuperDropSavedList
{
    [JsonPropertyName("version")] public int Version { get; set; } = 1;
    [JsonPropertyName("id")] public string Id { get; set; } = "";
    /// <summary>The sender's ID text (<c>XXXXXXXX-…</c>).</summary>
    [JsonPropertyName("peer")] public string Peer { get; set; } = "";
    [JsonPropertyName("peerName")] public string PeerName { get; set; } = "";
    [JsonPropertyName("peerOS")] public string PeerOs { get; set; } = "";
    [JsonPropertyName("destination")] public string Destination { get; set; } = "";
    /// <summary>The <c>offer</c> message and the <c>list</c> parts, as the control JSON the sender sent.</summary>
    [JsonPropertyName("offer")] public string Offer { get; set; } = "";
    [JsonPropertyName("parts")] public List<string> Parts { get; set; } = [];
    [JsonPropertyName("created")] public double Created { get; set; }
}

/// <summary>What the receiver replaces now and then while data arrives (<c>resume.json</c>): how far the transfer is on disk (§13.5).</summary>
public sealed class SuperDropProgress
{
    [JsonPropertyName("version")] public int Version { get; set; } = 1;
    [JsonPropertyName("id")] public string Id { get; set; } = "";
    /// <summary>The list index of the first file entry that is not whole and checked (or the number of entries).</summary>
    [JsonPropertyName("next")] public int Next { get; set; }
    /// <summary>How many of that file's own bytes are on disk.</summary>
    [JsonPropertyName("at")] public long At { get; set; }
    /// <summary>List indices of the files that will not be taken (§13.6).</summary>
    [JsonPropertyName("skipped")] public List<int> Skipped { get; set; } = [];
    /// <summary><c>[index, size]</c>: the files whose size was changed by a <c>change</c> (§13.6).</summary>
    [JsonPropertyName("sizes")] public List<List<long>> Sizes { get; set; } = [];
    /// <summary>The last contact with the sender, seconds since 1970.</summary>
    [JsonPropertyName("contact")] public double Contact { get; set; }
    /// <summary><c>paused</c> or <c>noContact</c>: what the person has been told.</summary>
    [JsonPropertyName("state")] public string State { get; set; } = "paused";
}

/// <summary>Where the receiver stands, worked out from the record and the disk: what it reports in <c>have</c> (§13.4).</summary>
public sealed record SuperDropReconciled(int Next, long At, int FilesDone, long Bytes, long Expected);

/// <summary>The rules that decide where a held transfer goes on, pure: the disk is asked through the function handed in (the size of a file entry that is on disk, null = not there).</summary>
public static class SuperDropResumeRules
{
    public const int KeepVersion = 1;

    /// <summary>
    /// The offer and the list from the control JSON that was saved, the sizes the person's <c>change</c> altered put on top. Null when anything is not what it was (§13.5).
    /// </summary>
    public static (SuperDropMessage.Offer Offer, SuperDropList List)? Rebuild(SuperDropSavedList saved, IReadOnlyList<IReadOnlyList<long>> sizes, SuperDropNameRules rules, int destinationLength)
    {
        var decoded = SuperDropMessages.Decode(System.Text.Encoding.UTF8.GetBytes(saved.Offer));
        if (decoded.Message is not SuperDropMessage.Offer offer || offer.Id != saved.Id) return null;
        var list = new SuperDropList(offer, rules, destinationLength);
        foreach (var text in saved.Parts)
        {
            if (SuperDropMessages.Decode(System.Text.Encoding.UTF8.GetBytes(text)).Message is not SuperDropMessage.ListPart part || part.Id != saved.Id) return null;
            if (list.Add(part.Part, part.Entries, part.Last) is not null) return null;
        }
        if (!list.IsComplete) return null;
        foreach (var pair in sizes)
        {
            if (pair.Count != 2 || pair[0] is < 0 or > int.MaxValue) return null;
            list.ChangeSize((int)pair[0], pair[1]);
        }
        return (offer, list);
    }

    /// <summary>
    /// Work out what is on disk (§13.4): the files before <c>progress.Next</c> must be there with the listed size, else the first one that is not is where it goes on; the file
    /// at <c>next</c> keeps as many bytes as the record says and the disk has (never more than its own bytes). <paramref name="sizeOnDisk"/> reads a size with <c>lstat</c> and never opens anything.
    /// </summary>
    public static SuperDropReconciled Reconcile(SuperDropList list, SuperDropProgress progress, Func<SuperDropPlannedEntry, long?> sizeOnDisk)
    {
        var skipped = progress.Skipped.ToHashSet();
        var next = Math.Max(0, Math.Min(progress.Next, list.Count));
        long expected = 0;
        int? firstMissing = null;
        var entries = list.Entries;
        for (var i = 0; i < entries.Count; i++)
        {
            var entry = entries[i];
            if (entry.Entry.Kind != SuperDropEntryKind.File || skipped.Contains(i)) continue;
            expected += entry.Entry.StreamSize;
            if (firstMissing is not null) continue;
            if (i < next && sizeOnDisk(entry) != entry.Entry.Size) firstMissing = i;
        }
        long at = 0;
        if (firstMissing is { } missing) next = missing;
        else
        {
            while (next < entries.Count && (entries[next].Entry.Kind != SuperDropEntryKind.File || skipped.Contains(next))) next++;
            if (next < entries.Count)
            {
                var entry = entries[next];
                var onDisk = sizeOnDisk(entry) ?? 0;
                at = Math.Max(0, Math.Min(progress.At, Math.Min(entry.Entry.Size, onDisk)));
            }
        }
        var done = 0;
        long bytes = 0;
        for (var i = 0; i < entries.Count && i < next; i++)
        {
            if (entries[i].Entry.Kind != SuperDropEntryKind.File || skipped.Contains(i)) continue;
            done++;
            bytes += entries[i].Entry.StreamSize;
        }
        return new SuperDropReconciled(next, at, done, bytes + at, expected);
    }

    /// <summary>Does a working folder belong to a transfer that may still go on (§13.5)? A valid record, a computer ID, and a contact not older than the limit.</summary>
    public static bool Keeps(SuperDropSavedList? saved, SuperDropProgress? progress, DateTimeOffset now) =>
        saved is { Version: KeepVersion } && progress is { Version: KeepVersion } && progress.Id == saved.Id && SuperDropId.TryParse(saved.Peer, out _)
        && now - DateTimeOffset.FromUnixTimeMilliseconds((long)(progress.Contact * 1000)) < SuperDropResume.KeepLimit;
}

/// <summary>What a file was when the list was made, and what it is now (§13.6).</summary>
public readonly record struct SuperDropStamp(long Size, long MtimeNs, long Device, ulong Inode);

/// <summary>The rule of §13.6, pure: has the file changed since the list was made? A stamp that was never taken (no time, no file number) is judged by its size alone.</summary>
public static class SuperDropChangeRule
{
    public static bool Changed(SuperDropStamp listed, SuperDropStamp now)
    {
        if (listed.Size != now.Size) return true;
        if (listed.MtimeNs == 0 && listed.Inode == 0) return false;
        return listed.MtimeNs != now.MtimeNs || listed.Device != now.Device || listed.Inode != now.Inode;
    }
}

/// <summary>Who may resume what (§13.4 rule 1): the answer to <c>resume {id}</c> on a line whose certificate showed a computer.</summary>
public enum SuperDropResumeAnswerKind
{
    /// <summary>The transfer is held for this computer: go on (<c>have</c>).</summary>
    Proceed,
    /// <summary>No such transfer for this computer: <c>error unknown</c>, nothing is said of why.</summary>
    Unknown,
    /// <summary>This process is not the one that holds it: <c>error later</c>, the sender stays paused and tries again.</summary>
    Later,
    /// <summary>The transfer was finished: <c>saved</c>.</summary>
    Saved,
}

/// <summary>The receiving computer's memory of the transfers it holds: who may continue which one. The held record is whatever the session keeps (<typeparamref name="THeld"/>); thread-safe.</summary>
public sealed class SuperDropReceiveBook<THeld> where THeld : class
{
    public const int FinishedLimit = 200;
    private readonly object _lock = new();
    private readonly Dictionary<string, (THeld Held, SuperDropId Peer)> _held = new(StringComparer.Ordinal);
    private readonly List<string> _finished = [];
    private readonly HashSet<string> _elsewhere = new(StringComparer.Ordinal);
    private readonly Dictionary<string, Action> _closers = new(StringComparer.Ordinal);
    private bool _unknownIsLater;

    /// <summary>NB8 (§15.2): the transfers that take extra lines, and who may join them.</summary>
    public SuperDropLaneRegistry Lines { get; } = new();

    public void Add(string id, SuperDropId peer, THeld held) { lock (_lock) _held[id] = (held, peer); }

    public THeld? Held(string id) { lock (_lock) return _held.TryGetValue(id, out var h) ? h.Held : null; }

    public void Remove(string id) { lock (_lock) { _held.Remove(id); _closers.Remove(id); } }

    /// <summary>A transfer was finished: <c>saved</c> is its answer from now on. Returns the list of finished ids to persist (<c>id peer</c> lines).</summary>
    public IReadOnlyList<string> MarkFinished(string id, SuperDropId peer)
    {
        lock (_lock)
        {
            _held.Remove(id);
            _closers.Remove(id);
            _finished.RemoveAll(f => f.StartsWith(id + " ", StringComparison.Ordinal));
            _finished.Add(id + " " + peer.Text);
            if (_finished.Count > FinishedLimit) _finished.RemoveRange(0, _finished.Count - FinishedLimit);
            return _finished.ToList();
        }
    }

    public void RestoreFinished(IEnumerable<string> lines) { lock (_lock) { _finished.Clear(); _finished.AddRange(lines.TakeLast(FinishedLimit)); } }

    /// <summary>For the login helper: an id this process does not hold is answered <c>later</c> (the app may hold it), never <c>unknown</c> (§13.4).</summary>
    public void AnswerUnknownAsLater(bool on = true) { lock (_lock) _unknownIsLater = on; }

    public void NoteElsewhere(IEnumerable<string> ids) { lock (_lock) foreach (var id in ids) _elsewhere.Add(id); }

    /// <summary>Only the computer the transfer was agreed with may continue it: every other ID gets the answer a transfer that never existed would get.</summary>
    public (SuperDropResumeAnswerKind Kind, THeld? Held) Answer(string id, SuperDropId peer)
    {
        lock (_lock)
        {
            if (_held.TryGetValue(id, out var h)) return h.Peer == peer ? (SuperDropResumeAnswerKind.Proceed, h.Held) : (SuperDropResumeAnswerKind.Unknown, null);
            if (_finished.Contains(id + " " + peer.Text)) return (SuperDropResumeAnswerKind.Saved, null);
            if (_elsewhere.Contains(id) || _unknownIsLater) return (SuperDropResumeAnswerKind.Later, null);
            return (SuperDropResumeAnswerKind.Unknown, null);
        }
    }

    /// <summary>A new line carries transfer <paramref name="id"/> (§13.7): <paramref name="close"/> lets go of it when a still newer one takes over. Returns what lets go of the line that carried it before.</summary>
    public Action? TakeOver(string id, Action close)
    {
        lock (_lock)
        {
            _closers.TryGetValue(id, out var old);
            _closers[id] = close;
            return old;
        }
    }

    public void Detach(string id) { lock (_lock) _closers.Remove(id); }
}
