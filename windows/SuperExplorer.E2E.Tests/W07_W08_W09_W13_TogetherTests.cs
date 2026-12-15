using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// Tabs (w_07), the icon view (w_08), the file operations (w_09) and the sidebar (w_13) at work together. Fixtures only; the
/// clipboard and the Recycle Bin are the test's own.
/// </summary>
public class W07_W08_W09_W13_TogetherTests
{
    private static string Row(string path) => "entry:" + path;

    private static Task<AppState> Tabs(SuperExplorerApp app, int active, params string[] folders) => app.WaitUntilStateAsync(
        $"tabs [{string.Join(", ", folders.Select(Path.GetFileName))}] with {active} shown",
        s => s.Window.ActiveTab == active
             && s.Window.Tabs.Select(t => t.Panes[0].Path).SequenceEqual(folders)
             && s.Pane.LoadState == "loaded");

    private static async Task Run(SuperExplorerApp app, string command) =>
        Assert.True(await app.CommandAsync(command), command + " did not run");

    private static bool Icons(AppState state) => state.Feature("icon-view").GetProperty("shown").GetBoolean();

    private static List<string> CutTiles(AppState state) => !Icons(state)
        ? []
        : state.Feature("icon-view").GetProperty("tiles").EnumerateArray().Where(t => t.GetProperty("isCut").GetBoolean())
            .Select(t => t.GetProperty("name").GetString()!).ToList();

    private static int Following(AppState state) => state.Feature("fileops").GetProperty("following").GetInt32();
    private static int Attached(AppState state) => state.Feature("volumes").GetProperty("attached").GetInt32();
    private static bool Quiet(AppState state) => state.Feature("fileops").GetProperty("busy").GetInt32() == 0;

