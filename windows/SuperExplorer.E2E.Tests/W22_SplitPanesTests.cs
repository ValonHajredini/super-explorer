using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_22 · Split the window into up to four panes. Layouts, activation and the chrome following the active pane are driven through
/// commands and UI Automation; the dividers and a click on a pane with the real mouse, the keys with real keys. A drop between panes
/// goes through the drop seam (a real drag session is modal). Fixtures only.
/// </summary>
public class W22_SplitPanesTests
{
    private static Fixture Folders() => Fixture.Make(new Dictionary<string, Fixture.Item>
    {
        ["Left/a.txt"] = "a", ["Left/b.txt"] = "b", ["Left/c.txt"] = "c",
        ["Right/one.txt"] = "1", ["Right/Sub/inner.txt"] = "i",
    });

    private static JsonElement Split(AppState state) => state.Feature("split");
    private static int Active(AppState state) => Split(state).GetProperty("active").GetInt32();
    private static int Count(AppState state) => Split(state).GetProperty("paneCount").GetInt32();
    private static string Layout(AppState state) => Split(state).GetProperty("layout").GetString()!;
    private static double Col(AppState state) => Split(state).GetProperty("sizes").GetProperty("col").GetDouble();

    private static JsonElement Pane(AppState state, int number) => Split(state).GetProperty("panes")[number - 1];
    private static double Width(AppState state, int number) => Pane(state, number).GetProperty("frame").GetProperty("width").GetDouble();

    private static async Task<AppState> LayoutAsync(SuperExplorerApp app, string command, string layout, int panes)
    {
        Assert.True(await app.CommandAsync(command));
        return await app.WaitUntilStateAsync(layout, s => Layout(s) == layout && Count(s) == panes);
    }

    [Fact]
    public async Task EveryLayoutShowsItsPanesAndTheHeadersComeAndGo()
    {
        using var fx = Folders();
        await SuperExplorerApp.WithAppAsync(fx.At("Left"), async app =>
        {
            var state = await app.StateAsync();
            Assert.Equal(1, Count(state));
            var elements = app.Elements();
            Assert.Null(elements.WithId("split.header:1")); // no header with one pane
            Assert.False(Split(state).GetProperty("dividers").GetProperty("column").GetBoolean());

            await LayoutAsync(app, "split.right", "right", 2);
            var shown = await app.WaitUntilAsync("both headers", e => e.WithId("split.header:1") != null && e.WithId("split.header:2") != null);
            Assert.Equal("Left", shown.Text("split.crumbs:1")![^4..]);
            Assert.Equal("3 items", shown.Text("split.count:1"));
            state = await app.StateAsync();
            // a new pane is a copy of the active one, side by side
            Assert.Equal(fx.At("Left"), Pane(state, 2).GetProperty("path").GetString());
            Assert.True(Split(state).GetProperty("dividers").GetProperty("column").GetBoolean());
            Assert.False(Split(state).GetProperty("dividers").GetProperty("row").GetBoolean());
            Assert.True(Width(state, 1) >= 240 && Width(state, 2) >= 240);
            Assert.True(Pane(state, 2).GetProperty("frame").GetProperty("x").GetDouble() > Pane(state, 1).GetProperty("frame").GetProperty("x").GetDouble());

            // the toolbar's switch
            await app.InvokeAsync("toolbar.split.menu");
            await app.InvokeAsync("toolbar.split.down");
            state = await app.WaitUntilStateAsync("down", s => Layout(s) == "down" && Pane(s, 2).GetProperty("frame").GetProperty("y").GetDouble() > Pane(s, 1).GetProperty("frame").GetProperty("y").GetDouble());
            Assert.True(Split(state).GetProperty("dividers").GetProperty("row").GetBoolean());

            // the menu: View > Split > Four panes
            Assert.True((await app.MenuAsync(["View", "Split", "Four panes"])).Performed);
            state = await app.WaitUntilStateAsync("four", s => Layout(s) == "quad" && Count(s) == 4);
            await app.WaitUntilAsync("four headers", e => e.WithId("split.header:4") != null);
            Assert.True(Width(state, 3) > 0 && Pane(state, 3).GetProperty("frame").GetProperty("x").GetDouble() == Pane(state, 1).GetProperty("frame").GetProperty("x").GetDouble());
            app.Screenshot("w_22-split-panes");

            // back to one pane keeps the active one; its header goes
            await LayoutAsync(app, "split.single", "single", 1);
            await app.WaitUntilAsync("no header", e => e.WithId("split.header:1") == null);
        });
    }

