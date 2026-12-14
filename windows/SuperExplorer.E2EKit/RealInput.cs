using System.Drawing;
using System.Runtime.InteropServices;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.UI.HiDpi;
using Windows.Win32.UI.Input.KeyboardAndMouse;
using Windows.Win32.UI.WindowsAndMessaging;

namespace SuperExplorer.E2EKit;

/// <summary>
/// <c>SendInput</c> — what a real mouse and keyboard do — with the guards that keep it in the test's own window: nothing is clicked
/// unless the window under the point belongs to the app, and no key is sent unless the app has the keyboard.
/// </summary>
internal static class RealInput
{
    /// <summary>Screen coordinates are physical pixels, as UI Automation reports them, on every monitor scale (per thread).</summary>
    public static void UsePhysicalPixels() =>
        PInvoke.SetThreadDpiAwarenessContext((DPI_AWARENESS_CONTEXT)(nint)(-4) /* per monitor v2 */);

    private static unsafe uint ProcessOf(HWND window)
    {
        uint id = 0;
        _ = PInvoke.GetWindowThreadProcessId(window, &id);
        return id;
    }

    public static bool Owns(int processId, Point point)
    {
        var at = PInvoke.WindowFromPoint(point);
        return !at.IsNull && ProcessOf(PInvoke.GetAncestor(at, GET_ANCESTOR_FLAGS.GA_ROOT)) == processId;
    }

    public static bool HasKeyboard(int processId)
    {
        var front = PInvoke.GetForegroundWindow();
        return !front.IsNull && ProcessOf(front) == processId;
    }

    /// <summary>The program that has the keyboard now, for an error message.</summary>
    public static string FrontOwner()
    {
        var front = PInvoke.GetForegroundWindow();
        if (front.IsNull) return "no window is in front";
        var id = (int)ProcessOf(front);
        try
        {
            using var process = System.Diagnostics.Process.GetProcessById(id);
            return $"{process.ProcessName}, process {id}";
        }
        catch (ArgumentException) { return $"process {id}"; }
    }

    /// <summary>
    /// Brings the window to the front and gives it the keyboard. Windows only lets the process that sent the last input do that,
    /// so an empty mouse move is sent first.
    /// </summary>
    public static unsafe bool Activate(HWND window)
    {
        PInvoke.SetWindowPos(window, (HWND)(nint)(-1) /* topmost */, 0, 0, 0, 0,
            SET_WINDOW_POS_FLAGS.SWP_NOMOVE | SET_WINDOW_POS_FLAGS.SWP_NOSIZE | SET_WINDOW_POS_FLAGS.SWP_SHOWWINDOW);
        Nudge();
        PInvoke.SetForegroundWindow(window);
        if (PInvoke.GetForegroundWindow() != window)
        {
            uint ignored = 0;
            var thread = PInvoke.GetWindowThreadProcessId(PInvoke.GetForegroundWindow(), &ignored);
            var mine = PInvoke.GetCurrentThreadId();
            if (PInvoke.AttachThreadInput(mine, thread, true))
            {
                PInvoke.SetForegroundWindow(window);
                PInvoke.AttachThreadInput(mine, thread, false);
            }
        }
        for (var i = 0; i < 100 && PInvoke.GetForegroundWindow() != window; i++) Thread.Sleep(20);
        return PInvoke.GetForegroundWindow() == window;
    }

    /// <summary>Puts the developer's window back in front and the pointer back where it was.</summary>
    public static void Restore(HWND own, HWND previous, Point cursor)
    {
        PInvoke.SetWindowPos(own, (HWND)(nint)(-2) /* not topmost */, 0, 0, 0, 0,
            SET_WINDOW_POS_FLAGS.SWP_NOMOVE | SET_WINDOW_POS_FLAGS.SWP_NOSIZE | SET_WINDOW_POS_FLAGS.SWP_NOACTIVATE);
        if (!previous.IsNull && previous != own && PInvoke.IsWindow(previous))
        {
            Nudge();
            PInvoke.SetForegroundWindow(previous);
        }
        PInvoke.SetCursorPos(cursor.X, cursor.Y);
    }

