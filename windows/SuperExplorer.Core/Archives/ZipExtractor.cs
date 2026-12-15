using System.Text;

namespace SuperExplorer.Core;

/// <summary>The archive's own file extensions: the ZIP family.</summary>
public static class ZipNames
{
    public static readonly IReadOnlySet<string> Extensions = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        { "zip", "jar", "war", "ear", "apk", "ipa", "epub", "xpi", "crx", "nupkg", "whl" };

    public static bool IsArchive(string name) => Extensions.Contains(Kinds.ExtensionOf(name));
}

/// <summary>One entry, checked and ready to be written.</summary>
public sealed record ZipItem(IReadOnlyList<string> Components, ZipItemKind Kind, ZipEntry Entry, string LinkTarget = "");

public enum ZipItemKind { Directory, File, Link }

/// <summary>What <see cref="ZipExtractor.Plan"/> found out: the checked entries and where they go.</summary>
public sealed record ZipPlan(IReadOnlyList<ZipItem> Items, string FolderName, bool IsLoneFolder, ulong TotalBytes, int FileCount, long Stub);

/// <summary>What an extraction made.</summary>
public sealed record ExtractResult(string Folder, int LinksSkipped);

/// <summary>
/// Extracting a ZIP archive, in two steps that never mix. <see cref="Plan"/> reads the table of contents and refuses the archive as
/// a whole — before a single byte is written — when any entry could land outside the folder (<c>..\evil</c>, <c>C:\x</c>, a stream
/// name, a NUL), runs through a link the archive itself makes, is a link that points out, is password-protected, or uses a method
/// this reader does not know. <see cref="Write"/> unpacks into a fresh hidden folder next to the destination, refusing to pass a
/// reparse point, then lands the result under the first free name: an extraction always makes ONE NEW folder and never touches
/// what was there; a cancel or a failure removes everything it made.
/// </summary>
public static class ZipExtractor
{
    public const int LinkLimit = 100_000;
    /// <summary>The prefix of the hidden working folder (<c>.se-extract-xxxxxxxx</c>).</summary>
    public const string HolderPrefix = ".se-extract-";

    /// <summary>"fonts.zip" → "fonts", "Site.v2.zip" → "Site.v2"; a blank or dotted name is "Archive".</summary>
    public static string FolderName(string archiveName)
    {
        var ext = Kinds.ExtensionOf(archiveName);
        var stem = ext.Length == 0 ? archiveName : archiveName[..^(ext.Length + 1)];
        stem = stem.Trim().TrimEnd('.', ' ');
        if (stem.Length == 0 || stem.StartsWith('.') || FileNaming.Problem(stem) != null) return "Archive";
        return stem;
    }

    // MARK: planning

