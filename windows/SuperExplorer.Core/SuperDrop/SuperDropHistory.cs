using System.Text.Json;

namespace SuperExplorer.Core.SuperDrop;

public enum SuperDropDirection { Sent, Received }

public enum SuperDropOutcome { Sent, Received, Declined, NoAnswer, Cancelled, Failed }

/// <summary>One finished transfer in the history (§18.4). Paths and words only, never file contents. Local to this computer, never sent.</summary>
public sealed record SuperDropHistoryEntry
{
    public const int MaxNames = 50;

    /// <summary>The transfer's own ID (a second record of the same transfer replaces the first).</summary>
    public string Id { get; }
    public DateTimeOffset Date { get; }
    public SuperDropDirection Direction { get; }
    public SuperDropOutcome Outcome { get; }
    public string? PeerId { get; }
    /// <summary>The other computer's name as it was when the transfer ended.</summary>
    public string PeerName { get; }
    public IReadOnlyList<string> Names { get; }
    public long Size { get; }
    /// <summary>Failed: the reason in the words the transfer's row used.</summary>
    public string? Reason { get; }
    /// <summary>Where the top-level items are: a received item where it landed, a sent item where it was sent from.</summary>
    public IReadOnlyList<string> Paths { get; }

    public SuperDropHistoryEntry(string id, DateTimeOffset date, SuperDropDirection direction, SuperDropOutcome outcome, string? peerId, string peerName,
        IEnumerable<string> names, long size = 0, string? reason = null, IEnumerable<string>? paths = null)
    {
        Id = id;
        Date = date;
        Direction = direction;
        Outcome = outcome;
        PeerId = peerId;
        PeerName = SuperDropHistoryText.Plain(peerName);
        Names = names.Take(MaxNames).Select(SuperDropHistoryText.Plain).ToList();
        Size = Math.Max(0, size);
        Reason = reason is null ? null : SuperDropHistoryText.Plain(reason);
        Paths = (paths ?? []).Take(MaxNames).ToList();
    }

    /// <summary>2000-01-01 … 2200-01-01: anything else is no date.</summary>
    public static bool IsSaneDate(double seconds) => double.IsFinite(seconds) && seconds >= 946_684_800 && seconds <= 7_258_118_400;

    private static string OutcomeToken(SuperDropOutcome o) => o switch
    {
        SuperDropOutcome.NoAnswer => "noAnswer",
        _ => o.ToString().ToLowerInvariant(),
    };

    internal void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("id", Id);
        w.WriteNumber("date", Date.ToUnixTimeSeconds());
        w.WriteString("direction", Direction.ToString().ToLowerInvariant());
        w.WriteString("outcome", OutcomeToken(Outcome));
        if (PeerId is not null) w.WriteString("peerID", PeerId);
        w.WriteString("peerName", PeerName);
        w.WriteStartArray("names");
        foreach (var n in Names) w.WriteStringValue(n);
        w.WriteEndArray();
        w.WriteNumber("size", Size);
        if (Reason is not null) w.WriteString("reason", Reason);
        w.WriteStartArray("paths");
        foreach (var p in Paths) w.WriteStringValue(p);
        w.WriteEndArray();
        w.WriteEndObject();
    }

    private static IEnumerable<string> Strings(JsonElement e, string name) =>
        e.TryGetProperty(name, out var arr) && arr.ValueKind == JsonValueKind.Array ? arr.EnumerateArray().Where(x => x.ValueKind == JsonValueKind.String).Select(x => x.GetString()!) : [];

    internal static SuperDropHistoryEntry? Read(JsonElement e)
    {
        if (e.ValueKind != JsonValueKind.Object) return null;
        var id = SuperDropStoreJson.Str(e, "id");
        if (string.IsNullOrEmpty(id) || System.Text.Encoding.UTF8.GetByteCount(id) > 64) return null;
        if (SuperDropStoreJson.Num(e, "date") is not { } seconds || !IsSaneDate(seconds)) return null;
        var direction = SuperDropStoreJson.Str(e, "direction") switch { "sent" => (SuperDropDirection?)SuperDropDirection.Sent, "received" => SuperDropDirection.Received, _ => null };
        var outcome = SuperDropStoreJson.Str(e, "outcome") switch
        {
            "sent" => (SuperDropOutcome?)SuperDropOutcome.Sent, "received" => SuperDropOutcome.Received, "declined" => SuperDropOutcome.Declined,
            "noAnswer" => SuperDropOutcome.NoAnswer, "cancelled" => SuperDropOutcome.Cancelled, "failed" => SuperDropOutcome.Failed, _ => null,
        };
        if (direction is null || outcome is null) return null;
        return new(id, DateTimeOffset.FromUnixTimeSeconds((long)seconds), direction.Value, outcome.Value, SuperDropStoreJson.Str(e, "peerID"), SuperDropStoreJson.Str(e, "peerName") ?? "",
            Strings(e, "names"), (long)(SuperDropStoreJson.Num(e, "size") ?? 0), SuperDropStoreJson.Str(e, "reason"), Strings(e, "paths"));
    }
}

