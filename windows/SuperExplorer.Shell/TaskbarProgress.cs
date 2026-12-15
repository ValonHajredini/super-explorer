using System.Runtime.InteropServices;

namespace SuperExplorer.Shell;

/// <summary>What a window's taskbar button shows (the values of TBPFLAG).</summary>
public enum TaskbarState { None = 0, Indeterminate = 1, Normal = 2 }

/// <summary>Progress on the app's taskbar button (<c>ITaskbarList3</c>). Call on a UI thread.</summary>
public sealed class TaskbarProgress
{
    private ITaskbarList3? list;

    /// <summary>The system's answer (0 = taken); a failure shows nothing and is not the transfer's problem.</summary>
    public int Set(nint window, TaskbarState state, double fraction = 0)
    {
        try
        {
            if (list == null)
            {
                var made = (ITaskbarList3)Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid("56FDF344-FD6D-11d0-958A-006097C9A090"))!)!;
                var started = made.HrInit();
                if (started < 0) return started;
                list = made;
            }
            var result = list.SetProgressState(window, (int)state);
            return result < 0 || state != TaskbarState.Normal
                ? result
                : list.SetProgressValue(window, (ulong)Math.Round(Math.Clamp(fraction, 0, 1) * 1000), 1000);
        }
        catch (COMException error) { return error.HResult; }
    }

    // the methods of ITaskbarList and ITaskbarList2 come first: the order is the interface's
    [ComImport, Guid("ea1afb91-9e28-4b86-90e9-9e9f8a5eefaf"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface ITaskbarList3
    {
        [PreserveSig] int HrInit();
        [PreserveSig] int AddTab(nint window);
        [PreserveSig] int DeleteTab(nint window);
        [PreserveSig] int ActivateTab(nint window);
        [PreserveSig] int SetActiveAlt(nint window);
        [PreserveSig] int MarkFullscreenWindow(nint window, [MarshalAs(UnmanagedType.Bool)] bool fullscreen);
        [PreserveSig] int SetProgressValue(nint window, ulong done, ulong total);
        [PreserveSig] int SetProgressState(nint window, int flags);
    }
}
