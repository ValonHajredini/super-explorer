using System.Runtime.InteropServices;
using SuperExplorer.Core;
using Windows.Win32;
using Windows.Win32.Storage.FileSystem;

namespace SuperExplorer.Shell;

/// <summary>What one operation did: what to journal (<see cref="Done"/>), what failed, and whether the user stopped it.</summary>
public sealed class FileOpResult
{
    public List<JournalItem> Done { get; } = [];
    public List<FileOpFailure> Failures { get; } = [];
    /// <summary>The user cancelled (or declined in Windows' own dialog): not a failure.</summary>
    public bool Cancelled { get; set; }
}

/// <summary>What a paste did: the transfers (copy or move) and the copies made beside their originals, which are duplicates.</summary>
public sealed record PasteOutcome(FileOpResult Transferred, FileOpResult Duplicated);

/// <summary>
/// Every operation that changes what a folder holds. The work is Explorer's (<c>IFileOperation</c>); new items are single atomic
/// calls (a rename is <see cref="FileCalls.Rename"/>). <b>Nothing here replaces anything by itself</b>: a clash brings Windows'
/// own Replace / Skip / Compare dialog (no "don't ask" flag is ever set for a copy or a move), a copy beside its original is
/// renamed if its name is taken, and a new item takes only a free name. Knows nothing of the journal or of dialogs of ours.
/// </summary>
public sealed class FileOperations
{
    /// <summary>The folder that stands in for the Recycle Bin (tests). Set = the real Recycle Bin is never touched.</summary>
    public string? RecycleFolder { get; init; }
    /// <summary>Never moved, recycled or deleted, nor anything that holds one of them (the user's folder, Windows).</summary>
    public IReadOnlyList<string> Protected { get; init; } = [];
    /// <summary>No progress window (tests of the engine). Conflict and confirmation dialogs still come.</summary>
    public bool NoProgressWindow { get; init; }
    /// <summary>The window Windows' dialogs belong to.</summary>
    public nint Owner { get; init; }

    private uint Base => NoProgressWindow ? ShellEngine.Silent | ShellEngine.NoConfirmMkdir : 0;
    /// <summary>A tracked run shows no window anyway; "silent" would keep the engine from reporting to us.</summary>
    private uint Tracked(TransferTracker? tracker) => tracker == null ? Base : Base & ~ShellEngine.Silent;

    public static FileOperations Create(string? recycleFolder, string home, nint owner) => new()
    {
        RecycleFolder = recycleFolder,
        Owner = owner,
        Protected = new[]
            {
                home, Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
                Environment.GetFolderPath(Environment.SpecialFolder.Windows),
            }
            .Where(p => p.Length > 0).Select(RealPaths.Of).ToList(),
    };

    // MARK: paste and duplicate

    /// <summary>Copies or moves <paramref name="sources"/> into <paramref name="folder"/>. One that cannot go never stops the others.</summary>
    /// <param name="tracker">Null = Windows' own progress window.</param>
    public async Task<PasteOutcome> PasteAsync(
        IReadOnlyList<string> sources, string folder, bool move, TransferTracker? tracker = null, bool renameOnCollision = false)
    {
        var transferred = new FileOpResult();
        var duplicated = new FileOpResult();
        folder = PathUtil.Normalize(folder);
        var plan = await Task.Run(() => Directory.Exists(PathUtil.ForApi(folder))
            ? PastePlan.For(sources, RealPaths.Of(folder), move, Facts, Protected)
            : new PastePlan([], [], sources.Select(s => new FileOpFailure(s, FailureReason.NotFound)).ToList()));
        transferred.Failures.AddRange(plan.Failures);

        if (plan.Transfer.Count > 0)
        {
            var verb = move ? EngineVerb.Move : EngineVerb.Copy;
            // renameOnCollision: a taken name gets another ("name (2)"): nothing is asked and nothing is replaced
            var flags = Tracked(tracker) | (renameOnCollision ? ShellEngine.RenameOnCollision | ShellEngine.PreserveExtensions : 0);
            var run = await ShellEngine.RunAsync(plan.Transfer.Select(p => new EngineRequest(verb, p, folder)).ToList(), flags, Owner, tracker);
            await Task.Run(() => Collect(run, transferred));
        }
        if (tracker?.IsCancelled == true) transferred.Cancelled = true;
        if (plan.Beside.Count > 0 && !transferred.Cancelled)
            await BesideAsync(plan.Beside, duplicated, tracker);
        return new PasteOutcome(transferred, duplicated);
    }