/// <summary>The history one program writes (the app, or the login helper): bounded to the last 100.</summary>
public sealed class SuperDropHistoryFile
{
    public const int MaxEntries = 100;
    private List<SuperDropHistoryEntry> _entries = [];

    public IReadOnlyList<SuperDropHistoryEntry> Entries => _entries;
    /// <summary>Clear History: everything of either program dated at or before this is not shown.</summary>
    public DateTimeOffset? ClearedAt { get; set; }

    /// <summary>Adds (or replaces, by transfer ID) an entry; keeps the newest <see cref="MaxEntries"/>.</summary>
    public void Record(SuperDropHistoryEntry entry)
    {
        _entries.RemoveAll(e => e.Id == entry.Id);
        _entries.Add(entry);
        Bound();
    }

    private void Bound()
    {
        if (_entries.Count <= MaxEntries) return;
        var keep = _entries.Select((e, i) => (e, i)).OrderByDescending(x => x.e.Date).ThenByDescending(x => x.i).Take(MaxEntries).Select(x => x.i).Order().ToList();
        _entries = keep.Select(i => _entries[i]).ToList();
    }

    public string ToJson() => SuperDropStoreJson.Write(w =>
    {
        w.WriteStartObject();
        w.WriteStartArray("entries");
        foreach (var e in _entries) e.Write(w);
        w.WriteEndArray();
        if (ClearedAt is { } c) w.WriteNumber("clearedAt", c.ToUnixTimeSeconds());
        w.WriteEndObject();
    });

    /// <summary>A damaged entry is dropped, never the whole file; a damaged file is an empty history. Never throws.</summary>
    public static SuperDropHistoryFile FromJson(string? json)
    {
        var file = new SuperDropHistoryFile();
        var root = SuperDropStoreJson.Parse(json, out var doc);
        using (doc)
        {
            if (root is not { ValueKind: JsonValueKind.Object } obj) return file;
            if (obj.TryGetProperty("entries", out var arr) && arr.ValueKind == JsonValueKind.Array)
            {
                var seen = new HashSet<string>();
                foreach (var item in arr.EnumerateArray())
                    if (SuperDropHistoryEntry.Read(item) is { } entry && seen.Add(entry.Id)) file._entries.Add(entry);
                file.Bound();
            }
            if (SuperDropStoreJson.Num(obj, "clearedAt") is { } c && SuperDropHistoryEntry.IsSaneDate(c)) file.ClearedAt = DateTimeOffset.FromUnixTimeSeconds((long)c);
        }
        return file;
    }
}

/// <summary>
/// Where the history lives. Two programs, two files: the app writes <c>superdrop-history</c>, the login helper <c>superdrop-history-helper</c>; both read
/// both, and the person sees <see cref="Merged"/> (§18.4).
/// </summary>
public sealed class SuperDropHistoryStore
{
    public const string AppName = "superdrop-history", HelperName = "superdrop-history-helper";

    private readonly ISuperDropJsonFiles _files;
    private readonly bool _isApp;

    public SuperDropHistoryStore(ISuperDropJsonFiles files, bool isApp)
    {
        _files = files;
        _isApp = isApp;
    }

    private string OwnName => _isApp ? AppName : HelperName;

    public SuperDropHistoryFile Own() => SuperDropHistoryFile.FromJson(_files.Read(OwnName));

    public void Record(SuperDropHistoryEntry entry)
    {
        var file = Own();
        file.Record(entry);
        _files.Write(OwnName, file.ToJson());
    }

    /// <summary>Clear History: the app empties its own file and marks the moment in it; the helper's older entries are then not shown. A program never writes the other's file.</summary>
    public void Clear(DateTimeOffset now)
    {
        var file = new SuperDropHistoryFile();
        if (_isApp) file.ClearedAt = now;
        _files.Write(OwnName, file.ToJson());
    }

