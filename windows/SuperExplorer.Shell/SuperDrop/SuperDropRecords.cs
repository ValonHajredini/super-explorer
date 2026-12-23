using System.Text.Json;
using System.Text.Json.Serialization;
using SuperExplorer.Core;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>
/// The files a paused transfer lives on (§13.5): next to the working folder's contents, <c>.list.json</c> (written once) and <c>.resume.json</c> (replaced atomically after the partial file was
/// <c>fsync</c>ed). The names start with a dot: a top-level item of the transfer never has a leading dot (§11.3 strips it), so a record can never be a file of the transfer.
/// </summary>
internal static class SuperDropHolderRecords
{
    public const string ListName = ".list.json", ProgressName = ".resume.json";
    private static readonly JsonSerializerOptions Json = new() { WriteIndented = false };

    public static void WriteList(string holder, SuperDropSavedList saved) => Replace(PathUtil.Combine(holder, ListName), JsonSerializer.SerializeToUtf8Bytes(saved, Json));

    public static void WriteProgress(string holder, SuperDropProgress progress) => Replace(PathUtil.Combine(holder, ProgressName), JsonSerializer.SerializeToUtf8Bytes(progress, Json));

    public static (SuperDropSavedList? List, SuperDropProgress? Progress) Read(string holder) =>
        (Load<SuperDropSavedList>(PathUtil.Combine(holder, ListName)), Load<SuperDropProgress>(PathUtil.Combine(holder, ProgressName)));

    private static T? Load<T>(string path) where T : class
    {
        try
        {
            var extended = PathUtil.Extended(path);
            if (!File.Exists(extended) || new FileInfo(extended).Length > 64 * 1024 * 1024) return null;
            return JsonSerializer.Deserialize<T>(File.ReadAllBytes(extended), Json);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { return null; }
    }

    /// <summary>Written beside, flushed, then renamed over: a crash leaves the old record or the new one, never half.</summary>
    internal static void Replace(string path, byte[] bytes)
    {
        var temporary = path + ".tmp";
        var extended = PathUtil.Extended(path);
        var extendedTemporary = PathUtil.Extended(temporary);
        using (var file = new FileStream(extendedTemporary, new FileStreamOptions { Mode = FileMode.Create, Access = FileAccess.Write, Share = FileShare.None }))
        {
            file.Write(bytes);
            file.Flush(true);
        }
        File.Move(extendedTemporary, extended, overwrite: true);
    }
}

/// <summary>What the sender writes when it sends the offer (§13.3, §13.6): enough to find the files again and to know what they were when the list was made.</summary>
internal sealed class SuperDropSavedSend
{
    [JsonPropertyName("version")] public int Version { get; set; } = 1;
    [JsonPropertyName("id")] public string Id { get; set; } = "";
    [JsonPropertyName("peer")] public string Peer { get; set; } = "";
    [JsonPropertyName("peerName")] public string PeerName { get; set; } = "";
    [JsonPropertyName("peerOS")] public string PeerOs { get; set; } = "";
    [JsonPropertyName("sources")] public List<string> Sources { get; set; } = [];
    [JsonPropertyName("offer")] public string Offer { get; set; } = "";
    [JsonPropertyName("parts")] public List<string> Parts { get; set; } = [];
    [JsonPropertyName("entries")] public List<SavedEntry> Entries { get; set; } = [];
    /// <summary>The receiver was seen to accept (§13.3): false = a break before the answer is seen.</summary>
    [JsonPropertyName("accepted")] public bool Accepted { get; set; }
    [JsonPropertyName("bytes")] public long Bytes { get; set; }
    [JsonPropertyName("contact")] public double Contact { get; set; }
    [JsonPropertyName("state")] public string State { get; set; } = "paused";
    [JsonPropertyName("created")] public double Created { get; set; }

    public sealed class SavedEntry
    {
        [JsonPropertyName("path")] public string Path { get; set; } = "";
        [JsonPropertyName("file")] public bool IsFile { get; set; }
        [JsonPropertyName("size")] public long Size { get; set; }
        [JsonPropertyName("disk")] public string DiskPath { get; set; } = "";
        [JsonPropertyName("stamp")] public long[]? Stamp { get; set; }
        [JsonPropertyName("fileId")] public string? FileId { get; set; }
    }

