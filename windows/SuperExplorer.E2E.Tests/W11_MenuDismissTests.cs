using System.Runtime.InteropServices;
using System.Text;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_11 · A real popup closes like a native one: a click anywhere outside it, Esc, or another window coming forward. Real input,
/// the real menu (class #32768); nothing is chosen. Fixtures only.
/// </summary>
public class W11_MenuDismissTests
{
    private delegate bool EnumProc(nint window, nint parameter);

    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumProc proc, nint parameter);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(nint window);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassNameW(nint window, StringBuilder text, int max);
    [DllImport("user32.dll")] private static extern nint GetForegroundWindow();
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(nint window);

    [StructLayout(LayoutKind.Sequential)] private struct Box { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] private static extern bool GetWindowRect(nint window, out Box box);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(nint window, out uint process);

    private static string Describe(nint window)
    {
        GetWindowRect(window, out var box);
        GetWindowThreadProcessId(window, out var pid);
        return $"{window} pid {pid} [{box.Left},{box.Top},{box.Right},{box.Bottom}]";
    }

    private static HashSet<int> ours = [];
    private static string program = "", programPath = "";
    private static void Refresh() => ours = System.Diagnostics.Process.GetProcessesByName(program).Where(p =>
    {
        try { return string.Equals(p.MainModule?.FileName, programPath, StringComparison.OrdinalIgnoreCase); }
        catch (Exception) { return false; }
    }).Select(p => p.Id).ToHashSet();

    /// <summary>Menus of the app and of its helper (the same program), never another program's.</summary>
    private static List<nint> MenuWindows()
    {
        if (program != "") Refresh();
        var found = new List<nint>();
        EnumWindows((window, _) =>
        {
            GetWindowThreadProcessId(window, out var pid);
            if (!ours.Contains((int)pid)) return true;
            var name = new StringBuilder(64);
            GetClassNameW(window, name, 64);
            if (name.ToString() != "#32768" || !IsWindowVisible(window)) return true;
            GetWindowRect(window, out var box);
            if (box.Right - box.Left > 1 && box.Bottom - box.Top > 1) found.Add(window);
            return true;
        }, 0);
        return found;
    }

    private static async Task<bool> WaitAsync(Func<bool> done, int milliseconds)
    {
        for (var waited = 0; waited < milliseconds; waited += 50)
        {
            if (done()) return true;
            await Task.Delay(50);
        }
        return done();
    }

    private static async Task Dismissed(string how, int app, Func<Task> open, Func<Task> dismiss)
    {
        Assert.True(MenuWindows().Count == 0, "a menu was up before: " + string.Join(",", MenuWindows().Select(Describe)));
        await open();
        Refresh();
        Assert.True(await WaitAsync(() => MenuWindows().Count > 0, 5000), "the real menu did not come up");
        GetWindowThreadProcessId(GetForegroundWindow(), out var front);
        var menuPid = MenuWindows().Select(w => { GetWindowThreadProcessId(w, out var id); return id; }).FirstOrDefault();
        var note = $"foreground pid {front}, menu pid {menuPid}, app pid {app}";
        await dismiss();
        Assert.True(await WaitAsync(() => MenuWindows().Count == 0, 2000), $"the menu stayed after: {how} ({note})");
    }

    [Fact]
    public async Task TheMenuClosesLikeANativeOne()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["a.txt"] = "a", ["b.txt"] = "b" });
        var a = fixture.At("a.txt");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitForElementAsync("entry:" + a);
            var running = System.Diagnostics.Process.GetProcessById(app.ProcessId);
            program = running.ProcessName;
            programPath = running.MainModule!.FileName;
            Refresh();
            var area = app.Element("list")!.Bounds;
            var far = (area.X + 20, 12.0); // the title bar's corner, far from where the menu comes up

            foreach (var onFile in new[] { false, true })
            {
                var what = onFile ? "a file" : "the folder background";
                Task Open() => onFile
                    ? app.RightClickAsync("entry:" + a)
                    : app.ClickAtAsync(area.X + area.Width / 2, area.Y + area.Height - 40, button: MouseButton.Right);

                // a click outside it
                await app.WithInputAsync(() => Dismissed("a click outside, " + what, app.ProcessId, Open, () => app.ClickAtAsync(far.Item1, far.Item2)));

                // Esc
                await app.WithInputAsync(() => Dismissed("Esc, " + what, app.ProcessId, Open, () => app.KeyAsync("escape")));

                // another window coming forward (what Alt+Tab does)
                var other = GetForegroundWindow();
                await app.WithInputAsync(() => Dismissed("another window coming forward, " + what, app.ProcessId, Open, async () =>
                {
                    var taskbar = FindTaskbar();
                    SetForegroundWindow(taskbar);
                    await Task.Delay(300);
                }));
                _ = other;
            }
        });
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern nint FindWindowW(string cls, string? title);
    private static nint FindTaskbar() => FindWindowW("Shell_TrayWnd", null);
}