    /// <summary>Both files, newest first, at most 100. The same transfer ID in both is shown once (the newer record). What was cleared stays out.</summary>
    public IReadOnlyList<SuperDropHistoryEntry> Merged()
    {
        var app = SuperDropHistoryFile.FromJson(_files.Read(AppName));
        var helper = SuperDropHistoryFile.FromJson(_files.Read(HelperName));
        return Merge(app.Entries, helper.Entries, app.ClearedAt);
    }

    public static IReadOnlyList<SuperDropHistoryEntry> Merge(IEnumerable<SuperDropHistoryEntry> a, IEnumerable<SuperDropHistoryEntry> b, DateTimeOffset? clearedAt = null)
    {
        var byId = new Dictionary<string, SuperDropHistoryEntry>();
        foreach (var e in a.Concat(b))
            if (!byId.TryGetValue(e.Id, out var old) || old.Date < e.Date) byId[e.Id] = e;
        return byId.Values.Where(e => clearedAt is not { } c || e.Date > c)
            .OrderByDescending(e => e.Date).ThenByDescending(e => e.Id, StringComparer.Ordinal).Take(SuperDropHistoryFile.MaxEntries).ToList();
    }
}

/// <summary>The words of the history (§18.4). Windows says "Show in Explorer".</summary>
public static class SuperDropHistoryText
{
    public const string ShowButton = "Show in Explorer";
    public const string Gone = "Gone";
    public const string ClearTitle = "Clear the Super Drop history?";
    public const string ClearDetail = "This removes the list on this computer. Files that were sent or received are not touched.";
    public const string ClearButton = "Clear History";

    /// <summary>One line of text: control and bidi characters out, at most 120 characters (a name comes from the other computer).</summary>
    public static string Plain(string text) => SuperDropNotificationText.OneLine(text, 120);

    public static string Outcome(SuperDropHistoryEntry e) => e.Outcome switch
    {
        SuperDropOutcome.Sent => "Sent",
        SuperDropOutcome.Received => "Received",
        SuperDropOutcome.Declined => "Declined",
        SuperDropOutcome.NoAnswer => "No answer",
        SuperDropOutcome.Cancelled => "Cancelled",
        _ => string.IsNullOrEmpty(e.Reason) ? "Failed" : $"Failed — {e.Reason}",
    };

    /// <summary>"Report.pdf" / "Photos and 2 more".</summary>
    public static string What(SuperDropHistoryEntry e)
    {
        if (e.Names.Count == 0) return "Nothing";
        return e.Names.Count > 1 ? $"{e.Names[0]} and {e.Names.Count - 1} more" : e.Names[0];
    }

    /// <summary>"Report.pdf" or "Photos and 2 more · 1.2 GB".</summary>
    public static string Summary(SuperDropHistoryEntry e) => e.Size > 0 ? $"{What(e)} · {SuperDropSizeText.Format(e.Size)}" : What(e);

    /// <summary>"To ANNA-PC" / "From ANNA-PC".</summary>
    public static string Peer(SuperDropHistoryEntry e)
    {
        var name = e.PeerName.Length == 0 ? "another computer" : e.PeerName;
        return e.Direction == SuperDropDirection.Sent ? $"To {name}" : $"From {name}";
    }
}

/// <summary>What Show in Explorer does for one entry (§18.4): the items that are still there, and where.</summary>
public sealed record SuperDropShowPlan(string? Folder, IReadOnlyList<string> Selected, int Missing)
{
    public bool IsPossible => Folder is not null;
    public bool AllGone => Folder is null;

    /// <summary>The folder of the first item that is still there, with the items in that folder selected. The disk is asked through <paramref name="exists"/>.</summary>
    public static SuperDropShowPlan Make(SuperDropHistoryEntry entry, Func<string, bool> exists)
    {
        var there = new List<string>();
        var gone = 0;
        foreach (var path in entry.Paths) { if (exists(path)) there.Add(path); else gone++; }
        if (there.Count == 0) return new(null, [], gone);
        var folder = ParentOf(there[0]);
        return new(folder, there.Where(p => string.Equals(ParentOf(p), folder, StringComparison.OrdinalIgnoreCase)).ToList(), gone);
    }

    private static string ParentOf(string path)
    {
        var trimmed = path.TrimEnd('\\', '/');
        var i = trimmed.LastIndexOfAny(['\\', '/']);
        return i <= 0 ? trimmed : trimmed[..i];
    }
}
