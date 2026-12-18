using System.Runtime.InteropServices;

namespace SuperExplorer.App.Features.OpenFromOutside;

/// <summary>
/// Brings a window of this app in front of everything, as Explorer's window comes up when a folder is opened from the desktop. A plain
/// <c>Window.Activate()</c> is not enough: Windows leaves a window behind others (its taskbar button only flashes) when the app is not the
/// one in front, and does not restore a minimised one. So: restore if minimised, ask for the foreground, and when Windows refuses join the
/// input of the window that has the foreground for a moment, and as the last resort flip the window to topmost and back.
/// </summary>
internal static class ForegroundWindow
{
    private const int SW_RESTORE = 9, SW_SHOW = 5;
    private const uint SWP_NOMOVE = 0x2, SWP_NOSIZE = 0x1, SWP_SHOWWINDOW = 0x40;
    private static readonly nint HWND_TOPMOST = -1, HWND_NOTOPMOST = -2;

    public static void Bring(nint window)
    {
        if (window == 0) return;
        if (IsIconic(window)) ShowWindow(window, SW_RESTORE);
        else ShowWindow(window, SW_SHOW);
        if (SetForegroundWindow(window) && GetForegroundWindow() == window) return;

        var front = GetForegroundWindow();
        var frontThread = front == 0 ? 0 : GetWindowThreadProcessId(front, out _);
        var ourThread = GetCurrentThreadId();
        var joined = frontThread != 0 && frontThread != ourThread && AttachThreadInput(ourThread, frontThread, true);
        try
        {
            BringWindowToTop(window);
            SetForegroundWindow(window);
        }
        finally { if (joined) AttachThreadInput(ourThread, frontThread, false); }
        if (GetForegroundWindow() == window) return;

        // still behind: the topmost flip puts it in front of every ordinary window, then it goes back to ordinary
        SetWindowPos(window, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
        SetWindowPos(window, HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
        SetForegroundWindow(window);
    }

    [DllImport("user32.dll")] private static extern bool IsIconic(nint hwnd);
    [DllImport("user32.dll")] private static extern bool ShowWindow(nint hwnd, int command);
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(nint hwnd);
    [DllImport("user32.dll")] private static extern nint GetForegroundWindow();
    [DllImport("user32.dll")] private static extern bool BringWindowToTop(nint hwnd);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(nint hwnd, out uint processId);
    [DllImport("user32.dll")] private static extern bool AttachThreadInput(uint attach, uint to, bool on);
    [DllImport("user32.dll")] private static extern bool SetWindowPos(nint hwnd, nint after, int x, int y, int cx, int cy, uint flags);
    [DllImport("kernel32.dll")] private static extern uint GetCurrentThreadId();
}
