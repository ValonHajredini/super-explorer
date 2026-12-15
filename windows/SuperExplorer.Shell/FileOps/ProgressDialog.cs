using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using SuperExplorer.Core;
using Windows.Win32;
using Windows.Win32.Foundation;

namespace SuperExplorer.Shell;

/// <summary>
/// Stands where Windows' progress window would be: the engine tells it how far it is (on its own thread, in the middle of the
/// copy) and asks it whether to go on. "Cancelled" stops the file being written, which the engine then removes.
/// </summary>
internal sealed class ProgressDialog : IOperationsProgressDialog, IDisposable
{
    private const int Running = 1, Cancelled = 3;
    private readonly TransferTracker tracker;
    private CancellationTokenRegistration closing;

    private ProgressDialog(TransferTracker tracker) => this.tracker = tracker;

    /// <summary>Call on the thread that will perform the operation.</summary>
    public static ProgressDialog? Attach(IFileOperation operation, TransferTracker tracker)
    {
        var dialog = new ProgressDialog(tracker);
        tracker.BeginRun();
        // refused: Windows shows its own window, and Cancel there still works
        if (operation.SetProgressDialog(dialog) < 0) return null;
        var thread = PInvoke.GetCurrentThreadId();
        // while a question of the engine's is up it asks us nothing: Cancel closes the question, which means "cancel"
        dialog.closing = tracker.Token.Register(() => CloseQuestions(thread));
        return dialog;
    }

    public void Dispose() => closing.Dispose();

    /// <summary>Only the dialogs of our own operation's thread.</summary>
    private static unsafe void CloseQuestions(uint thread) => PInvoke.EnumThreadWindows(thread, &CloseQuestion, 0);

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    private static unsafe BOOL CloseQuestion(HWND window, LPARAM unused)
    {
        var name = stackalloc char[16];
        var length = PInvoke.GetClassName(window, name, 16);
        if (PInvoke.IsWindowVisible(window) && new string(name, 0, length) == "#32770")
            PInvoke.PostMessage(window, PInvoke.WM_CLOSE, 0, 0);
        return true;
    }

    public int StartProgressDialog(nint owner, uint flags) => 0;
    public int StopProgressDialog() => 0;
    public int SetOperation(int action) => 0;
    public int SetMode(int mode) => 0;

    public int UpdateProgress(ulong points, ulong pointsTotal, ulong size, ulong sizeTotal, ulong items, ulong itemsTotal)
    {
        var written = tracker.Report((long)size, (long)sizeTotal, (long)items, (long)itemsTotal);
        // tests only: the copy waits here, so a few megabytes take seconds
        if (tracker.ThrottleMilliseconds > 0 && written > 0)
            tracker.Token.WaitHandle.WaitOne((int)Math.Min(60_000, written * tracker.ThrottleMilliseconds / TransferTracker.ThrottleChunk));
        return 0;
    }

    public int UpdateLocations(IShellItem? source, IShellItem? target, IShellItem? item)
    {
        if (item != null && item.GetDisplayName(0x80058000 /* SIGDN_FILESYSPATH */, out var path) >= 0)
            tracker.SetCurrent(PathUtil.Name(path));
        return 0;
    }

    public int ResetTimer() => 0;
    public int PauseTimer() => 0;
    public int ResumeTimer() => 0;

    public int GetMilliseconds(out ulong elapsed, out ulong remaining)
    {
        elapsed = remaining = 0;
        return unchecked((int)0x80004001); // E_NOTIMPL
    }

    public int GetOperationStatus(out int status)
    {
        status = tracker.IsCancelled ? Cancelled : Running;
        return 0;
    }
}

[ComImport, Guid("0C9FB851-E5C9-43EB-A370-F0677B13874C"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IOperationsProgressDialog
{
    [PreserveSig] int StartProgressDialog(nint owner, uint flags);
    [PreserveSig] int StopProgressDialog();
    [PreserveSig] int SetOperation(int action);
    [PreserveSig] int SetMode(int mode);
    [PreserveSig] int UpdateProgress(ulong points, ulong pointsTotal, ulong size, ulong sizeTotal, ulong items, ulong itemsTotal);
    [PreserveSig] int UpdateLocations(IShellItem? source, IShellItem? target, IShellItem? item);
    [PreserveSig] int ResetTimer();
    [PreserveSig] int PauseTimer();
    [PreserveSig] int ResumeTimer();
    [PreserveSig] int GetMilliseconds(out ulong elapsed, out ulong remaining);
    [PreserveSig] int GetOperationStatus(out int status);
}
