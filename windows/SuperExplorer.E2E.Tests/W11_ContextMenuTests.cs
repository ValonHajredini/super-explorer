using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_11 · The right-click menu, Open with and Properties. The menu is built by the helper process and read from the app's state
/// (a real popup is modal). Fixtures only; no line of another program is ever chosen.
/// </summary>
public class W11_ContextMenuTests
{
    private static string Row(string path) => "entry:" + path;

    private static JsonElement Menu(AppState state) => state.Feature("contextmenu");

    private sealed record Line(string Id, string Title, string Verb, bool Enabled, bool Checked, bool IsDefault, bool Separator,
        List<Line> Children);

    private static List<Line> Lines(JsonElement items) => items.ValueKind != JsonValueKind.Array ? [] : items.EnumerateArray()
        .Select(i => new Line(i.GetProperty("id").GetString()!, i.GetProperty("title").GetString()!,
            i.GetProperty("verb").GetString()!, i.GetProperty("enabled").GetBoolean(), i.GetProperty("checked").GetBoolean(),
            i.GetProperty("isDefault").GetBoolean(), i.GetProperty("separator").GetBoolean(),
            i.TryGetProperty("children", out var children) ? Lines(children) : []))
        .ToList();

    private static List<Line> Items(AppState state) => Lines(Menu(state).GetProperty("items"));

    /// <summary>The app's own lines, which stand above Windows': ids, with "-" for a separator.</summary>
    private static List<string> Own(List<Line> lines)
    {
        var own = lines.TakeWhile(l => l.Separator || l.Id.Length > 0).Select(l => l.Separator ? "-" : l.Id).ToList();
        if (own.Count > 0 && own[^1] == "-") own.RemoveAt(own.Count - 1);
        return own;
    }

    private static List<string> Verbs(List<Line> lines) => lines.Select(l => l.Verb.ToLowerInvariant()).Where(v => v != "").ToList();

    private static List<string> Selected(AppState state) => state.Pane.SelectedNames.Order().ToList();

    private static async Task Select(SuperExplorerApp app, params string[] paths)
    {
        await app.WaitForElementAsync(Row(paths[0]));
        await app.SelectAsync(Row(paths[0]));
        foreach (var path in paths.Skip(1)) app.AddToSelection(Row(path));
        var names = paths.Select(p => Path.GetFileName(p)).Order().ToList();
        await app.WaitUntilStateAsync("selected " + string.Join(", ", names), s => Selected(s).SequenceEqual(names));
    }

    private static async Task<AppState> Build(SuperExplorerApp app)
    {
        await app.SendAsync("contextmenu.build");
        return await app.StateAsync();
    }

    private static Task Choose(SuperExplorerApp app, string? line = null, string? verb = null) =>
        app.SendAsync("contextmenu.choose", new Dictionary<string, object?> { ["line"] = line, ["verb"] = verb });

    private static async Task<List<string>> HelperWindows(SuperExplorerApp app) =>
        (await app.SendAsync("contextmenu.windows")).EnumerateArray().Select(t => t.GetString()!).ToList();

    private static async Task WaitForWindow(SuperExplorerApp app, string startsWith)
    {
        for (var i = 0; i < 100; i++)
        {
            if ((await HelperWindows(app)).Any(t => t.StartsWith(startsWith, StringComparison.OrdinalIgnoreCase))) return;
            await Task.Delay(100);
        }
        throw new E2EException($"No window titled {startsWith}…; open: {string.Join(" | ", await HelperWindows(app))}");
    }

    private static async Task CloseWindows(SuperExplorerApp app)
    {
        for (var i = 0; i < 100; i++)
        {
            if ((await HelperWindows(app)).Count == 0) return;
            await app.SendAsync("contextmenu.closewindows");
            await Task.Delay(100);
        }
        throw new E2EException("The helper's windows did not close: " + string.Join(" | ", await HelperWindows(app)));
    }

