using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_07 · What only a real keyboard and mouse can prove: the tab shortcuts, a middle-click, Ctrl+double-click, dragging tabs.
/// Each block holds the machine's input for a moment.
/// </summary>
public class W07_RealInputTests
{
    private static Fixture Folders() => Fixture.Make(new Dictionary<string, Fixture.Item>
    {
        ["Photos/beach.txt"] = "sand",
        ["Projects/Archive/old.txt"] = "x",
        ["Projects/plan.md"] = "# plan",
        ["Music/song.txt"] = "la",
    });

    private static Task<AppState> Tabs(SuperExplorerApp app, int active, params string[] folders) => app.WaitUntilStateAsync(
        $"tabs [{string.Join(", ", folders.Select(Path.GetFileName))}] with {active} shown",
        s => s.Window.ActiveTab == active
             && s.Window.Tabs.Select(t => t.Panes[0].Path).SequenceEqual(folders)
             && s.Window.Tabs.All(t => t.Panes[0].LoadState == "loaded"));

    [Fact]
    public async Task TheKeysTheMiddleButtonAndCtrlDoubleClick()
    {
        using var fixture = Folders();
        var root = fixture.Path;
        var photos = fixture.At("Photos");
        var projects = fixture.At("Projects");

        await SuperExplorerApp.WithAppAsync(root, async app =>
        {
            await app.WaitForElementAsync("entry:" + photos);

            // Ctrl+double-click opens a folder in a tab of its own
            await app.ClickAsync("entry:" + photos, count: 2, modifiers: "ctrl");
            await Tabs(app, 1, root, photos);

            // the row beside the tabs is the title bar: it moves the window
            var before = (await app.StateAsync()).Window.Frame!;
            var bar = app.Element("tab:0")!.Bounds;
            var beside = before.Width - 250;
            await app.DragAsync(beside, bar.Y + bar.Height / 2, beside + 60, bar.Y + bar.Height / 2 + 40);
            await app.WaitUntilStateAsync("the window moved",
                s => s.Window.Frame!.X > before.X + 30 && s.Window.Frame.Y > before.Y + 20);

            await app.WithInputAsync(async () =>
            {
                await app.KeyAsync("ctrl+shift+tab");
                await Tabs(app, 0, root, photos);
                await app.DoubleClickAsync("entry:" + projects);
                await Tabs(app, 0, projects, photos);
                await app.KeyAsync("ctrl+t");
                await Tabs(app, 1, projects, projects, photos);
                await app.KeyAsync("ctrl+tab");
                await Tabs(app, 2, projects, projects, photos);
                await app.KeyAsync("ctrl+tab");
                await Tabs(app, 0, projects, projects, photos);
                await app.KeyAsync("ctrl+w");
                await Tabs(app, 0, projects, photos);
                // also while the address field is being typed in
                await app.KeyAsync("ctrl+l");
                await app.WaitUntilStateAsync("the field has the keyboard", s => s.Window.Focused == "pathbar.field");
                await app.KeyAsync("ctrl+t");
                await Tabs(app, 1, projects, projects, photos);
            });

            app.Screenshot("w_07-tabs");

            await app.ClickAsync("tab:2", button: MouseButton.Middle);
            await Tabs(app, 1, projects, projects);

            await app.WithInputAsync(async () =>
            {
                await app.KeyAsync("ctrl+n");
                var state = await app.WaitUntilStateAsync("a second window",
                    s => s.Windows.Count == 2 && s.Windows[1].Tabs[0].Panes[0].Path == projects);
                Assert.Single(state.Windows[1].Tabs);
                Assert.NotEqual(state.Windows[0].Frame, state.Windows[1].Frame);
            });
        });
    }

    /// <summary>Waits until the tabs are drawn in this order: they slide into their new places after the order has changed.</summary>
    private static async Task<IReadOnlyList<UIElement>> Drawn(SuperExplorerApp app, params string[] names) => await app.WaitUntilAsync(
        "the tabs drawn as " + string.Join(", ", names),
        e => e.Where(x => x.Id.StartsWith("tab:") && !x.Bounds.IsEmpty).OrderBy(x => x.Bounds.X).Select(x => x.Name).SequenceEqual(names));

    [Fact]
    public async Task TabsAreDraggedIntoAnotherOrderAndOutIntoAWindow()
    {
        using var fixture = Folders();
        var music = fixture.At("Music");
        var photos = fixture.At("Photos");
        var projects = fixture.At("Projects");

        await SuperExplorerApp.WithAppAsync(music, async app =>
        {
            await app.WaitForElementAsync("entry:" + fixture.At("Music/song.txt"));
            foreach (var (tabs, folder) in new[] { (2, "Photos"), (3, "Projects") })
            {
                await app.CommandAsync("tab.new");
                await app.WaitUntilStateAsync("a new tab", s => s.Window.Tabs.Count == tabs);
                await app.InvokeAsync("crumb:" + fixture.Path);
                await app.InvokeAsync("entry:" + fixture.At(folder));
                await app.WaitUntilStateAsync(folder, s => s.Pane.Path == fixture.At(folder) && s.Pane.LoadState == "loaded");
            }
            await Tabs(app, 2, music, photos, projects);

            // the last tab, dropped on the left of the first
            var elements = await app.WaitUntilAsync("three tabs", e => e.WithId("tab:2") is { Bounds.IsEmpty: false });
            var from = elements.WithId("tab:2")!.Bounds;
            var to = elements.WithId("tab:0")!.Bounds;
            await app.DragAsync(from.X + from.Width / 2, from.Y + from.Height / 2, to.X + 20, to.Y + to.Height / 2, steps: 20);
            await app.WaitUntilStateAsync("moved to the front",
                s => s.Window.Tabs.Select(t => t.Panes[0].Path).SequenceEqual([projects, music, photos]));
            await app.WaitUntilAsync("numbered in the new order", e => e.WithId("tab:0")?.Name == "Projects");

            // and one pulled down into the files: a window of its own (once the tabs have slid into place)
            elements = await Drawn(app, "Projects", "Music", "Photos");
            var music1 = elements.WithId("tab:1")!.Bounds;
            var list = elements.WithId("list")!.Bounds;
            await app.DragAsync(music1.X + music1.Width / 2, music1.Y + music1.Height / 2,
                list.X + list.Width / 2, list.Y + list.Height / 2, steps: 20);
            var state = await app.WaitUntilStateAsync("two windows", s => s.Windows.Count == 2
                && s.Windows[0].Tabs.Select(t => t.Panes[0].Path).SequenceEqual([projects, photos]));
            var torn = Assert.Single(state.Windows[1].Tabs);
            Assert.Equal(music, torn.Panes[0].Path);
        });
    }
}