    /// <summary>A copy of each item next to it: "name - Copy", "name - Copy (2)".</summary>
    public async Task<FileOpResult> DuplicateAsync(IReadOnlyList<string> paths, TransferTracker? tracker = null)
    {
        var result = new FileOpResult();
        var items = new List<(string, bool)>();
        foreach (var path in paths.Select(PathUtil.Normalize).Distinct(PathUtil.Comparer))
        {
            if (await Task.Run(() => Facts(path)) is { } facts) items.Add((path, facts.IsDirectory));
            else result.Failures.Add(new FileOpFailure(path, FailureReason.NotFound));
        }
        await BesideAsync(items, result, tracker);
        return result;
    }

    private async Task BesideAsync(
        IReadOnlyList<(string Path, bool IsDirectory)> items, FileOpResult result, TransferTracker? tracker)
    {
        if (items.Count == 0) return;
        var requests = await Task.Run(() =>
        {
            var taken = new HashSet<string>(PathUtil.Comparer);
            return items.Select(item =>
            {
                var parent = PathUtil.Parent(item.Path);
                for (var n = 1; ; n++)
                {
                    var name = FileOpNames.Copy(PathUtil.Name(item.Path), item.IsDirectory, n);
                    var target = PathUtil.Combine(parent, name);
                    if (!Path.Exists(PathUtil.ForApi(target)) && taken.Add(target))
                        return new EngineRequest(EngineVerb.Copy, item.Path, parent, name);
                }
            }).ToList();
        });
        // should the chosen name be taken meanwhile, the engine picks another: never an overwrite
        var run = await ShellEngine.RunAsync(requests, Tracked(tracker) | ShellEngine.RenameOnCollision | ShellEngine.PreserveExtensions, Owner, tracker);
        await Task.Run(() => Collect(run, result));
    }

    // MARK: Recycle Bin and delete

    public async Task<FileOpResult> RecycleAsync(IReadOnlyList<string> paths)
    {
        var result = new FileOpResult();
        var allowed = await Task.Run(() => Removable(paths, result));
        if (allowed.Count == 0) return result;
        if (RecycleFolder is { } bin)
        {
            // the stand-in: a move that never replaces. There is no way from here to the real Recycle Bin.
            await Task.Run(() => Directory.CreateDirectory(bin));
            var moves = allowed.Select(p => new EngineRequest(EngineVerb.Move, p, PathUtil.Normalize(bin))).ToList();
            var moved = await ShellEngine.RunAsync(moves, Base | ShellEngine.RenameOnCollision | ShellEngine.PreserveExtensions, Owner);
            await Task.Run(() => Collect(moved, result));
            return result;
        }
        // EngineVerb.Recycle: an item the bin cannot take is refused, never deleted
        var run = await ShellEngine.RunAsync(allowed.Select(p => new EngineRequest(EngineVerb.Recycle, p)).ToList(),
            Base | ShellEngine.AllowUndo | ShellEngine.RecycleOnDelete, Owner);
        await Task.Run(() => Collect(run, result));
        return result;
    }

    /// <summary>Deletes for good. The caller has already asked the user: nothing here asks again.</summary>
    public async Task<FileOpResult> DeleteAsync(IReadOnlyList<string> paths)
    {
        var result = new FileOpResult();
        var allowed = await Task.Run(() => Removable(paths, result));
        if (allowed.Count == 0) return result;
        var run = await ShellEngine.RunAsync(
            allowed.Select(p => new EngineRequest(EngineVerb.Delete, p)).ToList(), Base | ShellEngine.NoConfirmation, Owner);
        await Task.Run(() => Collect(run, result));
        return result;
    }

    private List<string> Removable(IReadOnlyList<string> paths, FileOpResult result)
    {
        var allowed = new List<string>();
        foreach (var path in paths.Select(PathUtil.Normalize).Distinct(PathUtil.Comparer))
        {
            if (Facts(path) is not { } facts) result.Failures.Add(new FileOpFailure(path, FailureReason.NotFound));
            else if (PathUtil.IsRoot(path) || ProtectedPaths.IsProtected(facts, Protected))
                result.Failures.Add(new FileOpFailure(path, FailureReason.Protected));
            else allowed.Add(path);
        }
        return allowed;
    }

    // MARK: new items

    public Task<(string? Path, FileOpFailure? Failure)> NewFolderAsync(string folder) =>
        Task.Run(() => Create(folder, FileOpNames.NewFolder, MakeFolder));

    public Task<(string? Path, FileOpFailure? Failure)> NewFileAsync(string folder, NewFileKind kind) =>
        Task.Run(() => Create(folder, n => FileOpNames.NewFile(kind, n), MakeFile));

    private const int FileExists = 80, AlreadyExists = 183;

    private static unsafe int MakeFolder(string path)
    {
        fixed (char* p = PathUtil.ForApi(path))
            return PInvoke.CreateDirectory(p, null) ? 0 : Marshal.GetLastPInvokeError();
    }