    public static (HWND Window, Point Cursor) Current()
    {
        PInvoke.GetCursorPos(out var cursor);
        return (PInvoke.GetForegroundWindow(), cursor);
    }

    public static TimeSpan DoubleClickTime => TimeSpan.FromMilliseconds(PInvoke.GetDoubleClickTime());

    // MARK: mouse

    private static void Nudge() => Send(Mouse(MOUSE_EVENT_FLAGS.MOUSEEVENTF_MOVE, 0, 0));

    public static void MoveTo(Point point)
    {
        int left = PInvoke.GetSystemMetrics(SYSTEM_METRICS_INDEX.SM_XVIRTUALSCREEN);
        int top = PInvoke.GetSystemMetrics(SYSTEM_METRICS_INDEX.SM_YVIRTUALSCREEN);
        int width = PInvoke.GetSystemMetrics(SYSTEM_METRICS_INDEX.SM_CXVIRTUALSCREEN);
        int height = PInvoke.GetSystemMetrics(SYSTEM_METRICS_INDEX.SM_CYVIRTUALSCREEN);
        // as input, not SetCursorPos: WinUI only hears of a move that arrives as one
        Send(Mouse(
            MOUSE_EVENT_FLAGS.MOUSEEVENTF_MOVE | MOUSE_EVENT_FLAGS.MOUSEEVENTF_ABSOLUTE | MOUSE_EVENT_FLAGS.MOUSEEVENTF_VIRTUALDESK,
            (int)(((point.X - left) * 65536L + 32768) / width), (int)(((point.Y - top) * 65536L + 32768) / height)));
        PInvoke.GetCursorPos(out var at);
        if (at != point) PInvoke.SetCursorPos(point.X, point.Y); // rounding, or the input has not landed yet
    }

    public static void Button(MouseButton button, bool down)
    {
        var (press, release, data) = button switch
        {
            MouseButton.Middle => (MOUSE_EVENT_FLAGS.MOUSEEVENTF_MIDDLEDOWN, MOUSE_EVENT_FLAGS.MOUSEEVENTF_MIDDLEUP, 0u),
            MouseButton.Right => (MOUSE_EVENT_FLAGS.MOUSEEVENTF_RIGHTDOWN, MOUSE_EVENT_FLAGS.MOUSEEVENTF_RIGHTUP, 0u),
            // XBUTTON1 and XBUTTON2
            MouseButton.Back => (MOUSE_EVENT_FLAGS.MOUSEEVENTF_XDOWN, MOUSE_EVENT_FLAGS.MOUSEEVENTF_XUP, 1u),
            MouseButton.Forward => (MOUSE_EVENT_FLAGS.MOUSEEVENTF_XDOWN, MOUSE_EVENT_FLAGS.MOUSEEVENTF_XUP, 2u),
            _ => (MOUSE_EVENT_FLAGS.MOUSEEVENTF_LEFTDOWN, MOUSE_EVENT_FLAGS.MOUSEEVENTF_LEFTUP, 0u),
        };
        var input = Mouse(down ? press : release, 0, 0);
        input.Anonymous.mi.mouseData = data;
        Send(input);
    }

    // MARK: keyboard

