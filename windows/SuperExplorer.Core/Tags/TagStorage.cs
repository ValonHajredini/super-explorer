namespace SuperExplorer.Core;

public enum TagReadStatus
{
    /// <summary>Read; <see cref="TagRead.Tags"/> is empty for a file with no tags.</summary>
    Ok,
    /// <summary>The file's drive keeps no alternate data streams.</summary>
    UnsupportedDrive,
    Missing,
    /// <summary>The stream is not our text: never rewritten.</summary>
    Unreadable,
    /// <summary>No permission, or in use.</summary>
    Denied,
}

public sealed record TagRead(TagReadStatus Status, IReadOnlyList<FileTag> Tags)
{
    public static readonly TagRead None = new(TagReadStatus.Ok, []);
    public bool IsOk => Status == TagReadStatus.Ok;
}

public enum TagWriteStatus { Done, UnsupportedDrive, ReadOnly, Missing, Denied }

/// <summary>The drive a file is on, for the sentence that says it cannot keep tags.</summary>
public sealed record TagVolume(string Root, string? Label, string? FileSystem, bool KeepsTags);

/// <summary>
/// Where a file's tags are kept: the real one is an NTFS alternate data stream (<c>SuperExplorer.Shell.TagFiles</c>); tests use a fake.
/// Blocking: call off the UI thread. A read of a file with no stream is <see cref="TagRead.None"/>, never an error.
/// </summary>
public interface ITagFiles
{
    TagRead Read(string path);
    /// <summary>Writes exactly these tags; an empty list removes the stream.</summary>
    TagWriteStatus Write(string path, IReadOnlyList<FileTag> tags);
    TagVolume VolumeOf(string path);
}

/// <summary>What changed on one file: the list before and after. Undo / redo write them back, but only on a file that still holds what the edit left.</summary>
public sealed record TagChange(string Path, IReadOnlyList<FileTag> Before, IReadOnlyList<FileTag> After);

public sealed record TagApplyResult(IReadOnlyList<TagChange> Changes, IReadOnlyList<TagFailure> Failures, IReadOnlyList<string> Unchanged);

public enum TagRestoreStatus { Done, ChangedSince, Failed }

public static class TagWriter
{
    /// <summary>
    /// Applies the edit to every path: a read-modify-write per file (so a tag the editor does not show survives). A file that cannot be
    /// written is a <see cref="TagFailure"/> in plain terms; the others are still done. A file whose tags the edit leaves as they are is in
    /// <see cref="TagApplyResult.Unchanged"/>.
    /// </summary>
    public static TagApplyResult Apply(ITagFiles files, TagEditOp op, IEnumerable<string> paths, Func<string, TagColor> colorOf,
        CancellationToken cancel = default)
    {
        var changes = new List<TagChange>();
        var failures = new List<TagFailure>();
        var unchanged = new List<string>();
        foreach (var path in paths)
        {
            cancel.ThrowIfCancellationRequested();
            var read = files.Read(path);
            if (!read.IsOk)
            {
                failures.Add(Failure(files, path, read.Status));
                continue;
            }
            var after = op.Apply(read.Tags, colorOf);
            if (TagEdit.Equal(read.Tags, after))
            {
                unchanged.Add(path);
                continue;
            }
            var status = files.Write(path, after);
            if (status == TagWriteStatus.Done) changes.Add(new TagChange(path, read.Tags, after));
            else failures.Add(Failure(files, path, status));
        }
        return new TagApplyResult(changes, failures, unchanged);
    }

    /// <summary>Puts one file back to <c>Before</c> (undo) or <c>After</c> (redo), only when it still holds what the other side left.</summary>
    public static TagRestoreStatus Restore(ITagFiles files, TagChange change, bool undo, out TagFailure? failure)
    {
        failure = null;
        var read = files.Read(change.Path);
        if (!read.IsOk)
        {
            failure = Failure(files, change.Path, read.Status);
            return read.Status == TagReadStatus.Missing ? TagRestoreStatus.ChangedSince : TagRestoreStatus.Failed;
        }
        var expected = undo ? change.After : change.Before;
        if (!TagEdit.Equal(read.Tags, expected)) return TagRestoreStatus.ChangedSince;
        var status = files.Write(change.Path, undo ? change.Before : change.After);
        if (status == TagWriteStatus.Done) return TagRestoreStatus.Done;
        failure = Failure(files, change.Path, status);
        return TagRestoreStatus.Failed;
    }

