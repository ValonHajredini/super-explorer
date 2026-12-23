using System.Runtime.InteropServices;
using SuperExplorer.Core;
using SuperExplorer.Core.SuperDrop;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Storage.FileSystem;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>Why the selection cannot be offered (the person is told in words; nothing is sent).</summary>
public enum SuperDropWalkFailureKind { NothingToSend, Unreadable, TooMany, TooBig, Name }

public sealed class SuperDropWalkException(SuperDropWalkFailureKind kind, string path, SuperDropPathRefusal? refusal = null)
    : Exception($"{kind}: {path}")
{
    public SuperDropWalkFailureKind Kind { get; } = kind;
    public string Path { get; } = path;
    public SuperDropPathRefusal? Refusal { get; } = refusal;
}

/// <summary>One entry of what is to be sent: the wire entry, where it is on disk, and what it was when the list was made.</summary>
public sealed record SuperDropWalkedEntry(SuperDropEntry Entry, string DiskPath, int Top, SuperDropFileStamp? Stamp, bool IsCloudPlaceholder)
{
    /// <summary>The values of the big attributes, in the order of <c>Entry.Mac.Big</c>: their bytes follow the file's own in the stream (§12.4). Null when there are none.</summary>
    public IReadOnlyList<byte[]>? BigValues { get; init; }
}

/// <summary>One selected item: where it is and the name it goes under.</summary>
public sealed record SuperDropWalkedTop(string Source, string WireName, bool IsFolder);

/// <summary>What the sender has made of the person's selection before it asks (§9.3, §9.9, §12.9).</summary>
public sealed class SuperDropManifest
{
    public required IReadOnlyList<SuperDropWalkedTop> Tops { get; init; }
    public required IReadOnlyList<SuperDropWalkedEntry> Entries { get; init; }
    /// <summary>Links, junctions, mount points and special files that were left out and counted (the offer's <c>links</c>, §9.9).</summary>
    public int Links { get; init; }
    public int FileCount { get; init; }
    public int FolderCount { get; init; }
    /// <summary>Everything that travels: file bytes plus big attributes (§12.4).</summary>
    public long Size { get; init; }
    /// <summary>The size of the biggest file's own data (the offer's <c>largest</c>).</summary>
    public long Largest { get; init; }
    /// <summary>Files that are in the cloud (OneDrive and the like): sending them downloads them first. Said to the person on the card.</summary>
    public int CloudPlaceholders { get; init; }
    public IReadOnlyList<SuperDropEntry> WireEntries => Entries.Select(e => e.Entry).ToList();
}

/// <summary>
/// Walks the person's selection (files and folders) into a manifest. Blocking: call it off the UI thread; cancellable at every entry. Nothing is followed: a symbolic link, a
/// junction, a mount point, an execution alias and every unknown reparse point are left out and counted. A cloud placeholder is an ordinary file that costs a download (counted).
/// A file carrying the stream <c>superdrop.mac</c> sends that Mac data back as it came (§12.9); a link that stream describes goes as a link entry when the rule of §12.3 allows.
/// </summary>
public static class SuperDropWalker
{
    private const uint TagSymlink = 0xA000000C, TagMountPoint = 0xA0000003, TagAppExecLink = 0x8000001B, TagDedup = 0x80000013;
    private const int ErrorNoMoreFiles = 18, ErrorFileNotFound = 2;

    private sealed record Raw(string Name, FileAttributes Attributes, uint Tag, long Size, long WriteTime, long CreationTime);

    public static Task<SuperDropManifest> WalkAsync(IEnumerable<string> paths, bool withFileIds = true, IProgress<int>? progress = null, CancellationToken cancel = default) =>
        Task.Run(() => Walk(paths, withFileIds, progress, cancel), cancel);

