using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Graphics.Gdi;

namespace SuperExplorer.Shell;

/// <summary>The connected displays and the pointer, in screen pixels.</summary>
public static class Monitors
{
    public readonly record struct Area(int X, int Y, int Width, int Height);

    /// <summary>Every display's work area (without the taskbar), the primary one first.</summary>
    public static unsafe IReadOnlyList<Area> WorkAreas()
    {
        var found = new List<(bool Primary, Area Area)>();
        var handle = GCHandle.Alloc(found);
        try { PInvoke.EnumDisplayMonitors(default, (RECT*)null, &Found, GCHandle.ToIntPtr(handle)); }
        finally { handle.Free(); }
        return found.OrderByDescending(f => f.Primary).Select(f => f.Area).ToList();
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    private static unsafe BOOL Found(HMONITOR monitor, HDC dc, RECT* rect, LPARAM data)
    {
        var found = (List<(bool, Area)>)GCHandle.FromIntPtr(data).Target!;
        var info = new MONITORINFO { cbSize = (uint)sizeof(MONITORINFO) };
        if (PInvoke.GetMonitorInfo(monitor, &info))
        {
            var work = info.rcWork;
            found.Add(((info.dwFlags & PInvoke.MONITORINFOF_PRIMARY) != 0,
                new Area(work.left, work.top, work.right - work.left, work.bottom - work.top)));
        }
        return true;
    }

    public static (int X, int Y) Pointer()
    {
        PInvoke.GetCursorPos(out var at);
        return (at.X, at.Y);
    }

    /// <summary>Pixels per effective pixel of the window.</summary>
    public static double Scale(nint hwnd) => PInvoke.GetDpiForWindow((HWND)hwnd) / 96.0;
}
