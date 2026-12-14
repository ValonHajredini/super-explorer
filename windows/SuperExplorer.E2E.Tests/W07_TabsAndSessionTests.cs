using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_07 · Tabs in the title bar, and windows that come back. Driven through commands and the driver (no mouse, no keyboard):
/// what needs real input is in <see cref="W07_RealInputTests"/>.
/// </summary>
public class W07_TabsAndSessionTests
{
    private static Fixture Folders() => Fixture.Make(new Dictionary<string, Fixture.Item>
    {
        ["Photos/Rome/forum.txt"] = "x",
        ["Photos/beach.txt"] = "sand",
        ["Projects/plan.md"] = "# plan",
        ["Projects/notes.txt"] = Fixture.Bytes(4000),
        ["Projects/Archive"] = Fixture.Dir,
    });

    private static Task<AppState> At(SuperExplorerApp app, string folder, int window = 0) => app.WaitUntilStateAsync(
        $"window {window} at {folder}",
        s => s.Windows.Count > window && Active(s.Windows[window]).Path == folder && Active(s.Windows[window]).LoadState == "loaded");

    private static PaneSnapshot Active(WindowState window) => window.Tabs[window.ActiveTab].Panes[window.Tabs[window.ActiveTab].ActivePane];

    private static async Task Run(SuperExplorerApp app, string command, int window = 0) =>
        Assert.True((await app.SendAsync("command", new Dictionary<string, object?> { ["commandId"] = command, ["window"] = window }))
            .GetProperty("performed").GetBoolean(), command);

    private static Task Place(SuperExplorerApp app, int window, double x, double y, double width, double height) =>
        app.SendAsync("tabs.e2e-window", new Dictionary<string, object?>
        {
            ["window"] = window, ["x"] = x, ["y"] = y, ["width"] = width, ["height"] = height,
        });

    [Fact]
    public async Task EachTabHasItsOwnFolderHistorySelectionViewAndSort()
    {
        using var fixture = Folders();
        var photos = fixture.At("Photos");
        var projects = fixture.At("Projects");

        await SuperExplorerApp.WithAppAsync(photos, async app =>
        {
            await At(app, photos);
            var first = await app.WaitForElementAsync("tab:0");
            Assert.Equal("Photos", first.Name);
            // in the title bar (a tab slides up into its place as the window appears)
            await app.WaitUntilAsync("the tab in the title bar", e => e.WithId("tab:0") is { Bounds.Top: >= 0 and < 20 });

            // a folder into a tab of its own, right after this one, and shown
            await app.SelectAsync("entry:" + fixture.At("Photos/Rome"));
            await Run(app, "file.open-in-new-tab");
            var state = await At(app, fixture.At("Photos/Rome"));
            Assert.Equal(2, state.Window.Tabs.Count);
            Assert.Equal(1, state.Window.ActiveTab);
            Assert.Equal("Rome - Super Explorer", app.WindowTitle);

            // back to the first: its selection is still there
            await Run(app, "tab.previous");
            state = await At(app, photos);
            Assert.Equal(["Rome"], state.Pane.SelectedNames);

            // a third one (Ctrl+T's command) between them, on the folder shown; it goes elsewhere and sorts its own way
            await Run(app, "tab.new");
            await app.WaitUntilStateAsync("three tabs", s => s.Window.Tabs.Count == 3 && s.Window.ActiveTab == 1);
            await app.SelectAsync("sidebar:" + app.Home + "\\Documents");
            await At(app, app.Home + "\\Documents");
            await Run(app, "go.back");
            await At(app, photos);
            await app.InvokeAsync("entry:" + fixture.At("Photos/Rome"));
            await At(app, fixture.At("Photos/Rome"));
            await app.InvokeAsync("crumb:" + fixture.Path);
            await At(app, fixture.Path);
            await app.InvokeAsync("entry:" + projects);
            await At(app, projects);
            await app.InvokeAsync("column:size");
            state = await app.WaitUntilStateAsync("sorted by size", s => s.Pane.SortKey == "size");

            var views = state.Window.Tabs.Select(t => t.Panes[0]).ToList();
            Assert.Equal([photos, projects, fixture.At("Photos/Rome")], views.Select(p => p.Path));
            Assert.Equal(["name", "size", "name"], views.Select(p => p.SortKey));
            Assert.Single(views[0].History);
            Assert.Equal([photos, fixture.At("Photos/Rome"), fixture.Path, projects], views[1].History);
            Assert.Equal(["Rome"], views[0].SelectedNames);
            Assert.Equal(["Photos", "Projects", "Rome"], Enumerable.Range(0, 3).Select(i => app.Element("tab:" + i)!.Name));

            // Ctrl+Tab goes round
            await Run(app, "tab.next");
            await At(app, fixture.At("Photos/Rome"));
            await Run(app, "tab.next");
            await At(app, photos);

            // the folder of a closed tab is no longer watched
            var before = (await app.StateAsync()).App.Watched;
            await Run(app, "tab.next");
            await At(app, projects);
            await Run(app, "tab.close");
            state = await app.WaitUntilStateAsync("two tabs, one folder less watched",
                s => s.Window.Tabs.Count == 2 && s.App.Watched == before - 1);
            Assert.Equal(fixture.At("Photos/Rome"), state.Pane.Path); // the one after it takes its place
        });
    }