    public static SuperDropManifest Walk(IEnumerable<string> paths, bool withFileIds = true, IProgress<int>? progress = null, CancellationToken cancel = default)
    {
        var tops = new List<SuperDropWalkedTop>();
        var entries = new List<SuperDropWalkedEntry>();
        var wireKeys = new HashSet<string>();
        var state = new State(progress, cancel, withFileIds);
        foreach (var path in paths)
        {
            cancel.ThrowIfCancellationRequested();
            var normalized = PathUtil.Normalize(path);
            var info = Single(normalized) ?? throw new SuperDropWalkException(SuperDropWalkFailureKind.Unreadable, normalized);
            if (IsLink(info) || (!info.Attributes.HasFlag(FileAttributes.Directory) && info.Attributes.HasFlag(FileAttributes.Device))) { state.Links++; continue; }
            var isFolder = info.Attributes.HasFlag(FileAttributes.Directory);
            var raw = new string(info.Name.Where(c => !(c < 0x20 || (c >= 0x7F && c <= 0x9F))).ToArray());
            if (raw.Length == 0) raw = "File";
            var number = 1;
            string wire;
            while (true)
            {
                wire = number == 1 ? raw : SuperDropNameRules.Mac.Numbered(raw, number, isFolder);
                if (wireKeys.Add(SuperDropNameKey.Of(wire))) break;
                number++;
            }
            var top = tops.Count;
            tops.Add(new SuperDropWalkedTop(normalized, wire, isFolder));
            if (isFolder)
            {
                Add(state, entries, normalized, [wire], top, info, isFolder: true);
                Descend(state, entries, normalized, [wire], top);
            }
            else Add(state, entries, normalized, [wire], top, info, isFolder: false);
        }
        if (entries.Count == 0) throw new SuperDropWalkException(SuperDropWalkFailureKind.NothingToSend, "");
        FilterLinks(entries, state);
        if (entries.Count == 0) throw new SuperDropWalkException(SuperDropWalkFailureKind.NothingToSend, "");
        long size = 0, largest = 0;
        int files = 0, folders = 0;
        foreach (var e in entries)
        {
            if (e.Entry.Kind == SuperDropEntryKind.Folder) folders++;
            else if (e.Entry.Kind == SuperDropEntryKind.File)
            {
                files++;
                size += e.Entry.StreamSize;
                largest = Math.Max(largest, e.Entry.Size);
            }
        }
        if (size > (1L << 53) - 1) throw new SuperDropWalkException(SuperDropWalkFailureKind.TooBig, "");
        return new SuperDropManifest
        {
            Tops = tops, Entries = entries, Links = state.Links, FileCount = files, FolderCount = folders, Size = size, Largest = largest, CloudPlaceholders = state.Cloud,
        };
    }

    private sealed class State(IProgress<int>? progress, CancellationToken cancel, bool withFileIds)
    {
        public readonly IProgress<int>? Progress = progress;
        public readonly CancellationToken Cancel = cancel;
        public readonly bool WithFileIds = withFileIds;
        public int Links, Cloud, Scanned;
        public long PathBytes;
        public int Count;
    }

    private static void Descend(State state, List<SuperDropWalkedEntry> entries, string folderPath, List<string> wirePath, int top)
    {
        var children = List(folderPath, state.Cancel);
        children.Sort((a, b) => SuperDropUtf8Order.Instance.Compare(a.Name, b.Name));
        foreach (var child in children)
        {
            state.Cancel.ThrowIfCancellationRequested();
            var disk = PathUtil.Combine(folderPath, child.Name);
            if (IsLink(child) || child.Attributes.HasFlag(FileAttributes.Device)) { state.Links++; continue; }
            var isFolder = child.Attributes.HasFlag(FileAttributes.Directory);
            var path = new List<string>(wirePath) { Substituted(child.Name) };
            Add(state, entries, disk, path, top, child, isFolder, trueName: HasControl(child.Name) ? child.Name : null);
            if (isFolder) Descend(state, entries, disk, path, top);
        }
    }

    private static bool HasControl(string name) => name.Any(c => c < 0x20 || (c >= 0x7F && c <= 0x9F));
    private static string Substituted(string name) => HasControl(name) ? SuperDropMacCodec.Substituted(name) : name;

