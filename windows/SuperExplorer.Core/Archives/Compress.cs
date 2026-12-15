using System.IO.Compression;

namespace SuperExplorer.Core;

/// <summary>How a set of items is archived: where the archive goes and what it is called.</summary>
public static class CompressPlan
{
    public const string MultiName = "Archive.zip";
    /// <summary>The prefix of the hidden working folder (<c>.se-compress-xxxxxxxx</c>).</summary>
    public const string HolderPrefix = ".se-compress-";

    /// <summary>The items to put in: each once, and none that is inside another of the list (it is in the archive with its folder).</summary>
    public static IReadOnlyList<string> Sources(IEnumerable<string> paths)
    {
        var unique = paths.Select(PathUtil.Normalize).Distinct(PathUtil.Comparer).ToList();
        var all = new HashSet<string>(unique, PathUtil.Comparer);
        return unique.Where(path =>
        {
            for (var parent = PathUtil.Parent(path); !PathUtil.IsRoot(parent); parent = PathUtil.Parent(parent))
                if (all.Contains(parent)) return false;
            return true;
        }).ToList();
    }

    /// <summary>"Folder.zip" / "a.txt.zip" for one item, "Archive.zip" for several.</summary>
    public static string ArchiveName(IReadOnlyList<string> sources) => sources.Count == 1 ? OneName(sources[0]) + ".zip" : MultiName;

    /// <summary>Explorer's way: a file loses its extension ("report.pdf" → "report.zip"), a folder keeps its whole name.</summary>
    private static string OneName(string path)
    {
        var name = PathUtil.Name(path);
        if (Directory.Exists(PathUtil.ForApi(path))) return name;
        var stem = Path.GetFileNameWithoutExtension(name);
        return stem.Length == 0 ? name : stem;
    }

    /// <summary>The n-th name of an archive: "Archive.zip", "Archive (2).zip".</summary>
    public static string Numbered(string name, int n)
    {
        if (n <= 1) return name;
        var dot = name.LastIndexOf('.');
        return $"{name[..dot]} ({n}){name[dot..]}";
    }
}

/// <summary>
/// Builds a ZIP of files and folders, the way Explorer's "Compress" does: items at the top level, folders with their contents,
/// links never followed into. Never replaces anything: the archive is made in a hidden working folder beside the first item and
/// moved onto the first free name, so a half-made one never shows under its name; a failure or a cancel leaves nothing.
/// </summary>
public static class ZipCompressor
{
    /// <summary>Blocking. Answers where the archive landed. Throws <see cref="IOException"/> / <see cref="UnauthorizedAccessException"/> /
    /// <see cref="OperationCanceledException"/>; nothing is left behind in any case.</summary>
    public static string Compress(IReadOnlyList<string> sources, TransferTracker? tracker = null)
    {
        var folder = PathUtil.Parent(sources[0]);
        var wanted = CompressPlan.ArchiveName(sources);
        var holder = PathUtil.Combine(folder, CompressPlan.HolderPrefix + Guid.NewGuid().ToString("N")[..8]);
        try
        {
            tracker?.BeginRun();
            Directory.CreateDirectory(PathUtil.ForApi(holder));
            File.SetAttributes(PathUtil.ForApi(holder), FileAttributes.Hidden | FileAttributes.Directory);
            var built = PathUtil.Combine(holder, "archive.zip");
            Build(sources, built, tracker);
            tracker?.Token.ThrowIfCancellationRequested();
            return Land(built, folder, wanted);
        }
        finally { ZipExtractor.RemoveTree(holder); }
    }

    /// <summary>Moves the archive onto the first free name; never replaces.</summary>
    public static string Land(string built, string folder, string wanted)
    {
        for (var n = 1; n < 10_000; n++)
        {
            var target = PathUtil.Combine(folder, CompressPlan.Numbered(wanted, n));
            if (Path.Exists(PathUtil.ForApi(target))) continue;
            try
            {
                File.Move(PathUtil.ForApi(built), PathUtil.ForApi(target), overwrite: false);
                return target;
            }
            catch (IOException) when (Path.Exists(PathUtil.ForApi(target))) { }
        }
        throw new IOException($"Every name for “{wanted}” is taken.");
    }

    private sealed record Piece(string Path, string EntryName, bool IsDirectory, long Size, DateTime Modified);

    private static void Build(IReadOnlyList<string> sources, string target, TransferTracker? tracker)
    {
        var pieces = new List<Piece>();
        var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var source in sources)
        {
            tracker?.Token.ThrowIfCancellationRequested();
            var name = PathUtil.Name(source);
            if (!names.Add(name)) throw new IOException($"Two of the items are both called “{name}”.");
            Collect(source, name, pieces, tracker);
        }
        var total = pieces.Sum(p => p.Size);
        long done = 0, doneItems = 0;
        void Report() => tracker?.Report(done, total, doneItems, pieces.Count);
        Report();
        using var file = new FileStream(PathUtil.ForApi(target), FileMode.CreateNew, FileAccess.Write, FileShare.None);
        using var zip = new ZipArchive(file, ZipArchiveMode.Create, leaveOpen: false);
        var buffer = new byte[64 * 1024];
        long since = 0;
        foreach (var piece in pieces)
        {
            tracker?.Token.ThrowIfCancellationRequested();
            tracker?.SetCurrent(PathUtil.Name(piece.Path));
            var stamp = piece.Modified.Year < 1980 || piece.Modified.Year > 2107 ? new DateTime(1980, 1, 1) : piece.Modified;
            if (piece.IsDirectory)
            {
                zip.CreateEntry(piece.EntryName + "/").LastWriteTime = stamp;
            }
            else
            {
                var entry = zip.CreateEntry(piece.EntryName, CompressionLevel.Optimal);
                entry.LastWriteTime = stamp;
                using var output = entry.Open();
                using var input = new FileStream(PathUtil.ForApi(piece.Path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                int n;
                while ((n = input.Read(buffer)) > 0)
                {
                    output.Write(buffer, 0, n);
                    done += n;
                    Report();
                    tracker?.Token.ThrowIfCancellationRequested();
                    if (tracker is { ThrottleMilliseconds: > 0 } && (since += n) >= TransferTracker.ThrottleChunk)
                    {
                        since -= TransferTracker.ThrottleChunk;
                        Thread.Sleep(tracker.ThrottleMilliseconds);
                    }
                }
            }
            doneItems++;
            Report();
        }
    }

    private static void Collect(string path, string entryName, List<Piece> into, TransferTracker? tracker)
    {
        tracker?.Token.ThrowIfCancellationRequested();
        var api = PathUtil.ForApi(path);
        FileSystemInfo info = Directory.Exists(api) ? new DirectoryInfo(api) : new FileInfo(api);
        if (!info.Exists) throw new FileNotFoundException($"“{PathUtil.Name(path)}” no longer exists.", path);
        if (info is DirectoryInfo directory)
        {
            into.Add(new Piece(path, entryName, true, 0, info.LastWriteTime));
            // a link or a junction to a folder is a folder entry, never walked into (a loop would never end)
            if (info.Attributes.HasFlag(FileAttributes.ReparsePoint) && info.LinkTarget != null) return;
            foreach (var child in directory.EnumerateFileSystemInfos().OrderBy(c => c.Name, StringComparer.Ordinal))
                Collect(PathUtil.Combine(path, child.Name), entryName + "/" + child.Name, into, tracker);
        }
        else into.Add(new Piece(path, entryName, false, ((FileInfo)info).Length, info.LastWriteTime));
    }
}
