using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Graphics.Dwm;
using Windows.Win32.UI.WindowsAndMessaging;

namespace SuperExplorer.Shell;

/// <summary>What the OS can draw for a window, and the title bar's light / dark switch.</summary>
public static class WindowChrome
{
    /// <summary>Windows 11 (build 22000) or newer: the Mica backdrop exists. On Windows 10 a window keeps a plain system background.</summary>
    public static bool IsWindows11OrNewer => Environment.OSVersion.Version.Build >= 22000;

    /// <summary>
    /// Makes the system title bar of <paramref name="hwnd"/> dark or light, so a window pinned to one appearance does not keep a title
    /// bar of the other. Works from Windows 10 2004 (build 19041); older builds ignore it and keep the system's title bar.
    /// </summary>
    public static unsafe bool SetDarkTitleBar(nint hwnd, bool dark)
    {
        if (Environment.OSVersion.Version.Build < 19041) return false;
        BOOL value = dark;
        var result = PInvoke.DwmSetWindowAttribute((HWND)hwnd, DWMWINDOWATTRIBUTE.DWMWA_USE_IMMERSIVE_DARK_MODE, &value, (uint)sizeof(BOOL));
        return result.Succeeded;
    }

    /// <summary>Gives a new window a size in effective pixels (the Win32 call takes physical ones), cut to the screen it is on.</summary>
    public static void SetDefaultSize(nint hwnd, int width, int height)
    {
        var scale = PInvoke.GetDpiForWindow((HWND)hwnd) / 96.0;
        var w = Math.Min((int)(width * scale), PInvoke.GetSystemMetrics(SYSTEM_METRICS_INDEX.SM_CXMAXIMIZED) - 40);
        var h = Math.Min((int)(height * scale), PInvoke.GetSystemMetrics(SYSTEM_METRICS_INDEX.SM_CYMAXIMIZED) - 40);
        PInvoke.SetWindowPos((HWND)hwnd, default, 0, 0, w, h,
            SET_WINDOW_POS_FLAGS.SWP_NOMOVE | SET_WINDOW_POS_FLAGS.SWP_NOZORDER | SET_WINDOW_POS_FLAGS.SWP_NOACTIVATE);
    }
}
