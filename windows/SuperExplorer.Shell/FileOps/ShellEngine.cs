using System.Runtime.InteropServices;
using SuperExplorer.Core;

namespace SuperExplorer.Shell;

/// <summary>What one request to Explorer's file engine asks for.</summary>
/// <remarks><see cref="Recycle"/> is a delete that is refused, item by item, unless Windows says the item goes to the Recycle Bin.</remarks>
internal enum EngineVerb { Copy, Move, Delete, Recycle }

/// <summary>One item: <see cref="Folder"/> is the destination (null for a delete), <see cref="NewName"/> the name asked for there.</summary>
internal sealed record EngineRequest(EngineVerb Verb, string Path, string? Folder = null, string? NewName = null);

/// <summary>What the engine said about one item. <see cref="Result"/> is null when it said nothing (skipped, or never reached).</summary>
internal sealed record EngineAnswer(EngineRequest Request, int? Result, string? NewPath, bool TargetExisted, int? Refused);

internal sealed record EngineRun(IReadOnlyList<EngineAnswer> Answers, int Result, bool Aborted);

/// <summary>
/// <c>IFileOperation</c>, the engine Explorer itself uses (its conflict, progress, elevation and Recycle Bin behaviour), on a
/// thread of its own: it blocks, and shows dialogs there. Its interfaces are written out below: CsWin32 generates them without
/// marshalling here, and the progress sink has to be a managed object the engine calls.
/// </summary>
internal static class ShellEngine
{
    public const uint Silent = 0x0004, RenameOnCollision = 0x0008, NoConfirmation = 0x0010, AllowUndo = 0x0040,
        NoConfirmMkdir = 0x0200, NoErrorUi = 0x0400, NoConnectedElements = 0x2000,
        ShowElevationPrompt = 0x00040000, RecycleOnDelete = 0x00080000, PreserveExtensions = 0x00200000;

    private const uint FileSystemPath = 0x80058000; // SIGDN_FILESYSPATH
    private const uint RecycleIfPossible = 0x80; // TSF_DELETE_RECYCLE_IF_POSSIBLE
    /// <summary>COPYENGINE_E_RECYCLE_FORCE_NUKE: the Recycle Bin cannot take the item.</summary>
    private const int ForceNuke = unchecked((int)0x80270036);

    /// <summary>Our own code: the shell would read the name as another one.</summary>
    public const int Unusable = unchecked((int)0xA0040001);

    /// <param name="tracker">Followed and cancelled through it, with no progress window of Windows' own.</param>
    public static Task<EngineRun> RunAsync(IReadOnlyList<EngineRequest> requests, uint flags, nint owner, TransferTracker? tracker = null)
    {
        var done = new TaskCompletionSource<EngineRun>(TaskCreationOptions.RunContinuationsAsynchronously);
        // a foreground thread: closing the window must not end the process half-way through a copy
        var thread = new Thread(() =>
        {
            try { done.SetResult(Run(requests, flags, owner, tracker)); }
            catch (Exception error) { done.SetException(error); }
        }) { Name = "file operation" };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        return done.Task;
    }