    private static TagFailure Failure(ITagFiles files, string path, TagReadStatus status)
    {
        if (status == TagReadStatus.UnsupportedDrive) return Unsupported(files, path);
        return new TagFailure(path, status switch
        {
            TagReadStatus.Missing => TagFailureKind.Missing,
            TagReadStatus.Unreadable => TagFailureKind.Unreadable,
            _ => TagFailureKind.Other,
        });
    }

    private static TagFailure Failure(ITagFiles files, string path, TagWriteStatus status)
    {
        if (status == TagWriteStatus.UnsupportedDrive) return Unsupported(files, path);
        return new TagFailure(path, status switch
        {
            TagWriteStatus.ReadOnly => TagFailureKind.ReadOnly,
            TagWriteStatus.Missing => TagFailureKind.Missing,
            _ => TagFailureKind.Other,
        });
    }

    private static TagFailure Unsupported(ITagFiles files, string path)
    {
        var volume = files.VolumeOf(path);
        return new TagFailure(path, TagFailureKind.UnsupportedDrive, string.IsNullOrWhiteSpace(volume.Label) ? volume.Root : $"{volume.Label} ({volume.Root.TrimEnd('\\')})", volume.FileSystem);
    }
}

/// <summary>Which file systems keep alternate data streams: the rule behind "this drive can't keep tags".</summary>
public static class TagSupport
{
    /// <summary>NTFS and ReFS do; FAT, FAT32, exFAT, CDFS, UDF and most network shares answer no. An unknown name answers null (ask the volume).</summary>
    public static bool? ForFileSystem(string? name) => name?.Trim().ToUpperInvariant() switch
    {
        "NTFS" or "REFS" => true,
        "FAT" or "FAT32" or "EXFAT" or "CDFS" or "UDF" or "FAT12" or "FAT16" => false,
        _ => null,
    };
}

/// <summary>
/// "Files tagged X": which files wear a tag, found without walking the disks. A name → paths index (what the app has tagged or seen), kept in
/// <c>settings\tags.json</c>. It is only a lead: every path is checked against the file's own stream before it is listed (a file tagged or
/// untagged by another program, or moved outside the app, is corrected then).
/// </summary>
public sealed class TagIndex
{
    private sealed class Entry(string name)
    {
        public string Name = name;
        public readonly HashSet<string> Paths = new(PathUtil.Comparer);
    }

    private readonly Dictionary<string, Entry> byName = [];
    private readonly Dictionary<string, HashSet<string>> byPath = new(PathUtil.Comparer);

    public int FileCount => byPath.Count;

    /// <summary>The tags this path is now known to wear (empty: none; the path leaves the index). True if the index changed.</summary>
    public bool Set(string path, IEnumerable<FileTag> tags)
    {
        path = PathUtil.Normalize(path);
        var wanted = new Dictionary<string, string>();
        foreach (var tag in tags) wanted.TryAdd(TagNames.Fold(tag.Name), tag.Name);
        var had = byPath.TryGetValue(path, out var old) ? old : null;
        var changed = false;
        if (had != null)
            foreach (var key in had.Where(k => !wanted.ContainsKey(k)).ToList())
            {
                had.Remove(key);
                if (byName.TryGetValue(key, out var entry) && entry.Paths.Remove(path) && entry.Paths.Count == 0) byName.Remove(key);
                changed = true;
            }
        foreach (var (key, name) in wanted)
        {
            if (!byName.TryGetValue(key, out var entry)) byName[key] = entry = new Entry(name);
            if (entry.Paths.Add(path)) changed = true;
            if (had == null) byPath[path] = had = [];
            had.Add(key);
        }
        if (had != null && had.Count == 0) byPath.Remove(path);
        return changed;
    }