    [Fact]
    public async Task RenameAndMoveInIconsInASecondTabThenTheSidebarAndADropOnATab()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["Work/draft.txt"] = "draft", ["Work/move me.txt"] = "moved", ["Work/Sub"] = Fixture.Dir, ["loose.txt"] = "loose",
        });
        var root = fixture.Path;
        var work = fixture.At("Work");
        var sub = fixture.At("Work/Sub");

        await SuperExplorerApp.WithAppAsync(root, async app =>
        {
            // a folder into a new tab, shown as icons there
            await app.WaitForElementAsync(Row(work));
            await app.SelectAsync(Row(work));
            await Run(app, "file.open-in-new-tab");
            await Tabs(app, 1, root, work);
            await Run(app, "view.as-icons");
            await app.WaitForElementAsync("icon-grid");
            await app.WaitForElementAsync(Row(fixture.At("Work/draft.txt")));

            // rename where the name is: the box sits centred on the tile (the second one: at the edge it is kept inside)
            await app.SelectAsync(Row(fixture.At("Work/move me.txt")));
            await app.WaitUntilStateAsync("the second tile selected", s => s.Pane.SelectedNames.SequenceEqual(["move me.txt"]));
            await app.WithInputAsync(async () =>
            {
                await Run(app, "file.rename");
                var elements = await app.WaitUntilAsync("the box", e => e.WithId("rename.box") is { Bounds.IsEmpty: false });
                var box = elements.WithId("rename.box")!.Bounds;
                var tile = elements.WithId(Row(fixture.At("Work/move me.txt")))!.Bounds;
                Assert.InRange(box.Left + box.Width / 2 - (tile.Left + tile.Width / 2), -3, 3);
                await app.TypeAsync("final");
                await app.KeyAsync("enter");
            });
            await app.WaitUntilStateAsync("renamed and selected",
                s => Quiet(s) && s.Pane.SelectedNames.SequenceEqual(["final.txt"]));
            Assert.Equal("moved", File.ReadAllText(fixture.At("Work/final.txt")));
            Assert.False(File.Exists(fixture.At("Work/move me.txt")));

            // cut there: the tile fades; paste into the folder inside
            await app.SelectAsync(Row(fixture.At("Work/draft.txt")));
            await app.WaitUntilStateAsync("selected", s => s.Pane.SelectedNames.SequenceEqual(["draft.txt"]));
            await Run(app, "edit.cut");
            await app.WaitUntilStateAsync("the tile faded", s => CutTiles(s).SequenceEqual(["draft.txt"]));
            await app.InvokeAsync(Row(sub));
            await Tabs(app, 1, root, sub);
            await Run(app, "edit.paste");
            await app.WaitUntilStateAsync("arrived", s => Quiet(s) && s.Pane.SelectedNames.SequenceEqual(["draft.txt"]));
            Assert.Equal("draft", File.ReadAllText(fixture.At("Work/Sub/draft.txt")));
            Assert.False(File.Exists(fixture.At("Work/draft.txt")));

            // pinned in the first tab, the folder is in every tab's sidebar
            await Run(app, "tab.previous");
            await Tabs(app, 0, root, sub);
            await app.WaitForElementAsync(Row(work));
            await app.SelectAsync(Row(work));
            await app.WaitUntilStateAsync("Work selected", s => s.Pane.SelectedNames.SequenceEqual(["Work"]));
            await Run(app, "favorites.add");
            await app.WaitForElementAsync("sidebar:" + work);
            await Run(app, "tab.next");
            await Tabs(app, 1, root, sub);
            await app.WaitForElementAsync("sidebar:" + work);
            await Run(app, "tab.previous");
            await Tabs(app, 0, root, sub);

            // "Open in new tab" on the sidebar's row; the folder comes as it was left, in icons, from a tab showing details
            await app.WithInputAsync(async () =>
            {
                await app.RightClickAsync("sidebar:" + work);
                await app.ClickAsync("sidebar.menu:open-in-new-tab");
            });
            await Tabs(app, 1, root, work, sub);
            await app.WaitUntilStateAsync("Work in icons", s => s.Pane.ViewMode == "icon" && Icons(s));
            // what the picture should show
            await app.WaitUntilAsync("the new tab in the strip",
                e => e.WithId("tab:1") is { Name: "Work" } tab && Math.Abs(tab.Bounds.Top - e.WithId("tab:0")!.Bounds.Top) < 1);
            await app.WaitUntilAsync("its tiles", e => e.WithId(Row(fixture.At("Work/final.txt"))) != null);
            await Task.Delay(700); // only for the picture: the slide is an animation that nothing reports the end of
            app.Screenshot("w_07-together");

            // a file dropped on a tab that is not the shown one moves into its folder (same drive); the source is told "copy"
            var effect = await app.DropFilesAsync([fixture.At("loose.txt")], "tab:2");
            Assert.Equal("Copy", effect);
            var state = await app.WaitUntilStateAsync("dropped", s => Quiet(s) && File.Exists(fixture.At("Work/Sub/loose.txt")));
            Assert.False(File.Exists(fixture.At("loose.txt")));
            var last = state.Feature("fileops").GetProperty("journal").EnumerateArray().Last();
            Assert.Equal("Move", last.GetProperty("op").GetString());

            // closed tabs let go of the clipboard, the drives and their folders
            state = await app.StateAsync();
            Assert.Equal((3, 3), (Following(state), Attached(state)));
            var watched = state.App.Watched;
            await Run(app, "tab.close");
            await app.WaitUntilStateAsync("two tabs", s => s.Window.Tabs.Count == 2);
            await Run(app, "tab.close");
            await app.WaitUntilStateAsync("one tab, one of everything",
                s => s.Window.Tabs.Count == 1 && Following(s) == 1 && Attached(s) == 1 && s.App.Watched < watched);
        });
    }

    [Fact]
    public async Task EjectingTakesEveryTabAndWindowOffTheDrive()
    {
        using var home = Fixture.MakeHome();
        using var drives = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Stick/Photos/a.jpg"] = "x" });
        var stick = drives.At("Stick");
        var photos = drives.At("Stick/Photos");

        await SuperExplorerApp.WithAppAsync(photos, async app =>
        {
            await app.WaitForElementAsync("sidebar:" + stick);
            await Run(app, "tab.new");
            await app.WaitUntilStateAsync("two tabs", s => s.Window.Tabs.Count == 2 && s.Pane.LoadState == "loaded");
            await Run(app, "window.new");
            await app.WaitUntilStateAsync("a second window", s => s.Windows.Count == 2
                && s.Windows.SelectMany(w => w.Tabs).All(t => t.Panes[0].Path == photos && t.Panes[0].LoadState == "loaded"));

            await Run(app, "volumes.eject");
            await app.WaitUntilStateAsync("every tab at home, the drive gone", s =>
                s.Windows.SelectMany(w => w.Tabs).Select(t => t.Panes[0].Path).SequenceEqual([home.Path, home.Path, home.Path])
                && s.Feature("volumes").GetProperty("ejects").EnumerateArray().Select(e => e.GetString()).SequenceEqual([stick]));
            // a watched folder cannot have a folder above it renamed: this works only when every watch was released
            Directory.Move(stick, stick + " out");
        }, home: home.Path, env: new Dictionary<string, string> { ["SE_VOLUMES_DIR"] = drives.Path });
    }
}