    [Fact]
    public async Task EveryWindowAndTabComesBackAfterARelaunch()
    {
        using var fixture = Folders();
        using var home = Fixture.MakeHome();
        using var userData = Fixture.Make(prefix: "se-userdata");
        var photos = fixture.At("Photos");
        var projects = fixture.At("Projects");
        var rome = fixture.At("Photos/Rome");
        FrameState first = null!, second = null!;

        await SuperExplorerApp.WithAppAsync(photos, async app =>
        {
            await At(app, photos);
            await app.InvokeAsync("entry:" + rome);
            await At(app, rome);
            await Run(app, "go.back");
            await At(app, photos);
            await app.SelectAsync("entry:" + fixture.At("Photos/beach.txt"));
            await Run(app, "tab.new");
            await app.WaitUntilStateAsync("two tabs", s => s.Window.Tabs.Count == 2);
            await app.SelectAsync("sidebar:" + home.At("Downloads"));
            await At(app, home.At("Downloads"));
            await Run(app, "tab.previous");
            await At(app, photos);

            await Run(app, "window.new");
            await app.WaitUntilStateAsync("a second window", s => s.Windows.Count == 2);
            await At(app, photos, window: 1);
            await app.SendAsync("command", new Dictionary<string, object?> { ["commandId"] = "view.toggle-hidden", ["window"] = 1 });

            await Place(app, 0, 60, 60, 900, 600);
            await Place(app, 1, 220, 140, 1000, 640);
            var state = await app.WaitUntilStateAsync("placed", s => s.Windows[1].Frame!.Width == 1000);
            (first, second) = (state.Windows[0].Frame!, state.Windows[1].Frame!);
        }, home: home.Path, userData: userData.Path);

        Assert.True(File.Exists(userData.At("settings/session.json")));

        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            var state = await app.WaitUntilStateAsync("both windows", s => s.Windows.Count == 2
                && s.Windows.All(w => w.Tabs.All(t => t.Panes[0].LoadState == "loaded")));
            // told apart by their tabs: which one is in front is whatever Windows last gave the keyboard to
            var two = state.Windows.ToList().FindIndex(w => w.Tabs.Count == 2);
            var one = 1 - two;
            Assert.Equal(first, state.Windows[two].Frame);
            Assert.Equal(second, state.Windows[one].Frame);

            var tabs = state.Windows[two].Tabs.Select(t => t.Panes[0]).ToList();
            Assert.Equal([photos, home.At("Downloads")], tabs.Select(p => p.Path));
            Assert.Equal(0, state.Windows[two].ActiveTab);
            Assert.Equal(["beach.txt"], tabs[0].SelectedNames);
            Assert.Equal([photos, rome], tabs[0].History); // Forward still works
            Assert.Equal(0, tabs[0].HistoryIndex);
            Assert.False(tabs[0].ShowHidden);
            Assert.True(Active(state.Windows[one]).ShowHidden);

            await Run(app, "go.forward", two);
            await At(app, rome, two);
        }, home: home.Path, userData: userData.Path);
    }

    [Fact]
    public async Task ClosingTheOnlyWindowKeepsItsTabsAndAMaximisedWindowComesBackMaximised()
    {
        using var fixture = Folders();
        using var userData = Fixture.Make(prefix: "se-userdata");
        var photos = fixture.At("Photos");
        FrameState frame = null!;

        await SuperExplorerApp.WithAppAsync(photos, async app =>
        {
            await At(app, photos);
            await Place(app, 0, 80, 80, 860, 580);
            frame = (await app.WaitUntilStateAsync("placed", s => s.Window.Frame!.Width == 860)).Window.Frame!;
            await app.SendAsync("tabs.e2e-window", new Dictionary<string, object?> { ["maximized"] = true });
            await app.WaitUntilStateAsync("maximised", s => s.Window.IsMaximized);
            await Run(app, "tab.new");
            await app.WaitUntilStateAsync("two tabs", s => s.Window.Tabs.Count == 2);
            await Run(app, "window.close"); // the app ends with its last window
        }, userData: userData.Path);

        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            var state = await At(app, photos);
            Assert.Equal(2, state.Window.Tabs.Count);
            Assert.Equal(1, state.Window.ActiveTab);
            Assert.True(state.Window.IsMaximized);
            Assert.Equal(frame, state.Window.Frame); // where it goes when restored
        }, userData: userData.Path);
    }

    [Fact]
    public async Task AFolderThatIsGoneReopensAtItsParentAndALostWindowComesBackOnScreen()
    {
        using var fixture = Folders();
        using var userData = Fixture.Make(prefix: "se-userdata");
        var gone = fixture.At("Projects/Archive/2019/March");
        userData.Write("settings/session.json", JsonSerializer.Serialize(new
        {
            version = 1,
            windows = new[]
            {
                new
                {
                    frame = new { x = 30000, y = 30000, width = 900, height = 600 }, // a display that is not there
                    tabs = new[]
                    {
                        new { panes = new[] { new { path = gone, viewMode = "list" } } },
                        new { panes = new[] { new { path = fixture.At("Photos"), viewMode = "icon" } } },
                    },
                },
            },
        }));

        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            var state = await At(app, fixture.At("Projects/Archive"));
            // each tab has its own view, whether or not this build can draw it
            Assert.Equal(["list", "icon"], state.Window.Tabs.Select(tab => tab.Panes[0].ViewMode));
            var frame = state.Window.Frame!;
            Assert.Equal((900, 600), (frame.Width, frame.Height));
            // on the primary screen, wherever the taskbar is
            Assert.InRange(frame.X, 0, 4000);
            Assert.InRange(frame.Y, 0, 4000);
        }, userData: userData.Path);
    }

    [Fact]
    public async Task ADamagedSessionGivesANormalFirstWindow()
    {
        using var fixture = Folders();
        using var userData = Fixture.Make(prefix: "se-userdata");
        userData.Write("settings/session.json", "{\"version\":1,\"windows\":[{\"frame\":");

        await SuperExplorerApp.WithAppAsync(fixture.At("Photos"), async app =>
        {
            var state = await At(app, fixture.At("Photos"));
            Assert.Single(state.Windows);
            Assert.Single(state.Window.Tabs);
            await Run(app, "tab.new");
            await app.WaitUntilStateAsync("two tabs", s => s.Window.Tabs.Count == 2);
            await app.WaitForElementAsync("tab:1");
            app.Screenshot("w_07-tabs-dark");
        }, userData: userData.Path, appearance: "dark");

        // and it was replaced by a good one
        using var saved = JsonDocument.Parse(File.ReadAllText(userData.At("settings/session.json")));
        Assert.Equal(1, saved.RootElement.GetProperty("windows").GetArrayLength());
    }
}