    public static SuperDropSavedSend From(SuperDropPrepared prepared, SuperDropId peer, string name, string os, IReadOnlyList<string> sources, DateTimeOffset now)
    {
        var parts = prepared.Parts.Select(p => System.Text.Encoding.UTF8.GetString(SuperDropMessages.Encode(p))).ToList();
        return new SuperDropSavedSend
        {
            Id = prepared.Offer.Id,
            Peer = peer.Text,
            PeerName = name,
            PeerOs = os,
            Sources = [.. sources],
            Offer = System.Text.Encoding.UTF8.GetString(SuperDropMessages.Encode(prepared.Offer)),
            Parts = parts,
            Created = now.ToUnixTimeMilliseconds() / 1000.0,
            Contact = now.ToUnixTimeMilliseconds() / 1000.0,
            Entries = prepared.Manifest.Entries.Select(e => new SavedEntry
            {
                Path = e.Entry.Path,
                IsFile = e.Entry.Kind == SuperDropEntryKind.File,
                Size = e.Entry.Kind == SuperDropEntryKind.File ? e.Entry.Size : 0,
                DiskPath = e.DiskPath,
                Stamp = e.Stamp is { } s ? [s.Size, s.WriteTime, s.Volume] : null,
                FileId = e.Stamp?.FileId.ToString("N"),
            }).ToList(),
        };
    }

    public SuperDropFileStamp? StampOf(int index) =>
        Entries[index].Stamp is { Length: 3 } s && Entries[index].FileId is { } id && Guid.TryParseExact(id, "N", out var guid) ? new SuperDropFileStamp(s[0], s[1], (uint)s[2], guid) : null;
}

/// <summary>The sender's records, one file per transfer in <c>&lt;user data&gt;\superdrop\outgoing\</c> (the app and the helper have their own folder names: two processes never write one file).</summary>
internal sealed class SuperDropOutgoingRecords
{
    private readonly string _folder;
    private static readonly JsonSerializerOptions Json = new() { WriteIndented = false };

    public SuperDropOutgoingRecords(string userDataFolder, string folderName = "outgoing") => _folder = Path.Combine(userDataFolder, "superdrop", folderName);

    private string FileFor(string id) => Path.Combine(_folder, SafeName(id) + ".json");
    private static string SafeName(string id) => new(id.Where(c => char.IsAsciiLetterOrDigit(c) || c == '-').Take(64).ToArray());

    public void Save(SuperDropSavedSend record)
    {
        Directory.CreateDirectory(_folder);
        SuperDropHolderRecords.Replace(FileFor(record.Id), JsonSerializer.SerializeToUtf8Bytes(record, Json));
    }

    public void Delete(string id)
    {
        try { File.Delete(FileFor(id)); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    public IReadOnlyList<SuperDropSavedSend> All()
    {
        var found = new List<SuperDropSavedSend>();
        if (!Directory.Exists(_folder)) return found;
        foreach (var file in Directory.EnumerateFiles(_folder, "*.json"))
        {
            try
            {
                var record = JsonSerializer.Deserialize<SuperDropSavedSend>(File.ReadAllBytes(file), Json);
                if (record is { Version: 1 } && record.Id.Length > 0 && SuperDropId.TryParse(record.Peer, out _) && record.Entries.Count > 0) found.Add(record);
                else File.Delete(file);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { }
        }
        return found;
    }
}

/// <summary>The ids of the transfers that were saved, and for whom: a late <c>resume</c> is answered <c>saved</c> (§13.4 rule 1). One line each (<c>id peer</c>), the last 200.</summary>
internal sealed class SuperDropFinishedStore(string userDataFolder)
{
    private readonly string _file = Path.Combine(userDataFolder, "superdrop", "finished.txt");

    public IReadOnlyList<string> Read()
    {
        try { return File.Exists(_file) ? File.ReadAllLines(_file) : []; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return []; }
    }

    public void Write(IReadOnlyList<string> lines)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(_file)!);
            SuperDropHolderRecords.Replace(_file, System.Text.Encoding.UTF8.GetBytes(string.Join('\n', lines)));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}
