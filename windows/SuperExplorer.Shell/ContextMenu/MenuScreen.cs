using System.Runtime.InteropServices;

namespace SuperExplorer.Shell.ContextMenu;

/// <summary>Where on the screen a menu goes, in physical pixels.</summary>
public static class MenuScreen
{
    [StructLayout(LayoutKind.Sequential)]
    private struct Point
    {
        public int X, Y;
    }

    [DllImport("user32.dll")] private static extern bool GetCursorPos(out Point point);
    [DllImport("user32.dll")] private static extern bool ClientToScreen(nint window, ref Point point);

    public static (int X, int Y) Pointer()
    {
        GetCursorPos(out var point);
        return (point.X, point.Y);
    }

    public static (int X, int Y) FromClient(nint window, int x, int y)
    {
        var point = new Point { X = x, Y = y };
        ClientToScreen(window, ref point);
        return (point.X, point.Y);
    }
}