    [Fact]
    public async Task TheMenuOfAFileSeveralItemsAFolderAndTheBackground()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["note.txt"] = "n", ["other.txt"] = "o", ["Folder/inside.txt"] = "i",
        });
        var note = fixture.At("note.txt");
        var other = fixture.At("other.txt");
        var folder = fixture.At("Folder");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            // one file: the app's lines in their places, then Windows' own
            await Select(app, note);
            var state = await Build(app);
            Assert.True(Menu(state).GetProperty("shellLoaded").GetBoolean());
            Assert.Equal([note], Menu(state).GetProperty("paths").EnumerateArray().Select(p => p.GetString()!));
            var lines = Items(state);
            Assert.Equal(["open", "openwith", "-", "compress", "dropstack.add", "superdrop.send", "tags", "copy-as-path"], Own(lines)); // Super Drop's line sits after Share / Drop Stack, as on the Mac (rule book §18)
            Assert.True(lines[0].IsDefault);
            var verbs = Verbs(lines);
            Assert.Contains("properties", verbs);
            Assert.Contains("delete", verbs);
            Assert.Contains("cut", verbs);
            Assert.Contains("copy", verbs);
            Assert.Contains("rename", verbs);
            Assert.DoesNotContain("open", verbs); // the app's "Open" stands instead
            Assert.DoesNotContain("openas", verbs);
            Assert.DoesNotContain("copyaspath", verbs);

            // Open with: the default first and marked, "Choose another app" last
            var openWith = lines.Single(l => l.Id == "openwith").Children;
            Assert.Equal("Choose another app", openWith[^1].Title);
            var apps = openWith.Where(l => l.Id.StartsWith("openwith.app:")).ToList();
            Assert.NotEmpty(apps);
            Assert.EndsWith("(default)", apps[0].Title);
            Assert.DoesNotContain(apps.Skip(1), l => l.Title.EndsWith("(default)"));
            var listed = Menu(state).GetProperty("apps").EnumerateArray().ToList();
            Assert.Equal(apps.Count, listed.Count);
            Assert.True(listed[0].GetProperty("isDefault").GetBoolean());

            // several items, a folder among them: no Open with, and Windows' menu is for all of them
            await Select(app, note, other, folder);
            state = await Build(app);
            Assert.Equal(3, Menu(state).GetProperty("paths").GetArrayLength());
            lines = Items(state);
            Assert.DoesNotContain(lines, l => l.Id == "openwith");
            Assert.Contains("properties", Verbs(lines));

            // Copy as path, chosen from the menu
            await Choose(app, line: "copy-as-path");
            var text = File.ReadAllText(Path.Combine(app.UserData, "clipboard-text.txt"));
            Assert.Equal(new[] { folder, note, other }.Select(p => $"\"{p}\"").Order(), text.Split("\r\n").Order());

            // a folder: Open in new tab / window and Add to Sidebar, in their places
            await Select(app, folder);
            state = await Build(app);
            Assert.Equal(["open", "open-in-new-tab", "open-in-new-window", "-", "new-group", "compress", "dropstack.add", "superdrop.send", "add-to-sidebar", "terminal-here", "tags", "copy-as-path"], Own(Items(state)));
            await Choose(app, line: "add-to-sidebar");
            await app.WaitForElementAsync("sidebar:" + folder);

            // the background: View, Sort by, Refresh, Paste, then the folder's Windows menu with its "New"
            await app.SelectAsync(Row(folder));
            app.RemoveFromSelection(Row(folder));
            await app.WaitUntilStateAsync("nothing selected", s => s.Pane.SelectedNames.Count == 0);
            state = await Build(app);
            Assert.True(Menu(state).GetProperty("background").GetBoolean());
            lines = Items(state);
            Assert.Equal(["view", "sort", "refresh", "-", "paste", "-", "terminal-here-background"], Own(lines));
            Assert.False(lines.Single(l => l.Id == "paste").Enabled);
            Assert.True(lines.Single(l => l.Id == "view").Children.Single(l => l.Id == "view.as-list").Checked);
            Assert.Contains("properties", Verbs(lines));
            Assert.DoesNotContain("paste", Verbs(lines));
            var windowsNew = lines.SelectMany(l => l.Children).Where(l => l.Verb.Equals("NewFolder", StringComparison.OrdinalIgnoreCase));
            Assert.Single(windowsNew);

            // a line of the app's submenu
            await Choose(app, line: "view.as-icons");
            await app.WaitUntilStateAsync("icons", s => s.Pane.ViewMode == "icon");

            // and one of Windows' "New" lines, which Windows runs
            var before = Directory.GetDirectories(fixture.Path).Length;
            await Build(app);
            await Choose(app, verb: "NewFolder");
            await app.WaitUntilAsync("the new folder", _ => Directory.GetDirectories(fixture.Path).Length == before + 1);
        });
    }

    [Fact]
    public async Task WindowsLinesTheAppDoesItself()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["a.txt"] = "a", ["b.txt"] = "b",
        });
        var a = fixture.At("a.txt");
        var b = fixture.At("b.txt");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            // Copy: the app's own clipboard. (Windows' Paste on a folder follows the real clipboard, which a test never touches.)
            await Select(app, a);
            await Build(app);
            await Choose(app, verb: "copy");
            await app.WaitUntilStateAsync("copied", s => s.App.Clipboard is { Cut: false, Paths: [var only] } && only == a);

            // Delete: the app's Recycle Bin (the test's folder), written in its journal
            await Select(app, b);
            await Build(app);
            await Choose(app, verb: "delete");
            var state = await app.WaitUntilStateAsync("recycled",
                s => !File.Exists(b) && s.Feature("fileops").GetProperty("journal").EnumerateArray()
                    .Any(e => e.GetProperty("op").GetString() == "Recycle"));
            Assert.True(File.Exists(a));

            // Rename: in place
            await Select(app, a);
            await Build(app);
            await Choose(app, verb: "rename");
            await app.WaitUntilStateAsync("renaming",
                s => s.Feature("fileops").GetProperty("rename") is { ValueKind: JsonValueKind.Object });
        });
    }

    [Fact]
    public async Task RightClicksKeepOrMoveTheSelection()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["a.txt"] = "a", ["b.txt"] = "b", ["c.txt"] = "c", ["Pinned"] = Fixture.Dir,
        });
        var a = fixture.At("a.txt");
        var b = fixture.At("b.txt");
        var c = fixture.At("c.txt");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            async Task<AppState> Opened(int built)
            {
                var state = await app.WaitUntilStateAsync("the menu", s => Menu(s).GetProperty("built").GetInt32() == built
                    && Menu(s).GetProperty("open").GetBoolean());
                return state;
            }

            async Task Closed()
            {
                await app.SendAsync("contextmenu.close");
                await app.WaitUntilStateAsync("closed", s => !Menu(s).GetProperty("open").GetBoolean());
            }

            foreach (var (view, start) in new[] { ("list", 0), ("icon", 3) })
            {
                if (view == "icon") Assert.True(await app.CommandAsync("view.as-icons"));
                await app.WaitUntilStateAsync(view, s => s.Pane.ViewMode == view);
                await Select(app, a, b);

                // on one of the two selected: both stay
                await app.RightClickAsync(Row(b));
                var state = await Opened(start + 1);
                Assert.Equal(["a.txt", "b.txt"], Selected(state));
                Assert.Equal(2, Menu(state).GetProperty("paths").GetArrayLength());
                await Closed();

                // on another: that one alone
                await app.RightClickAsync(Row(c));
                state = await Opened(start + 2);
                Assert.Equal(["c.txt"], Selected(state));
                Assert.Equal([c], Menu(state).GetProperty("paths").EnumerateArray().Select(p => p.GetString()!));
                await Closed();

                // on empty space: nothing selected, the folder's menu
                var area = app.Element(view == "list" ? "list" : "icon-grid")!.Bounds;
                await app.ClickAtAsync(area.X + area.Width / 2, area.Y + area.Height - 40, button: MouseButton.Right);
                state = await Opened(start + 3);
                Assert.Empty(Selected(state));
                Assert.True(Menu(state).GetProperty("background").GetBoolean());
                await Closed();
            }

            // the keyboard's way in (Shift+F10, as the menu key): the menu of what is selected
            await Select(app, a);
            await app.KeyAsync("shift+f10");
            var keyed = await Opened(7);
            Assert.Equal([a], Menu(keyed).GetProperty("paths").EnumerateArray().Select(p => p.GetString()!));
            await Closed();
        });
    }

    [Fact]
    public async Task PropertiesAndCopyAsPath()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["props.txt"] = "p", ["more.txt"] = "m" });
        var file = fixture.At("props.txt");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await Select(app, file);
            try
            {
                // Alt+Enter, with the keys
                await app.KeyAsync("alt+enter");
                await WaitForWindow(app, "props");
                await CloseWindows(app);

                // the menu's Properties line
                await Build(app);
                await Choose(app, verb: "properties");
                await WaitForWindow(app, "props");
                await CloseWindows(app);

                // several items: one window for them all
                await Select(app, file, fixture.At("more.txt"));
                Assert.True(await app.CommandAsync("file.properties"));
                for (var i = 0; i < 100 && (await HelperWindows(app)).Count == 0; i++) await Task.Delay(100);
                Assert.Contains(await HelperWindows(app), t => t.Contains("props") || t.Contains("more"));
            }
            finally { await CloseWindows(app); }

            // Copy as path, with the keys
            await Select(app, file);
            await app.KeyAsync("ctrl+shift+c");
            var copied = Path.Combine(app.UserData, "clipboard-text.txt");
            await app.WaitUntilAsync("the path", _ => File.Exists(copied));
            Assert.Equal($"\"{file}\"", File.ReadAllText(copied));
        });
    }

    [Fact]
    public async Task SidebarRowsHaveTheirMenus()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Work/a.txt"] = "a" });
        var work = fixture.At("Work");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await Select(app, work);
            Assert.True(await app.CommandAsync("favorites.add"));
            await app.WaitForElementAsync("sidebar:" + work);

            await app.WithInputAsync(async () =>
            {
                await app.RightClickAsync("sidebar:" + work);
                await app.WaitForElementAsync("sidebar.menu:properties");
                await app.WaitForElementAsync("sidebar.menu:windows-menu");
                await app.ClickAsync("sidebar.menu:copy-as-path");
            });
            var copied = Path.Combine(app.UserData, "clipboard-text.txt");
            await app.WaitUntilAsync("the path", _ => File.Exists(copied));
            Assert.Equal($"\"{work}\"", File.ReadAllText(copied));

            // Windows' own menu for the row's folder, with the row's lines on top
            await app.SendAsync("contextmenu.sidebar", new Dictionary<string, object?> { ["path"] = work });
            var lines = Items(await app.StateAsync());
            Assert.Equal(["sidebar:open", "sidebar:open-in-new-tab", "sidebar:open-in-new-window"], Own(lines).Take(3));
            Assert.Contains("sidebar:copy-as-path", Own(lines));
            var verbs = Verbs(lines);
            Assert.Contains("properties", verbs);
            Assert.DoesNotContain("delete", verbs); // a row is not the pane's selection
            Assert.DoesNotContain("rename", verbs);
            await Choose(app, line: "sidebar:open");
            await app.WaitUntilStateAsync("in Work", s => s.Pane.Path == work);
        });
    }

    [Theory]
    [InlineData("light")]
    [InlineData("dark")]
    public async Task TheMenuAsItLooks(string appearance)
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["note.txt"] = "n" });
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitForElementAsync(Row(fixture.At("note.txt")));
            await app.WithInputAsync(async () =>
            {
                await app.RightClickAsync(Row(fixture.At("note.txt")));
                var state = await app.WaitUntilStateAsync("the menu", s => Menu(s).GetProperty("open").GetBoolean());
                var suffix = appearance == "dark" ? "-dark" : "";
                await app.ScreenshotMenuAsync(Menu(state).GetProperty("helper").GetInt32(), "w_11-context-menu" + suffix);
                await app.SendAsync("contextmenu.close");
                await app.WaitUntilStateAsync("closed", s => !Menu(s).GetProperty("open").GetBoolean());
            });
        }, appearance: appearance);
    }

    [Theory]
    [InlineData("hang")]
    [InlineData("crash")]
    public async Task AShellExtensionThatHangsOrCrashesLeavesTheAppRunning(string fault)
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["a.txt"] = "a" });
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await Select(app, fixture.At("a.txt"));
            var first = Menu(await Build(app)).GetProperty("helper").GetInt32();
            Assert.NotEqual(0, first);

            await app.SendAsync("contextmenu.fault", new Dictionary<string, object?> { ["fault"] = fault });
            var state = await Build(app);
            // the app's lines, with those Windows would have brought, from a new helper
            Assert.False(Menu(state).GetProperty("shellLoaded").GetBoolean());
            Assert.Equal(1, Menu(state).GetProperty("fallbacks").GetInt32());
            Assert.Equal(["open", "openwith", "-", "cut", "copy", "delete", "rename", "-", "compress", "dropstack.add", "share", "superdrop.send", "tags", "copy-as-path", "-", "properties"],
                Own(Items(state)));
            Assert.NotEqual(first, Menu(state).GetProperty("helper").GetInt32());

            // and the next one has Windows' part again
            Assert.True(Menu(await Build(app)).GetProperty("shellLoaded").GetBoolean());
        });
    }
}
