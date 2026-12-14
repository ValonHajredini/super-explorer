using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using SuperExplorer.Core;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.UI.Shell;

namespace SuperExplorer.Shell;

/// <summary>Hears Windows say that a drive came or went (<c>WM_DEVICECHANGE</c>, which every top-level window is sent).</summary>
public static class DeviceChanges
{
    private const uint DeviceChange = 0x0219, NodesChanged = 0x0007, Arrival = 0x8000, RemoveComplete = 0x8004;
    private const nuint SubclassId = 0x5E13;
    private static readonly Dictionary<nint, Action> Listeners = [];

    /// <summary>Call on the window's thread; <paramref name="changed"/> runs on it. Returns false when the window cannot be hooked.</summary>
    public static unsafe bool Watch(nint window, Action changed)
    {
        Listeners[window] = changed;
        return PInvoke.SetWindowSubclass((HWND)window, &Procedure, SubclassId, 0);
    }

    /// <summary>For tests: what Windows sends when a device comes or goes, sent to <paramref name="window"/> alone.</summary>
    public static void Pretend(nint window) => PInvoke.SendMessage((HWND)window, DeviceChange, (WPARAM)(nuint)NodesChanged, 0);

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    private static unsafe LRESULT Procedure(HWND window, uint message, WPARAM wParam, LPARAM lParam, nuint id, nuint data)
    {
        if (message == DeviceChange && (uint)wParam.Value is NodesChanged or Arrival or RemoveComplete
            && Listeners.TryGetValue((nint)window.Value, out var changed))
        {
            try { changed(); }
            catch (Exception) { } // nothing may unwind into Windows
        }
        else if (message == 0x0082 /* WM_NCDESTROY */)
        {
            Listeners.Remove((nint)window.Value);
            PInvoke.RemoveWindowSubclass(window, &Procedure, SubclassId);
        }
        return PInvoke.DefSubclassProc(window, message, wParam, lParam);
    }
}

/// <summary>Explorer's "Eject", through the shell's verb.</summary>
public static class DriveEject
{
    /// <summary>
    /// Asks Windows to eject the drive and waits to see it go: true when it did (the drive is gone, or an empty tray). Blocking;
    /// whoever shows a folder of the drive lets go of it first.
    /// </summary>
    public static Task<bool> EjectAsync(string root)
    {
        var done = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var thread = new Thread(() =>
        {
            try { done.SetResult(Invoke(root) && Gone(root)); }
            catch (Exception) { done.SetResult(false); }
        }) { IsBackground = true, Name = "SuperExplorer eject" };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        return done.Task;
    }

    private static unsafe bool Invoke(string root)
    {
        fixed (char* verb = "eject")
        fixed (char* file = root)
        {
            var info = new SHELLEXECUTEINFOW
            {
                cbSize = (uint)sizeof(SHELLEXECUTEINFOW),
                fMask = 0x0000000C /* SEE_MASK_INVOKEIDLIST */ | PInvoke.SEE_MASK_NOASYNC | PInvoke.SEE_MASK_FLAG_NO_UI,
                lpVerb = verb,
                lpFile = file,
                nShow = 0, // SW_HIDE
            };
            return PInvoke.ShellExecuteEx(ref info);
        }
    }

    private static bool Gone(string root)
    {
        for (var i = 0; i < 100; i++)
        {
            if (!new DriveInfo(root).IsReady) return true;
            Thread.Sleep(100);
        }
        return false;
    }
}