    private static EngineRun Run(IReadOnlyList<EngineRequest> requests, uint flags, nint owner, TransferTracker? tracker)
    {
        var operation = (IFileOperation)Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid("3ad05575-8857-4850-9277-11b85bdb8e09"))!)!;
        var sinks = new List<Sink>();
        try
        {
            // nothing may run with flags other than the ones asked for: a Recycle Bin flag that is missing means "for good"
            Marshal.ThrowExceptionForHR(operation.SetOperationFlags(flags | NoErrorUi | NoConnectedElements | ShowElevationPrompt));
            if (owner != 0) operation.SetOwnerWindow(owner);
            // our progress in place of Windows' window; its questions (Replace or Skip) still come
            using var progress = tracker == null ? null : ProgressDialog.Attach(operation, tracker);
            var queued = 0;
            foreach (var request in requests)
            {
                var sink = new Sink(request);
                sinks.Add(sink);
                if (Item(request.Path, out var refused) is not { } item)
                {
                    sink.Refused = refused;
                    continue;
                }
                IShellItem? folder = null;
                if (request.Folder != null && (folder = Item(request.Folder, out refused)) == null)
                {
                    sink.Refused = refused;
                    continue;
                }
                var hr = request.Verb switch
                {
                    EngineVerb.Copy => operation.CopyItem(item, folder!, request.NewName, sink),
                    EngineVerb.Move => operation.MoveItem(item, folder!, request.NewName, sink),
                    _ => operation.DeleteItem(item, sink),
                };
                if (hr < 0) sink.Refused = hr;
                else queued++;
            }
            var result = 0;
            var aborted = false;
            if (tracker?.IsCancelled == true) aborted = true; // cancelled before it began
            else if (queued > 0)
            {
                result = operation.PerformOperations();
                if (operation.GetAnyOperationsAborted(out var any) >= 0) aborted = any;
                aborted |= tracker?.IsCancelled == true && result < 0;
            }
            return new EngineRun(sinks.Select(s => s.Answer()).ToList(), result, aborted);
        }
        finally { Marshal.FinalReleaseComObject(operation); }
    }

    /// <summary>
    /// The shell's item for a path — only if it names exactly that path. The shell reads names as Win32 does ("a." and "a " are
    /// "a"), so without this check an operation on one item could land on another.
    /// </summary>
    private static IShellItem? Item(string path, out int refused)
    {
        if (path.Split('\\').Any(part => part.Length > 0 && part[^1] is '.' or ' '))
        {
            refused = Unusable;
            return null;
        }
        var iid = typeof(IShellItem).GUID;
        refused = SHCreateItemFromParsingName(path, 0, ref iid, out var item);
        if (refused < 0 || item == null) return null;
        if (item.GetDisplayName(FileSystemPath, out var found) >= 0 && SamePath(found, path)) return item;
        refused = Unusable;
        return null;
    }

    private static bool SamePath(string a, string b) => string.Equals(a.TrimEnd('\\'), b.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase);

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int SHCreateItemFromParsingName(string path, nint bindContext, ref Guid iid, out IShellItem? item);

    /// <summary>Hears about one item. Only the item that was asked for: a folder's content is reported through the same sink.</summary>
    private sealed class Sink(EngineRequest request) : IFileOperationProgressSink
    {
        private int? result;
        private string? newPath;
        private bool existed;
        public int? Refused;

        public EngineAnswer Answer() => new(request, result, newPath, existed, Refused);

        private bool Mine(IShellItem item) => item.GetDisplayName(FileSystemPath, out var path) >= 0 && SamePath(path, request.Path);

        private int Before(IShellItem item)
        {
            if (request.Folder != null && Mine(item))
            {
                var target = PathUtil.Combine(request.Folder, request.NewName ?? PathUtil.Name(request.Path));
                existed = System.IO.Path.Exists(PathUtil.ForApi(target));
            }
            return 0;
        }

        private int After(IShellItem item, int hr, IShellItem? made)
        {
            if (!Mine(item)) return 0;
            result = hr;
            if (made != null && made.GetDisplayName(FileSystemPath, out var path) >= 0) newPath = path;
            return 0;
        }

        public int StartOperations() => 0;
        public int FinishOperations(int hr) => 0;
        public int PreRenameItem(uint flags, IShellItem item, string? newName) => 0;
        public int PostRenameItem(uint flags, IShellItem item, string? newName, int hr, IShellItem? made) => 0;
        public int PreMoveItem(uint flags, IShellItem item, IShellItem folder, string? newName) => Before(item);
        public int PostMoveItem(uint flags, IShellItem item, IShellItem folder, string? newName, int hr, IShellItem? made) => After(item, hr, made);
        public int PreCopyItem(uint flags, IShellItem item, IShellItem folder, string? newName) => Before(item);
        public int PostCopyItem(uint flags, IShellItem item, IShellItem folder, string? newName, int hr, IShellItem? made) => After(item, hr, made);
        public int PreDeleteItem(uint flags, IShellItem item)
        {
            // the bin cannot take it (a network drive, the bin switched off, too big): stop before it is gone for good
            if (request.Verb != EngineVerb.Recycle || (flags & RecycleIfPossible) != 0) return 0;
            Refused = ForceNuke;
            return ForceNuke;
        }
        public int PostDeleteItem(uint flags, IShellItem item, int hr, IShellItem? made) => After(item, hr, made);
        public int PreNewItem(uint flags, IShellItem folder, string? newName) => 0;
        public int PostNewItem(uint flags, IShellItem folder, string? newName, string? template, uint attributes, int hr, IShellItem? made) => 0;
        public int UpdateProgress(uint total, uint soFar) => 0;
        public int ResetTimer() => 0;
        public int PauseTimer() => 0;
        public int ResumeTimer() => 0;
    }
}