    [Fact]
    public async Task APaneIsActiveByAClickAndTheChromeFollowsIt()
    {
        using var fx = Folders();
        await SuperExplorerApp.WithAppAsync(fx.At("Left"), async app =>
        {
            await LayoutAsync(app, "split.right", "right", 2);
            var state = await app.StateAsync();
            Assert.Equal(1, Active(state));
            Assert.True(Pane(state, 1).GetProperty("marked").GetBoolean());
            Assert.False(Pane(state, 2).GetProperty("marked").GetBoolean());

            // pane 2 goes up to the folder that holds Left and Right; pane 1 stays in Left
            await app.ClickAsync("split.header:2");
            state = await app.WaitUntilStateAsync("pane 2 active", s => Active(s) == 2);
            Assert.True(Pane(state, 2).GetProperty("marked").GetBoolean());
            Assert.True(await app.CommandAsync("go.enclosing"));
            await app.WaitUntilStateAsync("pane 2 is up", s => Pane(s, 2).GetProperty("path").GetString() == fx.Path);
            // the address bar, the status bar and the sidebar are the active pane's: Left and Right here
            await app.WaitUntilAsync("pane 2's count", e => e.Text("status.item-count") == "2 items");
            Assert.NotNull(app.Element("crumb:" + fx.Path));

            // into Right through pane 2's own row
            await app.InvokeAsync("entry:" + fx.At("Right"));
            await app.WaitUntilStateAsync("pane 2 in Right", s => Pane(s, 2).GetProperty("path").GetString() == fx.At("Right"));
            await app.WaitUntilAsync("Right's count", e => e.Text("status.item-count") == "2 items" && e.WithId("entry:" + fx.At("Right/one.txt")) != null);
            state = await app.StateAsync();
            Assert.Equal(fx.At("Left"), Pane(state, 1).GetProperty("path").GetString());

            // a click in pane 1 makes it active again; the bar says 3 items
            await app.ClickAsync("entry:" + fx.At("Left/b.txt"));
            state = await app.WaitUntilStateAsync("pane 1 active", s => Active(s) == 1);
            await app.WaitUntilAsync("pane 1's bar", e => e.Text("status.item-count") == "3 items" && e.Text("status.crumbs.name") == "b.txt");
            Assert.Equal(fx.At("Right"), Pane(state, 2).GetProperty("path").GetString());

            // Back of one pane is its own: pane 2 goes back to the folder it came from, pane 1 does not move
            await app.ClickAsync("split.back:2");
            state = await app.WaitUntilStateAsync("pane 2 went back", s => Pane(s, 2).GetProperty("path").GetString() == fx.Path);
            Assert.Equal(fx.At("Left"), Pane(state, 1).GetProperty("path").GetString());
        });
    }

