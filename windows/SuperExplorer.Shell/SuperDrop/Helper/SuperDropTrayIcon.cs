using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using SuperExplorer.Core.SuperDrop;
using static SuperExplorer.Shell.ContextMenu.MenuNative;

namespace SuperExplorer.Shell.SuperDrop.Helper;

/// <summary>
/// The helper's whole window system: one hidden message window, one notification icon (the app's own icon, with a dot while a question waits), one popup menu.
/// No WinUI, no WinForms: a Win32 message loop on the thread that calls <see cref="Run"/>. The icon is put back when Explorer restarts (<c>TaskbarCreated</c>).
/// </summary>
public sealed class SuperDropTrayIcon : IDisposable
{
    private const uint WmApp2 = 0x8000 + 2, WmTray = 0x8000 + 1, WmLeftDouble = 0x203, WmLeftUp = 0x202, WmRightUp = 0x205, WmContext = 0x7B;
    private const uint NimAdd = 0, NimModify = 1, NimDelete = 2, NifMessage = 1, NifIcon = 2, NifTip = 4;
    private const uint MfString = 0, MfGrayed = 1, MfSeparator = 0x800;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct NotifyIconData
    {
        public uint Size;
        public nint Window;
        public uint Id, Flags, CallbackMessage;
        public nint Icon;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Tip;
        public uint State, StateMask;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string Info;
        public uint Version;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string InfoTitle;
        public uint InfoFlags;
        public Guid Item;
        public nint BalloonIcon;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct IconInfo { public bool IsIcon; public uint HotX, HotY; public nint Mask, Color; }

    [StructLayout(LayoutKind.Sequential)]
    private struct BitmapInfoHeader { public uint Size; public int Width, Height; public ushort Planes, BitCount; public uint Compression, SizeImage; public int XPels, YPels; public uint Used, Important; }

    [StructLayout(LayoutKind.Sequential)]
    private struct Point { public int X, Y; }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] private static extern bool Shell_NotifyIconW(uint message, ref NotifyIconData data);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] private static extern uint ExtractIconExW(string file, int index, nint[]? large, nint[]? small, uint count);
    [DllImport("user32.dll")] private static extern uint RegisterWindowMessageW([MarshalAs(UnmanagedType.LPWStr)] string name);
    [DllImport("user32.dll")] private static extern bool AppendMenuW(nint menu, uint flags, nuint id, [MarshalAs(UnmanagedType.LPWStr)] string? text);
    [DllImport("user32.dll")] private static extern bool GetCursorPos(out Point point);
    [DllImport("user32.dll")] private static extern bool DestroyWindow(nint window);
    [DllImport("user32.dll")] private static extern bool DestroyIcon(nint icon);
    [DllImport("user32.dll")] private static extern int GetSystemMetrics(int index);
    [DllImport("user32.dll")] private static extern nint GetDC(nint window);
    [DllImport("user32.dll")] private static extern int ReleaseDC(nint window, nint dc);
    [DllImport("user32.dll")] private static extern bool DrawIconEx(nint dc, int x, int y, nint icon, int width, int height, uint step, nint brush, uint flags);
    [DllImport("user32.dll")] private static extern nint CreateIconIndirect(ref IconInfo info);
    [DllImport("gdi32.dll")] private static extern nint CreateCompatibleDC(nint dc);
    [DllImport("gdi32.dll")] private static extern bool DeleteDC(nint dc);
    [DllImport("gdi32.dll")] private static extern bool DeleteObject(nint handle);
    [DllImport("gdi32.dll")] private static extern nint SelectObject(nint dc, nint handle);
    [DllImport("gdi32.dll")] private static extern nint CreateBitmap(int width, int height, uint planes, uint bits, nint data);
    [DllImport("gdi32.dll")] private static extern unsafe nint CreateDIBSection(nint dc, ref BitmapInfoHeader header, uint usage, out byte* bits, nint section, uint offset);

    private readonly string exePath;
    private readonly ConcurrentQueue<Action> posted = new();
    private readonly WindowProc proc;
    private readonly string className = "SuperExplorer.SuperDropHelper." + Environment.ProcessId;
    private nint window;
    private nint plainIcon, dotIcon;
    private uint taskbarCreated;
    private string tooltip = "";
    private bool dot;
    private bool added;
    private IReadOnlyList<SuperDropTrayLine> menu = [];
    private int commandsRun;

    /// <summary>The line of the popup menu that was chosen (its id), or a click on the icon ("open-app").</summary>
    public event Action<string>? Command;

    public SuperDropTrayIcon(string exePath)
    {
        this.exePath = exePath;
        proc = Proc;
    }

    /// <summary>True once the icon is on the tray.</summary>
    public bool IsShown => added;
    public bool HasDot => dot;
    public string Tooltip => tooltip;
    /// <summary>How many times the icon was put on the tray (more than once = Explorer restarted).</summary>
    public int Adds { get; private set; }
    public IReadOnlyList<SuperDropTrayLine> Menu => menu;

    /// <summary>Makes the window and the icon and runs the message loop on this thread until <see cref="Quit"/>.</summary>
    public int Run()
    {
        var instance = Marshal.GetHINSTANCE(typeof(SuperDropTrayIcon).Module);
        var type = new WindowClass { Proc = proc, Instance = instance, ClassName = className };
        if (RegisterClassW(ref type) == 0) return 1;
        window = CreateWindowExW(0x80 /* WS_EX_TOOLWINDOW: no taskbar button */, className, "Super Drop", 0, 0, 0, 0, 0, 0, 0, instance, 0);
        if (window == 0) return 1;
        taskbarCreated = RegisterWindowMessageW("TaskbarCreated");
        MakeIcons();
        Add();
        if (!posted.IsEmpty) PostMessageW(window, WmApp2, 0, 0);
        while (GetMessageW(out var message, 0, 0, 0) > 0)
        {
            TranslateMessage(ref message);
            DispatchMessageW(ref message);
        }
        return 0;
    }

    /// <summary>Runs <paramref name="action"/> on the loop's thread.</summary>
    public void Post(Action action)
    {
        posted.Enqueue(action);
        if (window != 0) PostMessageW(window, WmApp2, 0, 0);
    }

    /// <summary>Tooltip, dot and menu, as the helper's state is now. Safe from any thread.</summary>
    public void Update(IReadOnlyList<SuperDropTrayLine> lines, string tip, bool showDot) => Post(() =>
    {
        menu = lines;
        tooltip = tip;
        dot = showDot;
        if (added) Modify();
    });

    public void Quit() => Post(() => { Remove(); if (window != 0) DestroyWindow(window); PostQuitMessage(0); });

    /// <summary>For a test: what pressing a line does, without the modal menu.</summary>
    public void Press(string id) { commandsRun++; Command?.Invoke(id); }
    public int CommandsRun => commandsRun;

    private nint Proc(nint hwnd, uint message, nint wParam, nint lParam)
    {
        if (message == WmApp2)
        {
            while (posted.TryDequeue(out var action)) { try { action(); } catch (Exception e) when (e is InvalidOperationException or ObjectDisposedException) { } }
            return 0;
        }
        if (message == WmTray)
        {
            var mouse = (uint)(lParam.ToInt64() & 0xFFFF);
            if (mouse is WmRightUp or WmContext) ShowMenu();
            else if (mouse is WmLeftUp or WmLeftDouble) Press(SuperDropTrayMenu.OpenApp);
            return 0;
        }
        if (taskbarCreated != 0 && message == taskbarCreated) { added = false; Add(); return 0; } // Explorer restarted: the icon is gone
        return DefWindowProcW(hwnd, message, wParam, lParam);
    }

    private NotifyIconData Data(uint flags) => new()
    {
        Size = (uint)Marshal.SizeOf<NotifyIconData>(), Window = window, Id = 1, Flags = flags, CallbackMessage = WmTray,
        Icon = dot && dotIcon != 0 ? dotIcon : plainIcon, Tip = tooltip.Length > 127 ? tooltip[..127] : tooltip, Info = "", InfoTitle = "",
    };

    private void Add()
    {
        var data = Data(NifMessage | NifIcon | NifTip);
        added = Shell_NotifyIconW(NimAdd, ref data);
        if (added) Adds++;
    }

    private void Modify()
    {
        var data = Data(NifMessage | NifIcon | NifTip);
        if (!Shell_NotifyIconW(NimModify, ref data)) { added = false; Add(); }
    }

    private void Remove()
    {
        if (!added) return;
        var data = Data(0);
        Shell_NotifyIconW(NimDelete, ref data);
        added = false;
    }

    private void ShowMenu()
    {
        var popup = CreatePopupMenu();
        var ids = new Dictionary<uint, string>();
        uint next = 100;
        foreach (var line in menu)
        {
            if (line.Kind == SuperDropTrayLineKind.Separator) { AppendMenuW(popup, MfSeparator, 0, null); continue; }
            ids[next] = line.Id;
            AppendMenuW(popup, line.Enabled && line.Kind == SuperDropTrayLineKind.Item ? MfString : MfString | MfGrayed, next, line.Text.Replace("&", "&&"));
            next++;
        }
        GetCursorPos(out var at);
        SetForegroundWindow(window); // else the menu does not close when the person clicks elsewhere
        var chosen = (uint)TrackPopupMenuEx(popup, TpmRightButton | TpmReturnCmd, at.X, at.Y, window, 0);
        PostMessageW(window, 0, 0, 0);
        DestroyMenu(popup);
        if (chosen != 0 && ids.TryGetValue(chosen, out var id)) Press(id);
    }

    // ---- the icon: the app's own, and the same with a dot

    private unsafe void MakeIcons()
    {
        var size = Math.Max(16, GetSystemMetrics(49 /* SM_CXSMICON */));
        var small = new nint[1];
        if (ExtractIconExW(exePath, 0, null, small, 1) < 1 || small[0] == 0) return;
        plainIcon = small[0];
        try
        {
            var header = new BitmapInfoHeader { Size = (uint)sizeof(BitmapInfoHeader), Width = size, Height = -size, Planes = 1, BitCount = 32 };
            var screen = GetDC(0);
            var dc = CreateCompatibleDC(screen);
            var color = CreateDIBSection(screen, ref header, 0, out var pixels, 0, 0);
            ReleaseDC(0, screen);
            if (color == 0) { DeleteDC(dc); return; }
            var old = SelectObject(dc, color);
            new Span<byte>(pixels, size * size * 4).Clear();
            DrawIconEx(dc, 0, 0, plainIcon, size, size, 0, 0, 3 /* DI_NORMAL */);
            // an opaque red dot at the lower right, a white ring round it so it reads on a dark tray
            var radius = Math.Max(3.5, size / 4.0);
            double cx = size - radius - 0.5, cy = size - radius - 0.5;
            var pixel = (uint*)pixels;
            for (var y = 0; y < size; y++)
                for (var x = 0; x < size; x++)
                {
                    var d = Math.Sqrt((x + 0.5 - cx) * (x + 0.5 - cx) + (y + 0.5 - cy) * (y + 0.5 - cy));
                    if (d <= radius - 1) pixel[y * size + x] = 0xFFE81123;
                    else if (d <= radius) pixel[y * size + x] = 0xFFFFFFFF;
                }
            SelectObject(dc, old);
            DeleteDC(dc);
            var mask = CreateBitmap(size, size, 1, 1, 0);
            var info = new IconInfo { IsIcon = true, Color = color, Mask = mask };
            dotIcon = CreateIconIndirect(ref info);
            DeleteObject(color);
            DeleteObject(mask);
        }
        catch (Exception e) when (e is DllNotFoundException or EntryPointNotFoundException or ArgumentException) { }
    }

    public void Dispose()
    {
        if (plainIcon != 0) { DestroyIcon(plainIcon); plainIcon = 0; }
        if (dotIcon != 0) { DestroyIcon(dotIcon); dotIcon = 0; }
    }
}