    private static unsafe int MakeFile(string path)
    {
        fixed (char* p = PathUtil.ForApi(path))
        {
            var handle = PInvoke.CreateFile(p, 0x40000000 /* GENERIC_WRITE */, default, null,
                FILE_CREATION_DISPOSITION.CREATE_NEW, FILE_FLAGS_AND_ATTRIBUTES.FILE_ATTRIBUTE_NORMAL, default);
            if ((nint)handle.Value == -1) return Marshal.GetLastPInvokeError();
            PInvoke.CloseHandle(handle);
            return 0;
        }
    }

    /// <summary>The first free name, taken by the call that makes the item, so it can never be somebody else's.</summary>
    private static (string?, FileOpFailure?) Create(string folder, Func<int, string> name, Func<string, int> make)
    {
        for (var n = 1; n < 10_000; n++)
        {
            var path = PathUtil.Combine(folder, name(n));
            var error = make(path);
            if (error == 0) return (path, null);
            // a folder in the way of a file name answers "access denied": look before giving up
            if (error is FileExists or AlreadyExists || Path.Exists(PathUtil.ForApi(path))) continue;
            return (null, FileOpFailure.FromHResult(path, unchecked((int)(0x80070000 | (uint)error))));
        }
        return (null, new FileOpFailure(PathUtil.Combine(folder, name(1)), FailureReason.NameTaken));
    }

    // MARK: reading the disk and the answers

    /// <summary>Null when there is nothing at the path (or it cannot be asked).</summary>
    public static SourceFacts? Facts(string path)
    {
        try
        {
            var attributes = File.GetAttributes(PathUtil.ForApi(path));
            var directory = attributes.HasFlag(FileAttributes.Directory);
            FileSystemInfo info = directory ? new DirectoryInfo(PathUtil.ForApi(path)) : new FileInfo(PathUtil.ForApi(path));
            // a junction or a symbolic link; a cloud placeholder is a reparse point too, and is the item itself
            var link = attributes.HasFlag(FileAttributes.ReparsePoint) && info.LinkTarget != null;
            var real = link ? PathUtil.Combine(RealPaths.Of(PathUtil.Parent(path)), PathUtil.Name(path)) : RealPaths.Of(path);
            return new SourceFacts(directory, link, real);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException) { return null; }
    }

    private static void Collect(EngineRun run, FileOpResult into)
    {
        if (run.Aborted) into.Cancelled = true;
        foreach (var answer in run.Answers)
        {
            var path = answer.Request.Path;
            if (answer.Refused is { } refused)
            {
                into.Failures.Add(refused == ShellEngine.Unusable
                    ? new FileOpFailure(path, FailureReason.NameUnusable)
                    : FileOpFailure.FromHResult(path, refused));
                continue;
            }
            var delete = answer.Request.Verb is EngineVerb.Delete or EngineVerb.Recycle;
            var stillThere = delete && Path.Exists(PathUtil.ForApi(path));
            // For a delete the disk is the judge: a folder is reported as "not handled" although it went, and a delete that says
            // it worked and left the item did not work.
            var succeeded = delete ? !stillThere : answer.Result is { } hr && Succeeded(hr) && answer.NewPath != null;
            // Cancelled inside a folder, the engine still calls the folder done. A copy of it is there, part of it, and is
            // recorded; a move is not over while the original is.
            if (succeeded && into.Cancelled && answer.Request.Verb == EngineVerb.Move && Path.Exists(PathUtil.ForApi(path)))
                continue;
            if (succeeded)
                into.Done.Add(new JournalItem(path, answer.NewPath, answer.TargetExisted));
            else if (answer.Result is { } failed && failed < 0)
            {
                if (IsCancel(failed)) into.Cancelled = true;
                else into.Failures.Add(FileOpFailure.FromHResult(path, failed));
            }
            else if (answer.Result == null && !into.Cancelled && run.Result < 0 && !IsCancel(run.Result))
                into.Failures.Add(FileOpFailure.FromHResult(path, run.Result));
            else if (stillThere && !into.Cancelled)
                into.Failures.Add(new FileOpFailure(path, FailureReason.Other));
            // anything else was skipped by the user, or never started
        }
    }

    private static bool IsCancel(int hr) => unchecked((uint)hr) is 0x80270000 or 0x80270001 or 0x800704C7 or 0x80004004;

    /// <summary>S_OK, merged into a folder, or kept beside what was there. "Ignored" and "not handled" are successes that did nothing.</summary>
    private static bool Succeeded(int hr) => hr is 0 or 0x00270006 or 0x00270008 or 0x0027000C or 0x0027000E;
}