    [Fact]
    public async Task CopyInOnePanePastesInTheOtherAndADropBetweenPanesMoves()
    {
        using var fx = Folders();
        await SuperExplorerApp.WithAppAsync(fx.At("Left"), async app =>
        {
            await LayoutAsync(app, "split.right", "right", 2);
            Assert.True(await app.CommandAsync("split.go-2"));
            await app.WaitUntilStateAsync("pane 2", s => Active(s) == 2);
            Assert.True(await app.CommandAsync("go.enclosing"));
            await app.WaitUntilStateAsync("up", s => Pane(s, 2).GetProperty("path").GetString() == fx.Path);
            await app.InvokeAsync("entry:" + fx.At("Right"));
            await app.WaitUntilStateAsync("in Right", s => Pane(s, 2).GetProperty("path").GetString() == fx.At("Right"));

            // copy a.txt in pane 1, paste in pane 2
            Assert.True(await app.CommandAsync("split.go-1"));
            await app.WaitUntilStateAsync("pane 1", s => Active(s) == 1);
            await app.SelectAsync("entry:" + fx.At("Left/a.txt"));
            await app.WaitUntilStateAsync("selected", s => Pane(s, 1).GetProperty("path").GetString() == fx.At("Left") && s.Pane.SelectedNames.SequenceEqual(["a.txt"]));
            Assert.True(await app.CommandAsync("edit.copy"));
            Assert.True(await app.CommandAsync("split.go-2"));
            await app.WaitUntilStateAsync("pane 2", s => Active(s) == 2);
            Assert.True(await app.CommandAsync("edit.paste"));
            await app.WaitUntilAsync("a.txt in pane 2", e => e.WithId("entry:" + fx.At("Right/a.txt")) != null);
            Assert.True(File.Exists(fx.At("Left/a.txt")));

            // a drop on pane 2 (the seam says which pane) moves b.txt there
            var answer = await app.SendAsync("dragdrop.e2e-drop", new Dictionary<string, object?>
            {
                ["paths"] = new[] { fx.At("Left/b.txt") }, ["target"] = "background", ["pane"] = 2,
            });
            Assert.Equal("move", answer.GetProperty("decision").GetString());
            Assert.Equal(fx.At("Right"), answer.GetProperty("folder").GetString());
            await app.WaitUntilAsync("b.txt moved", e => e.WithId("entry:" + fx.At("Right/b.txt")) != null);
            Assert.False(File.Exists(fx.At("Left/b.txt")));
        });
    }

    [Fact]
    public async Task ADividerDragsKeepsItsMinimumAndResetsToHalfOnADoubleClick()
    {
        using var fx = Folders();
        await SuperExplorerApp.WithAppAsync(fx.At("Left"), async app =>
        {
            await LayoutAsync(app, "split.right", "right", 2);
            var state = await app.StateAsync();
            Assert.Equal(0.5, Col(state));
            var divider = await app.WaitForElementAsync("split.divider:column");
            var x = (divider.Bounds.Left + divider.Bounds.Right) / 2;
            var y = (divider.Bounds.Top + divider.Bounds.Bottom) / 2;

            await app.DragAsync(x, y, x + 120, y);
            state = await app.WaitUntilStateAsync("moved right", s => Col(s) > 0.5);
            Assert.True(Width(state, 1) > Width(state, 2));

            // far to the left stops at the minimum: the pane keeps 240
            divider = await app.WaitForElementAsync("split.divider:column");
            x = (divider.Bounds.Left + divider.Bounds.Right) / 2;
            var edge = (await app.WaitForElementAsync("split.header:1")).Bounds.Left + 20; // the left edge of pane 1, inside the window
            await app.DragAsync(x, y, edge, y);
            state = await app.WaitUntilStateAsync("at the minimum", s => Col(s) < 0.5 && Width(s, 1) <= 242);
            Assert.True(Width(state, 1) >= 238, $"{Width(state, 1)}");

            // double-click: half
            divider = await app.WaitForElementAsync("split.divider:column");
            x = (divider.Bounds.Left + divider.Bounds.Right) / 2;
            await app.DoubleClickAsync("split.divider:column");
            await app.WaitUntilStateAsync("half again", s => Col(s) == 0.5);
        });
    }