    private static readonly Dictionary<string, VIRTUAL_KEY> Named = new()
    {
        ["ctrl"] = VIRTUAL_KEY.VK_CONTROL, ["control"] = VIRTUAL_KEY.VK_CONTROL, ["shift"] = VIRTUAL_KEY.VK_SHIFT,
        ["alt"] = VIRTUAL_KEY.VK_MENU, ["win"] = VIRTUAL_KEY.VK_LWIN,
        ["up"] = VIRTUAL_KEY.VK_UP, ["down"] = VIRTUAL_KEY.VK_DOWN, ["left"] = VIRTUAL_KEY.VK_LEFT, ["right"] = VIRTUAL_KEY.VK_RIGHT,
        ["enter"] = VIRTUAL_KEY.VK_RETURN, ["return"] = VIRTUAL_KEY.VK_RETURN, ["escape"] = VIRTUAL_KEY.VK_ESCAPE,
        ["esc"] = VIRTUAL_KEY.VK_ESCAPE, ["tab"] = VIRTUAL_KEY.VK_TAB, ["space"] = VIRTUAL_KEY.VK_SPACE,
        ["delete"] = VIRTUAL_KEY.VK_DELETE, ["backspace"] = VIRTUAL_KEY.VK_BACK, ["home"] = VIRTUAL_KEY.VK_HOME,
        ["end"] = VIRTUAL_KEY.VK_END, ["pageup"] = VIRTUAL_KEY.VK_PRIOR, ["pagedown"] = VIRTUAL_KEY.VK_NEXT,
    };

    private static readonly HashSet<VIRTUAL_KEY> Extended =
    [
        VIRTUAL_KEY.VK_UP, VIRTUAL_KEY.VK_DOWN, VIRTUAL_KEY.VK_LEFT, VIRTUAL_KEY.VK_RIGHT, VIRTUAL_KEY.VK_DELETE,
        VIRTUAL_KEY.VK_HOME, VIRTUAL_KEY.VK_END, VIRTUAL_KEY.VK_PRIOR, VIRTUAL_KEY.VK_NEXT, VIRTUAL_KEY.VK_LWIN,
    ];

    /// <summary>A key by the name commands use ("ctrl", "up", "f5", "h", ".").</summary>
    public static VIRTUAL_KEY Key(string name)
    {
        var lower = name.ToLowerInvariant();
        if (Named.TryGetValue(lower, out var key)) return key;
        if (lower.Length > 1 && lower[0] == 'f' && int.TryParse(lower.AsSpan(1), out var n) && n is >= 1 and <= 24)
            return (VIRTUAL_KEY)((int)VIRTUAL_KEY.VK_F1 + n - 1);
        if (lower.Length == 1 && PInvoke.VkKeyScan(lower[0]) is var scanned && scanned != -1) return (VIRTUAL_KEY)(scanned & 0xFF);
        throw new E2EException($"No key called \"{name}\".");
    }

    public static void KeyEvent(VIRTUAL_KEY key, bool down)
    {
        var flags = (down ? 0 : KEYBD_EVENT_FLAGS.KEYEVENTF_KEYUP) | (Extended.Contains(key) ? KEYBD_EVENT_FLAGS.KEYEVENTF_EXTENDEDKEY : 0);
        Send(Keyboard(key, 0, flags));
    }

    public static void Character(char character)
    {
        Send(Keyboard(0, character, KEYBD_EVENT_FLAGS.KEYEVENTF_UNICODE));
        Send(Keyboard(0, character, KEYBD_EVENT_FLAGS.KEYEVENTF_UNICODE | KEYBD_EVENT_FLAGS.KEYEVENTF_KEYUP));
    }

    private static INPUT Mouse(MOUSE_EVENT_FLAGS flags, int x, int y) => new()
    {
        type = INPUT_TYPE.INPUT_MOUSE,
        Anonymous = new() { mi = new MOUSEINPUT { dx = x, dy = y, dwFlags = flags } },
    };

    private static INPUT Keyboard(VIRTUAL_KEY key, ushort scan, KEYBD_EVENT_FLAGS flags) => new()
    {
        type = INPUT_TYPE.INPUT_KEYBOARD,
        Anonymous = new() { ki = new KEYBDINPUT { wVk = key, wScan = scan, dwFlags = flags } },
    };

    private static unsafe void Send(INPUT input)
    {
        if (PInvoke.SendInput(new ReadOnlySpan<INPUT>(&input, 1), sizeof(INPUT)) != 1)
            throw new E2EException($"Windows refused the input (error {Marshal.GetLastPInvokeError()}): is the screen locked?");
    }
}