    public static ZipPlan Plan(Stream archive, string archiveName)
    {
        var entries = ZipReader.ReadAll(archive, out var stub).Where(e => !e.IsMacMetadata).ToList();
        var items = new List<ZipItem>(entries.Count);
        var links = 0;
        foreach (var entry in entries)
        {
            if (entry.IsEncrypted) throw new ZipException(ZipErrorKind.Encrypted, entry.Name);
            if (!entry.IsDirectory && entry.Method is not (0 or 8)) throw new ZipException(ZipErrorKind.UnsupportedMethod, entry.Name, entry.Method.ToString());
            var (parts, error, reason) = ZipPaths.Components(entry.Name);
            if (parts == null) throw new ZipException(error!.Value, entry.Name, reason: reason);
            if (parts.Count == 0) continue; // "./"
            if (parts.Count > ZipPaths.DepthLimit || string.Join('/', parts).Length > ZipPaths.LengthLimit)
                throw new ZipException(ZipErrorKind.CannotWrite, entry.Name, "its path is too long");
            if (entry.IsDirectory) items.Add(new ZipItem(parts, ZipItemKind.Directory, entry));
            else if (entry.IsSymlink)
            {
                if (++links > LinkLimit) throw new ZipException(ZipErrorKind.TooManyEntries);
                // a link's target is its data: small, read now so the whole archive is judged before anything is written
                var target = Encoding.UTF8.GetString(ZipEntryData.Bytes(entry, archive, stub, 4096));
                items.Add(new ZipItem(parts, ZipItemKind.Link, entry, target));
            }
            else items.Add(new ZipItem(parts, ZipItemKind.File, entry));
        }

        var linkKeys = new HashSet<string>();
        var kinds = new Dictionary<string, bool>();
        foreach (var item in items)
        {
            var key = ZipPaths.Key(item.Components);
            var isLink = item.Kind == ZipItemKind.Link;
            // a name used for both a link and something else would be written through the link
            if (kinds.TryGetValue(key, out var known) && known != isLink)
                throw new ZipException(ZipErrorKind.Unsafe, item.Entry.Name, reason: ZipUnsafeReason.WritesThroughLink);
            kinds[key] = isLink;
            if (isLink) linkKeys.Add(key);
        }

        // the lone top-level folder is the result (fonts.zip holding fonts\… → fonts, never fonts\fonts)
        var tops = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var topIsFolder = true;
        foreach (var item in items)
        {
            tops.Add(item.Components[0]);
            if (item.Components.Count == 1 && item.Kind != ZipItemKind.Directory) topIsFolder = false;
        }
        var loneName = tops.Count == 1 ? items[0].Components[0] : null;
        var isLone = loneName != null && topIsFolder && !loneName.StartsWith('.');

        foreach (var item in items)
        {
            if (linkKeys.Count > 0 && ZipPaths.RunsThroughLink(item.Components, linkKeys))
                throw new ZipException(ZipErrorKind.Unsafe, item.Entry.Name, reason: ZipUnsafeReason.WritesThroughLink);
            if (item.Kind == ZipItemKind.Link && ZipPaths.LinkProblem(item.LinkTarget, item.Components, linkKeys, isLone ? 1 : 0) is { } why)
                throw new ZipException(ZipErrorKind.Unsafe, item.Entry.Name, item.LinkTarget, why);
        }

        ulong bytes = 0;
        var files = 0;
        foreach (var item in items.Where(i => i.Kind != ZipItemKind.Directory))
        {
            if (item.Kind == ZipItemKind.File) bytes = SaturatingAdd(bytes, item.Entry.Size);
            files++;
        }
        return new ZipPlan(items, isLone ? loneName! : FolderName(archiveName), isLone, bytes, files, stub);
    }

    /// <summary>Sizes are an archive's claims: a plain sum could overflow.</summary>
    public static ulong SaturatingAdd(ulong a, ulong b) => ulong.MaxValue - a < b ? ulong.MaxValue : a + b;

    // MARK: writing

    /// <summary>
    /// Unpacks <paramref name="archivePath"/> into a new folder in <paramref name="destination"/> and answers where it landed. Blocking.
    /// Throws <see cref="ZipException"/> (nothing is left behind) or <see cref="OperationCanceledException"/> (the tracker was
    /// cancelled; nothing is left behind either).
    /// </summary>
    public static ExtractResult Extract(string archivePath, string destination, TransferTracker? tracker = null)
    {
        using var archive = OpenArchive(archivePath);
        var plan = Plan(archive, PathUtil.Name(archivePath));
        return Extract(archive, plan, MarkOf(archivePath), destination, tracker);
    }