[ComImport, Guid("43826d1e-e718-42ee-bc55-a1e261c37bfe"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IShellItem
{
    [PreserveSig] int BindToHandler(nint bindContext, ref Guid handler, ref Guid iid, out nint result);
    [PreserveSig] int GetParent(out IShellItem parent);
    [PreserveSig] int GetDisplayName(uint form, [MarshalAs(UnmanagedType.LPWStr)] out string name);
    [PreserveSig] int GetAttributes(uint mask, out uint attributes);
    [PreserveSig] int Compare(IShellItem other, uint hint, out int order);
}

[ComImport, Guid("947aab5f-0a5c-4c13-b4d6-4bf7836fc9f8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IFileOperation
{
    [PreserveSig] int Advise(IFileOperationProgressSink sink, out uint cookie);
    [PreserveSig] int Unadvise(uint cookie);
    [PreserveSig] int SetOperationFlags(uint flags);
    [PreserveSig] int SetProgressMessage([MarshalAs(UnmanagedType.LPWStr)] string message);
    [PreserveSig] int SetProgressDialog(IOperationsProgressDialog dialog);
    [PreserveSig] int SetProperties(nint properties);
    [PreserveSig] int SetOwnerWindow(nint window);
    [PreserveSig] int ApplyPropertiesToItem(IShellItem item);
    [PreserveSig] int ApplyPropertiesToItems(nint items);
    [PreserveSig] int RenameItem(IShellItem item, [MarshalAs(UnmanagedType.LPWStr)] string newName, IFileOperationProgressSink? sink);
    [PreserveSig] int RenameItems(nint items, [MarshalAs(UnmanagedType.LPWStr)] string newName);
    [PreserveSig] int MoveItem(IShellItem item, IShellItem folder, [MarshalAs(UnmanagedType.LPWStr)] string? newName, IFileOperationProgressSink? sink);
    [PreserveSig] int MoveItems(nint items, IShellItem folder);
    [PreserveSig] int CopyItem(IShellItem item, IShellItem folder, [MarshalAs(UnmanagedType.LPWStr)] string? newName, IFileOperationProgressSink? sink);
    [PreserveSig] int CopyItems(nint items, IShellItem folder);
    [PreserveSig] int DeleteItem(IShellItem item, IFileOperationProgressSink? sink);
    [PreserveSig] int DeleteItems(nint items);
    [PreserveSig] int NewItem(IShellItem folder, uint attributes, [MarshalAs(UnmanagedType.LPWStr)] string name,
        [MarshalAs(UnmanagedType.LPWStr)] string? template, IFileOperationProgressSink? sink);
    [PreserveSig] int PerformOperations();
    [PreserveSig] int GetAnyOperationsAborted([MarshalAs(UnmanagedType.Bool)] out bool aborted);
}

[ComImport, Guid("04b0f1a7-9490-44bc-96e1-4296a31252e2"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IFileOperationProgressSink
{
    [PreserveSig] int StartOperations();
    [PreserveSig] int FinishOperations(int hr);
    [PreserveSig] int PreRenameItem(uint flags, IShellItem item, [MarshalAs(UnmanagedType.LPWStr)] string? newName);
    [PreserveSig] int PostRenameItem(uint flags, IShellItem item, [MarshalAs(UnmanagedType.LPWStr)] string? newName, int hr, IShellItem? made);
    [PreserveSig] int PreMoveItem(uint flags, IShellItem item, IShellItem folder, [MarshalAs(UnmanagedType.LPWStr)] string? newName);
    [PreserveSig] int PostMoveItem(uint flags, IShellItem item, IShellItem folder, [MarshalAs(UnmanagedType.LPWStr)] string? newName, int hr, IShellItem? made);
    [PreserveSig] int PreCopyItem(uint flags, IShellItem item, IShellItem folder, [MarshalAs(UnmanagedType.LPWStr)] string? newName);
    [PreserveSig] int PostCopyItem(uint flags, IShellItem item, IShellItem folder, [MarshalAs(UnmanagedType.LPWStr)] string? newName, int hr, IShellItem? made);
    [PreserveSig] int PreDeleteItem(uint flags, IShellItem item);
    [PreserveSig] int PostDeleteItem(uint flags, IShellItem item, int hr, IShellItem? made);
    [PreserveSig] int PreNewItem(uint flags, IShellItem folder, [MarshalAs(UnmanagedType.LPWStr)] string? newName);
    [PreserveSig] int PostNewItem(uint flags, IShellItem folder, [MarshalAs(UnmanagedType.LPWStr)] string? newName,
        [MarshalAs(UnmanagedType.LPWStr)] string? template, uint attributes, int hr, IShellItem? made);
    [PreserveSig] int UpdateProgress(uint total, uint soFar);
    [PreserveSig] int ResetTimer();
    [PreserveSig] int PauseTimer();
    [PreserveSig] int ResumeTimer();
}