    [Fact]
    public async Task TheLayoutTheSizesAndTheActivePaneComeBackAfterARelaunchAndTheWindowGrowsWithThem()
    {
        using var fx = Folders();
        using var userData = Fixture.Make(prefix: "se-userdata");
        using var home = Fixture.MakeHome();
        await SuperExplorerApp.WithAppAsync(fx.At("Left"), async app =>
        {
            var one = await app.StateAsync();
            Assert.Equal(0, Split(one).GetProperty("windowMinimum").GetProperty("width").GetInt32());
            await LayoutAsync(app, "split.quad", "quad", 4);
            var state = await app.WaitUntilStateAsync("a minimum", s => Split(s).GetProperty("windowMinimum").GetProperty("width").GetInt32() > 0);
            var quad = Split(state).GetProperty("windowMinimum");
            await LayoutAsync(app, "split.right", "right", 2);
            state = await app.WaitUntilStateAsync("a smaller minimum", s => Split(s).GetProperty("windowMinimum").GetProperty("height").GetInt32() < quad.GetProperty("height").GetInt32());
            Assert.True(Split(state).GetProperty("windowMinimum").GetProperty("width").GetInt32() > 0);

            await LayoutAsync(app, "split.quad", "quad", 4);
            Assert.True(await app.CommandAsync("split.go-3"));
            await app.WaitUntilStateAsync("pane 3", s => Active(s) == 3);
            Assert.True(await app.CommandAsync("split.divider-right"));
            Assert.True(await app.CommandAsync("split.divider-right"));
            await app.WaitUntilStateAsync("moved by keys", s => Math.Abs(Col(s) - 0.54) < 0.001);
            Assert.True(await app.CommandAsync("split.close-pane"));
            await app.WaitUntilStateAsync("three panes", s => Count(s) == 3 && Layout(s) == "quad" && Active(s) == 2);
        }, home: home.Path, userData: userData.Path);

        Assert.Contains("\"splitCol\"", File.ReadAllText(userData.At("settings/session.json")));

        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            // the model has the panes before the window has laid them out: the frame is {} until then
            var state = await app.WaitUntilStateAsync("the panes are back and laid out", s => Count(s) == 3 && Layout(s) == "quad"
                && Pane(s, 1).GetProperty("frame").TryGetProperty("width", out var width) && width.GetDouble() > 0);
            Assert.Equal(2, Active(state));
            Assert.Equal(0.54, Col(state), 3);
            Assert.True(Pane(state, 1).GetProperty("frame").GetProperty("width").GetDouble() > 0);
        }, home: home.Path, userData: userData.Path);
    }

    [Fact]
    public async Task AnOlderSessionFileStillLoadsAsOnePane()
    {
        using var fx = Folders();
        using var userData = Fixture.Make(prefix: "se-userdata");
        userData.Write("settings/session.json", JsonSerializer.Serialize(new
        {
            version = 1,
            windows = new[]
            {
                new
                {
                    frame = new { x = 100, y = 100, width = 1000, height = 700 }, isMaximized = false, selectedTab = 0,
                    tabs = new[] { new { layout = "single", activePane = 0, panes = new[] { new { path = fx.At("Right") } } } },
                },
            },
        }));
        await SuperExplorerApp.WithAppAsync(fx.At("Left"), async app =>
        {
            var state = await app.WaitUntilStateAsync("restored", s => s.Pane.Path == fx.At("Right"));
            Assert.Equal(1, Count(state));
            Assert.Equal(0.5, Col(state));
        }, userData: userData.Path);
    }

    [Fact]
    public async Task TheKeysSplitMoveBetweenPanesAndTabDoesNotLeaveATextBox()
    {
        using var fx = Folders();
        await SuperExplorerApp.WithAppAsync(fx.At("Left"), async app =>
        {
            await app.KeyAsync("ctrl+alt+2");
            await app.WaitUntilStateAsync("split right by key", s => Layout(s) == "right");
            await app.KeyAsync("ctrl+alt+right");
            await app.WaitUntilStateAsync("pane 2 by key", s => Active(s) == 2);
            await app.KeyAsync("ctrl+alt+left");
            await app.WaitUntilStateAsync("pane 1 by key", s => Active(s) == 1);
            await app.ClickAsync("entry:" + fx.At("Left/a.txt"));
            // the keyboard is in a pane's files: Tab goes to the other pane and Shift+Tab back
            var now = Active(await app.StateAsync());
            await app.KeyAsync("tab");
            await app.WaitUntilStateAsync("Tab goes to the other pane", s => Active(s) != now);
            await app.KeyAsync("shift+tab");
            await app.WaitUntilStateAsync("Shift+Tab goes back", s => Active(s) == now);
            await app.KeyAsync("ctrl+alt+1");
            await app.WaitUntilStateAsync("single by key", s => Layout(s) == "single");
        });
    }
}