    public bool Forget(string path) => Set(path, []);

    /// <summary>Forgets a folder and everything the index holds inside it (it went to the Recycle Bin or was deleted).</summary>
    public bool ForgetUnder(string folder)
    {
        folder = PathUtil.Normalize(folder);
        var gone = byPath.Keys.Where(p => PathUtil.Same(p, folder) || PathUtil.IsInside(p, folder)).ToList();
        foreach (var path in gone) Forget(path);
        return gone.Count > 0;
    }

    /// <summary>The paths known to wear the tag (any spelling of its name).</summary>
    public IReadOnlyList<string> Paths(string name) =>
        byName.TryGetValue(TagNames.Fold(name), out var entry) ? entry.Paths.ToList() : [];

    public bool Has(string name) => byName.ContainsKey(TagNames.Fold(name));

    /// <summary>Every tag name in use and how many files wear it.</summary>
    public IReadOnlyList<(string Name, int Count)> InUse() => byName.Values.Select(e => (e.Name, e.Paths.Count)).ToList();

    /// <summary>A rename or a move: every path the moves reach is carried to its new place (the stream travelled with the file on NTFS).</summary>
    public bool Rebase(IReadOnlyList<PathMove> moves)
    {
        var moved = byPath.Keys.Select(p => (From: p, To: PathUtil.Normalize(PathRebase.Rebase(p, moves)))).Where(m => !PathUtil.Same(m.From, m.To)).ToList();
        if (moved.Count == 0) return false;
        foreach (var (from, to) in moved)
        {
            var keys = byPath[from].ToList();
            foreach (var key in keys) byName[key].Paths.Remove(from);
            byPath.Remove(from);
            var target = byPath.TryGetValue(to, out var existing) ? existing : byPath[to] = [];
            foreach (var key in keys)
            {
                byName[key].Paths.Add(to);
                target.Add(key);
            }
        }
        return true;
    }

    // MARK: saved

    private sealed record Stored(List<StoredTag>? Tags, Dictionary<string, int>? Colors);
    private sealed record StoredTag(string Name, List<string> Paths);

    private static readonly System.Text.Json.JsonSerializerOptions Json = new() { PropertyNameCaseInsensitive = true, WriteIndented = false };

    public string ToJson(TagColorBook book) => System.Text.Json.JsonSerializer.Serialize(
        new Stored(byName.Values.Select(e => new StoredTag(e.Name, e.Paths.OrderBy(p => p, PathUtil.Comparer).ToList())).ToList(),
            book.Learned.ToDictionary(p => p.Key, p => p.Value)), Json);

    /// <summary>Reads leniently: a damaged file is an empty index (it is rebuilt as files are seen).</summary>
    public static (TagIndex Index, TagColorBook Colors) FromJson(string? json)
    {
        var index = new TagIndex();
        Stored? stored = null;
        try { stored = string.IsNullOrWhiteSpace(json) ? null : System.Text.Json.JsonSerializer.Deserialize<Stored>(json, Json); }
        catch (System.Text.Json.JsonException) { }
        foreach (var tag in stored?.Tags ?? [])
        {
            if (TagNames.Clean(tag?.Name) is not { } name) continue;
            foreach (var path in tag!.Paths ?? [])
                if (!string.IsNullOrWhiteSpace(path)) index.Add(PathUtil.Normalize(path), name);
        }
        return (index, TagColorBook.From(stored?.Colors));
    }

    private void Add(string path, string name)
    {
        var key = TagNames.Fold(name);
        if (!byName.TryGetValue(key, out var entry)) byName[key] = entry = new Entry(name);
        entry.Paths.Add(path);
        if (!byPath.TryGetValue(path, out var keys)) byPath[path] = keys = [];
        keys.Add(key);
    }
}