    private static void Add(State state, List<SuperDropWalkedEntry> entries, string disk, List<string> wirePath, int top, Raw raw, bool isFolder, string? trueName = null)
    {
        var wire = string.Join('/', wirePath);
        var (components, refusal) = SuperDropPaths.Components(wire);
        if (refusal is not null) throw new SuperDropWalkException(SuperDropWalkFailureKind.Name, disk, refusal);
        if (++state.Count > SuperDropPaths.MaxEntries) throw new SuperDropWalkException(SuperDropWalkFailureKind.TooMany, disk);
        state.PathBytes += System.Text.Encoding.UTF8.GetByteCount(wire);
        if (state.PathBytes > SuperDropPaths.MaxTotalPathBytes) throw new SuperDropWalkException(SuperDropWalkFailureKind.TooMany, disk);
        state.Progress?.Report(++state.Scanned);

        var created = FileTimeToMs(raw.CreationTime);
        var modified = FileTimeToMs(raw.WriteTime);
        var flags = (raw.Attributes.HasFlag(FileAttributes.Hidden) ? SuperDropMacData.Hidden : 0) | (!isFolder && raw.Attributes.HasFlag(FileAttributes.ReadOnly) ? SuperDropMacData.Locked : 0);
        var cloud = !isFolder && (IsCloud(raw.Tag) || (raw.Attributes & (FileAttributes)0x00400000) != 0 || (raw.Attributes & (FileAttributes)0x00040000) != 0 || raw.Attributes.HasFlag(FileAttributes.Offline));
        if (cloud) state.Cloud++;

        // what a Windows computer kept of Mac data beside the item (§12.9): sent back as it came, with the current dates and flags
        var bytes = SuperDropStreams.Read(disk, SuperDropStreams.Mac, SuperDropMacStream.MaxBytes);
        var stream = bytes is null ? null : SuperDropMacStream.Decode(bytes);
        var mac = new SuperDropMacData
        {
            Created = created, Modified = modified, Flags = flags,
            Mode = stream?.Mac.Mode,
            Small = stream?.Mac.Small ?? new Dictionary<string, byte[]>(),
            Big = stream?.Mac.Big ?? [],
            TrueName = stream?.Mac.TrueName ?? trueName,
        };
        IReadOnlyList<byte[]>? bigValues = null;
        if (stream is not null && mac.Big.Count > 0) bigValues = mac.Big.Select(b => stream.Values[b.Name]).ToList();

        if (isFolder)
        {
            entries.Add(new SuperDropWalkedEntry(new SuperDropEntry(wire, SuperDropEntryKind.Folder, 0, null, mac with { Big = [] }), disk, top, null, false));
            return;
        }
        if (stream?.Link is { } link)
        {
            entries.Add(new SuperDropWalkedEntry(new SuperDropEntry(wire, SuperDropEntryKind.Link, 0, link, mac with { Big = [] }), disk, top, null, false));
            return;
        }
        SuperDropFileStamp? stamp = null;
        if (state.WithFileIds)
        {
            stamp = SuperDropFileStamp.Read(disk);
            if (stamp is null) throw new SuperDropWalkException(SuperDropWalkFailureKind.Unreadable, disk);
        }
        // a file nobody may read is an error before the offer: nothing is half sent
        try { using var probe = new FileStream(PathUtil.Extended(disk), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 1); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { throw new SuperDropWalkException(SuperDropWalkFailureKind.Unreadable, disk); }
        entries.Add(new SuperDropWalkedEntry(new SuperDropEntry(wire, SuperDropEntryKind.File, raw.Size, null, mac), disk, top, stamp, cloud) { BigValues = bigValues });
    }

    /// <summary>A link entry stays only when §12.3 says it is safe given every link of the transfer; the others are left out and counted.</summary>
    private static void FilterLinks(List<SuperDropWalkedEntry> entries, State state)
    {
        var links = entries.Where(e => e.Entry.Kind == SuperDropEntryKind.Link).ToList();
        if (links.Count == 0) return;
        var table = new Dictionary<string, string>();
        foreach (var l in links) table[SuperDropLinkRules.Key(l.Entry.Path.Split('/'))] = l.Entry.LinkTarget!;
        foreach (var l in links)
        {
            var components = l.Entry.Path.Split('/');
            if (components.Length < 2 || !SuperDropLinkRules.IsWellFormed(l.Entry.LinkTarget!) || !SuperDropLinkRules.IsSafe(components, l.Entry.LinkTarget!, table))
            {
                entries.Remove(l);
                state.Links++;
            }
        }
        // a path that runs through a link is never written: the entries below a dropped or kept link cannot exist on Windows (a link is a file), so nothing else to remove
    }

    private static bool IsLink(Raw r)
    {
        if (!r.Attributes.HasFlag(FileAttributes.ReparsePoint)) return false;
        if (IsCloud(r.Tag) || r.Tag == TagDedup) return false; // a placeholder or a deduplicated file reads like any file
        return true; // symbolic link, junction, mount point, execution alias and every reparse point we do not know: never followed
    }

    private static bool IsCloud(uint tag) => (tag & 0xFFFF0FFF) == 0x9000001A;

    private static long FileTimeToMs(long fileTime) => fileTime <= 0 ? 0 : (fileTime - 116444736000000000L) / 10_000;

    private static unsafe Raw? Single(string path)
    {
        WIN32_FIND_DATAW data;
        HANDLE find;
        var trimmed = path.Length > 3 ? path.TrimEnd('\\') : path;
        fixed (char* p = PathUtil.Extended(trimmed))
            find = PInvoke.FindFirstFileEx(p, FINDEX_INFO_LEVELS.FindExInfoBasic, &data, FINDEX_SEARCH_OPS.FindExSearchNameMatch, null, 0);
        if ((nint)find.Value == -1)
        {
            // the root of a drive has no entry of its own
            if (Directory.Exists(path)) return new Raw(Path.GetFileName(trimmed) is { Length: > 0 } n ? n : trimmed, FileAttributes.Directory, 0, 0, 0, 0);
            return null;
        }
        PInvoke.FindClose(find);
        return From(data, data.cFileName.ToString());
    }

    private static Raw From(WIN32_FIND_DATAW data, string name) =>
        new(name, (FileAttributes)data.dwFileAttributes, data.dwReserved0, ((long)data.nFileSizeHigh << 32) | data.nFileSizeLow,
            ((long)data.ftLastWriteTime.dwHighDateTime << 32) | data.ftLastWriteTime.dwLowDateTime,
            ((long)data.ftCreationTime.dwHighDateTime << 32) | data.ftCreationTime.dwLowDateTime);

    private static unsafe List<Raw> List(string folder, CancellationToken cancel)
    {
        var result = new List<Raw>();
        WIN32_FIND_DATAW data;
        HANDLE find;
        fixed (char* p = PathUtil.Extended(PathUtil.Combine(folder, "*")))
            find = PInvoke.FindFirstFileEx(p, FINDEX_INFO_LEVELS.FindExInfoBasic, &data, FINDEX_SEARCH_OPS.FindExSearchNameMatch, null, FIND_FIRST_EX_FLAGS.FIND_FIRST_EX_LARGE_FETCH);
        if ((nint)find.Value == -1)
        {
            var error = Marshal.GetLastPInvokeError();
            if (error == ErrorFileNotFound) return result; // the root of an empty drive
            throw new SuperDropWalkException(SuperDropWalkFailureKind.Unreadable, folder);
        }
        try
        {
            do
            {
                cancel.ThrowIfCancellationRequested();
                var name = data.cFileName.ToString();
                if (name is "." or "..") continue;
                result.Add(From(data, name));
            } while (PInvoke.FindNextFile(find, &data));
            if (Marshal.GetLastPInvokeError() != ErrorNoMoreFiles) throw new SuperDropWalkException(SuperDropWalkFailureKind.Unreadable, folder);
        }
        finally { PInvoke.FindClose(find); }
        return result;
    }
}