    public static FileStream OpenArchive(string path)
    {
        try { return new FileStream(PathUtil.ForApi(path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            throw new ZipException(ZipErrorKind.Unreadable, detail: e is UnauthorizedAccessException ? "you don’t have permission to read it" : e.Message);
        }
    }

    /// <summary>The archive's own "downloaded from the internet" mark, or null.</summary>
    public static string? MarkOf(string path)
    {
        try { return File.ReadAllText(PathUtil.ForApi(path) + ":Zone.Identifier"); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or NotSupportedException) { return null; }
    }

    public static ExtractResult Extract(FileStream archive, ZipPlan plan, string? mark, string destination, TransferTracker? tracker)
    {
        // room first: the unpacked size, with the volume's own number for what it can still take
        try
        {
            var free = new DriveInfo(Path.GetPathRoot(PathUtil.ForApi(destination))!).AvailableFreeSpace;
            if (plan.TotalBytes > (ulong)free) throw new ZipException(ZipErrorKind.NotEnoughSpace, needed: (long)Math.Min(plan.TotalBytes, long.MaxValue), available: free);
        }
        catch (Exception e) when (e is ArgumentException or IOException or UnauthorizedAccessException) { }

        var holder = PathUtil.Combine(destination, HolderPrefix + Guid.NewGuid().ToString("N")[..8]);
        try
        {
            tracker?.BeginRun();
            Directory.CreateDirectory(PathUtil.ForApi(holder));
            File.SetAttributes(PathUtil.ForApi(holder), FileAttributes.Hidden | FileAttributes.Directory);
            var skipped = Write(plan, archive, mark, holder, tracker);
            var made = PathUtil.Combine(holder, plan.FolderName);
            tracker?.Token.ThrowIfCancellationRequested();
            var landed = Land(made, destination, plan.FolderName);
            return new ExtractResult(landed, skipped);
        }
        finally { RemoveTree(holder); }
    }

    /// <summary>Unpacks into <paramref name="holder"/> (which exists and is empty): the result is <c>holder\FolderName</c>. Answers the links it could not make.</summary>
    private static int Write(ZipPlan plan, FileStream archive, string? mark, string holder, TransferTracker? tracker)
    {
        var root = plan.IsLoneFolder ? holder : PathUtil.Combine(holder, plan.FolderName);
        if (!plan.IsLoneFolder) CreateDirectory(root, plan.FolderName);
        var skipped = 0;
        long done = 0, doneFiles = 0;
        var total = (long)Math.Min(plan.TotalBytes, long.MaxValue);
        void Report() => tracker?.Report(done, total, doneFiles, plan.FileCount);
        Report();
        var directories = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var dated = new List<(string Path, DateTime Time)>();
        foreach (var item in plan.Items)
        {
            tracker?.Token.ThrowIfCancellationRequested();
            var name = item.Entry.Name;
            var parent = EnsureParents(root, item.Components, directories, name);
            var path = PathUtil.Combine(parent, item.Components[^1]);
            switch (item.Kind)
            {
                case ZipItemKind.Directory:
                    if (directories.Add(PathUtil.Combine(parent, item.Components[^1]))) CreateDirectory(path, name);
                    if (item.Entry.Modified is { } when) dated.Add((path, when));
                    break;
                case ZipItemKind.Link:
                    if (!TryLink(path, item.LinkTarget, plan, item)) skipped++;
                    doneFiles++;
                    Report();
                    break;
                default:
                    tracker?.SetCurrent(item.Components[^1]);
                    WriteFile(item, archive, plan.Stub, path, tracker, n => { done += n; Report(); });
                    if (mark != null) TryMark(path, mark);
                    if (item.Entry.Modified is { } modified) TrySetTime(path, modified);
                    doneFiles++;
                    Report();
                    break;
            }
        }
        // a folder's own date last: files written into it would move it
        foreach (var (path, time) in dated.AsEnumerable().Reverse()) TrySetTime(path, time);
        return skipped;
    }

    private static string EnsureParents(string root, IReadOnlyList<string> components, HashSet<string> made, string entry)
    {
        var at = root;
        for (var i = 0; i < components.Count - 1; i++)
        {
            at = PathUtil.Combine(at, components[i]);
            if (made.Add(at)) CreateDirectory(at, entry);
            // the second line of defence: nothing on the way is a link or a junction, whatever the plan said
            else if (IsReparse(at)) throw new ZipException(ZipErrorKind.Unsafe, entry, reason: ZipUnsafeReason.WritesThroughLink);
        }
        return at;
    }

    private static bool IsReparse(string path)
    {
        try { return File.GetAttributes(PathUtil.ForApi(path)).HasFlag(FileAttributes.ReparsePoint); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return true; }
    }

    private static void CreateDirectory(string path, string entry)
    {
        try
        {
            Directory.CreateDirectory(PathUtil.ForApi(path));
            if (IsReparse(path)) throw new ZipException(ZipErrorKind.Unsafe, entry, reason: ZipUnsafeReason.WritesThroughLink);
        }
        catch (IOException e) { throw Failure(entry, e); }
        catch (UnauthorizedAccessException e) { throw Failure(entry, e); }
    }

    private static void WriteFile(ZipItem item, FileStream archive, long stub, string path, TransferTracker? tracker, Action<int> progress)
    {
        var name = item.Entry.Name;
        try
        {
            // a later entry of the same name (or of the same name in other letters) takes the earlier one's place: ours, in our own folder
            if (File.Exists(PathUtil.ForApi(path))) File.Delete(PathUtil.ForApi(path));
            using var file = new FileStream(PathUtil.ForApi(path), FileMode.CreateNew, FileAccess.Write, FileShare.None);
            long since = 0;
            ZipEntryData.Stream(item.Entry, archive, stub, piece => file.Write(piece.Span), n =>
            {
                progress(n);
                tracker?.Token.ThrowIfCancellationRequested();
                // the e2e throttle: a pause after every 256 KiB, as the copy engine makes
                if (tracker is { ThrottleMilliseconds: > 0 } && (since += n) >= TransferTracker.ThrottleChunk)
                {
                    since -= TransferTracker.ThrottleChunk;
                    Thread.Sleep(tracker.ThrottleMilliseconds);
                }
            });
        }
        catch (IOException e) { throw Failure(name, e); }
        catch (UnauthorizedAccessException e) { throw Failure(name, e); }
    }

    private static ZipException Failure(string entry, Exception e)
    {
        const int DiskFull = 112, HandleDiskFull = 39;
        var full = (e.HResult & 0xFFFF) is DiskFull or HandleDiskFull;
        var why = e switch
        {
            UnauthorizedAccessException => "you don’t have permission to write there",
            PathTooLongException => "the path is too long",
            _ when full => "the disk is full",
            _ => e.Message.TrimEnd('.'),
        };
        return new ZipException(ZipErrorKind.CannotWrite, entry, why) { DiskFull = full };
    }

    /// <summary>A link of the archive, made only when Windows lets this account (Developer Mode, or an administrator). Answers false when it did not.</summary>
    private static bool TryLink(string path, string target, ZipPlan plan, ZipItem item)
    {
        try
        {
            var relative = target.Replace('/', '\\');
            // is the target a folder of the archive? then it is a folder link
            var parts = item.Components.Take(item.Components.Count - 1).ToList();
            foreach (var part in target.Split(['/', '\\'], StringSplitOptions.RemoveEmptyEntries))
            {
                if (part == ".") continue;
                if (part == "..") { if (parts.Count > 0) parts.RemoveAt(parts.Count - 1); }
                else parts.Add(part);
            }
            var key = ZipPaths.Key(parts);
            var isFolder = plan.Items.Any(i => i.Kind == ZipItemKind.Directory && ZipPaths.Key(i.Components) == key)
                || plan.Items.Any(i => i.Components.Count > parts.Count && ZipPaths.Key(i.Components.Take(parts.Count)) == key);
            if (File.Exists(PathUtil.ForApi(path))) File.Delete(PathUtil.ForApi(path));
            if (isFolder) Directory.CreateSymbolicLink(PathUtil.ForApi(path), relative);
            else File.CreateSymbolicLink(PathUtil.ForApi(path), relative);
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }
    }

    private static void TryMark(string path, string mark)
    {
        try { File.WriteAllText(PathUtil.ForApi(path) + ":Zone.Identifier", mark); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or NotSupportedException) { }
    }

    private static void TrySetTime(string path, DateTime local)
    {
        try
        {
            var api = PathUtil.ForApi(path);
            if (Directory.Exists(api)) Directory.SetLastWriteTime(api, local);
            else File.SetLastWriteTime(api, local);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentOutOfRangeException) { }
    }

    /// <summary>"name", "name (2)"… the first that is free, taken by the move itself (it never replaces).</summary>
    public static string Land(string made, string destination, string name)
    {
        for (var n = 1; n < 10_000; n++)
        {
            var target = PathUtil.Combine(destination, n == 1 ? name : $"{name} ({n})");
            if (Path.Exists(PathUtil.ForApi(target))) continue;
            try
            {
                Directory.Move(PathUtil.ForApi(made), PathUtil.ForApi(target));
                return target;
            }
            catch (IOException) when (Path.Exists(PathUtil.ForApi(target))) { }
            catch (IOException e) { throw Failure(name, e); }
            catch (UnauthorizedAccessException e) { throw Failure(name, e); }
        }
        throw new ZipException(ZipErrorKind.CannotWrite, name, "every name is taken");
    }

    /// <summary>Removes a working folder whatever is in it (read-only files too). Never throws.</summary>
    public static void RemoveTree(string path)
    {
        try
        {
            var api = PathUtil.ForApi(path);
            if (!Directory.Exists(api)) return;
            foreach (var entry in new DirectoryInfo(api).EnumerateFileSystemInfos("*", SearchOption.AllDirectories))
            {
                try { if (entry.Attributes.HasFlag(FileAttributes.ReadOnly)) entry.Attributes &= ~FileAttributes.ReadOnly; }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
            }
            Directory.Delete(api, recursive: true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}
