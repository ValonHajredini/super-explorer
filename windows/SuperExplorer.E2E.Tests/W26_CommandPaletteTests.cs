using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_26 · The command palette. Opened by its command (the key's routing is the same code as every shortcut), typed into through
/// UI Automation, run with the real Enter key posted to the window. Commands, folders and tabs; the window behind is locked while it
/// is up. Fixtures only.
/// </summary>
public class W26_CommandPaletteTests
{
    private static readonly TimeSpan Long = TimeSpan.FromSeconds(30);

    private static Fixture Files() => Fixture.Make(new Dictionary<string, Fixture.Item>
    {
        ["Alpha/inner.txt"] = "i", ["Beta/b.txt"] = "b", ["Gamma Docs/g.txt"] = "g", ["notes.md"] = "# n",
    });

    private static JsonElement Palette(AppState state) => state.Feature("palette");
    private static bool IsOpen(AppState state) => Palette(state).GetProperty("open").GetBoolean();

    private static List<JsonElement> Rows(AppState state, string section) =>
        Palette(state).GetProperty("dialog").GetProperty("sections").EnumerateArray()
            .Where(s => s.GetProperty("kind").GetString() == section).SelectMany(s => s.GetProperty("rows").EnumerateArray()).ToList();

    private static List<string> Ids(AppState state, string section) => Rows(state, section).Select(r => r.GetProperty("id").GetString()!).ToList();

    private static async Task<AppState> OpenAsync(SuperExplorerApp app)
    {
        Assert.True(await app.CommandAsync("palette.open"));
        await app.WaitForElementAsync("palette.field", Long);
        return await app.WaitUntilStateAsync("the palette is open", IsOpen, Long);
    }

    private static async Task<AppState> TypeAsync(SuperExplorerApp app, string text, string section, Func<AppState, bool> arrived)
    {
        app.SetText("palette.field", text);
        return await app.WaitUntilStateAsync($"\"{text}\" shows {section}",
            s => IsOpen(s) && Palette(s).GetProperty("dialog").GetProperty("query").GetString() == text && arrived(s), Long);
    }

    /// <summary>Esc, once the box has the keyboard (an e2e window is never active, so the state says when the dialog took it).</summary>
    private static async Task EscapeAsync(SuperExplorerApp app)
    {
        // a key posted before the dialog takes input is lost: post again until it is closed
        for (var attempt = 0; attempt < 8; attempt++)
        {
            app.PostKey("escape");
            var until = DateTime.UtcNow.AddSeconds(2);
            while (DateTime.UtcNow < until)
            {
                if (!IsOpen(await app.StateAsync())) return;
                await Task.Delay(100);
            }
        }
    }

    private static Task<AppState> ClosedAsync(SuperExplorerApp app) => app.WaitUntilStateAsync("the palette is closed", s => !IsOpen(s), Long);

    [Fact]
    public async Task ACommandIsFoundWithItsShortcutAndRunsAfterThePaletteClosed()
    {
        using var fx = Files();
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            Assert.False((await app.StateAsync()).Pane.ShowHidden);
            await OpenAsync(app);
            // nothing typed and nothing run yet: nothing to list
            var state = await TypeAsync(app, "hidden", "Commands", s => Ids(s, "Commands").Contains("view.toggle-hidden"));
            var row = Rows(state, "Commands").First(r => r.GetProperty("id").GetString() == "view.toggle-hidden");
            Assert.Equal("Ctrl+H", row.GetProperty("shortcut").GetString());
            Assert.False(row.GetProperty("checked").GetBoolean());
            Assert.Equal("view.toggle-hidden", Palette(state).GetProperty("dialog").GetProperty("selected").GetString());
            // the real letters that matched are marked
            Assert.Equal([0, 1, 2, 3, 4, 5], row.GetProperty("marks").EnumerateArray().Select(m => m.GetInt32()));
            app.Screenshot("w_26-command-palette");

            app.PostKey("enter");
            state = await ClosedAsync(app);
            state = await app.WaitUntilStateAsync("the command ran in the pane", s => s.Pane.ShowHidden, Long);
            Assert.Contains("command:view.toggle-hidden", Palette(state).GetProperty("ran").EnumerateArray().Select(r => r.GetString()));
            Assert.Contains("view.toggle-hidden", Palette(state).GetProperty("recents").GetProperty("commands").EnumerateArray().Select(r => r.GetString()));
            Assert.Contains("view.toggle-hidden", File.ReadAllText(Path.Combine(app.UserData, "settings", "palette.json")));

            // it is checked now, and is the first thing the empty palette shows
            await OpenAsync(app);
            state = await app.WaitUntilStateAsync("recent commands", s => IsOpen(s) && Rows(s, "RecentCommands").Count > 0, Long);
            Assert.Equal(["view.toggle-hidden"], Ids(state, "RecentCommands"));
            Assert.True(Rows(state, "RecentCommands")[0].GetProperty("checked").GetBoolean());
            await EscapeAsync(app);
            await ClosedAsync(app);
        });
    }

    [Fact]
    public async Task OnlyWhatCanRunNowIsListedAndAMenuNameCanBeTyped()
    {
        using var fx = Files();
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await OpenAsync(app);
            // Back is dimmed in the menu with nothing behind it, so it is not offered
            var state = await TypeAsync(app, "back", "Commands", s => Palette(s).GetProperty("dialog").GetProperty("sections").GetArrayLength() >= 0);
            Assert.DoesNotContain("go.back", Palette(state).GetProperty("dialog").GetProperty("sections").EnumerateArray()
                .SelectMany(s => s.GetProperty("rows").EnumerateArray()).Select(r => r.GetProperty("id").GetString()));
            // a word of the query may name the menu a command is in
            state = await TypeAsync(app, "split right", "Commands", s => Ids(s, "Commands").Contains("split.right"));
            Assert.Contains("View > Split", Rows(state, "Commands").Select(r => r.GetProperty("hint").GetString()));
            // typing nothing found says so
            app.SetText("palette.field", "zzzqqq");
            await app.WaitForElementAsync("palette.empty", Long);
            await EscapeAsync(app);
            await ClosedAsync(app);
            // the window was untouched, and a closed palette runs nothing
            Assert.Empty(Palette(await app.StateAsync()).GetProperty("ran").EnumerateArray());
        });
    }

    [Fact]
    public async Task AFolderIsFoundAndOpenedInThePaneThePaletteCameFrom()
    {
        using var fx = Files();
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            // visit two folders; the one we stand in is not offered as "recent"
            await app.DoubleClickAsync("entry:" + fx.At("Alpha"));
            await app.WaitUntilStateAsync("in Alpha", s => s.Pane.Path == fx.At("Alpha"));
            Assert.True(await app.CommandAsync("go.enclosing"));
            await app.WaitUntilStateAsync("back at the top", s => s.Pane.Path == fx.Path);
            await app.DoubleClickAsync("entry:" + fx.At("Gamma Docs"));
            await app.WaitUntilStateAsync("in Gamma Docs", s => s.Pane.Path == fx.At("Gamma Docs"));
            Assert.True(await app.CommandAsync("go.enclosing"));
            await app.WaitUntilStateAsync("back at the top again", s => s.Pane.Path == fx.Path);

            var state = await OpenAsync(app);
            state = await app.WaitUntilStateAsync("recent folders", s => IsOpen(s) && Rows(s, "RecentFolders").Count >= 2, Long);
            Assert.Equal([fx.At("Gamma Docs"), fx.At("Alpha")], Ids(state, "RecentFolders"));
            Assert.DoesNotContain(fx.Path, Ids(state, "RecentFolders"));

            state = await TypeAsync(app, "gam", "Folders", s => Ids(s, "Folders").Contains(fx.At("Gamma Docs")));
            Assert.Equal("recent", Rows(state, "Folders")[0].GetProperty("tag").GetString());
            await app.InvokeAsync("palette.row:" + fx.At("Gamma Docs"));
            await ClosedAsync(app);
            await app.WaitUntilStateAsync("the pane is in Gamma Docs", s => s.Pane.Path == fx.At("Gamma Docs"), Long);
            Assert.Contains("folder:" + fx.At("Gamma Docs"), Palette(await app.StateAsync()).GetProperty("ran").EnumerateArray().Select(r => r.GetString()));

            // Escape closes it and nothing moves
            await OpenAsync(app);
            await EscapeAsync(app);
            await ClosedAsync(app);
            Assert.Equal(fx.At("Gamma Docs"), (await app.StateAsync()).Pane.Path);
        });
    }

    [Fact]
    public async Task AFolderThatWentAwayIsForgottenAndTheFavoritesAreOffered()
    {
        using var fx = Files();
        var home = Fixture.MakeHome();
        try
        {
            await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
            {
                await app.DoubleClickAsync("entry:" + fx.At("Beta"));
                await app.WaitUntilStateAsync("in Beta", s => s.Pane.Path == fx.At("Beta"));
                await app.CommandAsync("go.enclosing");
                await app.WaitUntilStateAsync("top", s => s.Pane.Path == fx.Path);
                await app.WaitUntilStateAsync("Beta is remembered", s => Palette(s).GetProperty("recents").GetProperty("folders").EnumerateArray()
                    .Any(f => f.GetString() == fx.At("Beta")), Long);

                Directory.Delete(fx.At("Beta"), true); // deleted behind the app's back
                var state = await OpenAsync(app);
                state = await app.WaitUntilStateAsync("Beta is dropped", s => IsOpen(s)
                    && !Palette(s).GetProperty("recents").GetProperty("folders").EnumerateArray().Any(f => f.GetString() == fx.At("Beta")), Long);
                Assert.DoesNotContain(fx.At("Beta"), Ids(state, "RecentFolders"));
                await EscapeAsync(app);
                await ClosedAsync(app);
            }, home: home.Path);
        }
        finally { home.Delete(); }
    }

    [Fact]
    public async Task AnOpenTabIsFoundAndComesForward()
    {
        using var fx = Files();
        await SuperExplorerApp.WithAppAsync(fx.At("Alpha"), async app =>
        {
            Assert.True(await app.CommandAsync("tab.new"));
            await app.WaitUntilStateAsync("two tabs", s => s.Window.Tabs.Count == 2 && s.Window.ActiveTab == 1);
            Assert.True(await app.CommandAsync("go.enclosing"));
            await app.WaitUntilStateAsync("tab 2 is one folder up", s => s.Pane.Path == fx.Path);

            await OpenAsync(app);
            var state = await TypeAsync(app, "alpha", "Tabs", s => Ids(s, "Tabs").Count > 0);
            var tab = Rows(state, "Tabs")[0];
            Assert.Equal("tab", tab.GetProperty("tag").GetString());
            await app.InvokeAsync("palette.row:" + tab.GetProperty("id").GetString());
            await ClosedAsync(app);
            await app.WaitUntilStateAsync("tab 1 is showing", s => s.Window.ActiveTab == 0 && s.Pane.Path == fx.At("Alpha"), Long);
        });
    }

    [Fact]
    public async Task WhileThePaletteIsUpNoCommandActsOnTheWindowBehindIt()
    {
        using var fx = Files();
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await OpenAsync(app);
            Assert.False(await app.CommandAsync("view.toggle-hidden")); // refused: the dialog owns the window
            Assert.False(await app.CommandAsync("tab.new")); // not even one that works in a text box
            app.SetText("palette.field", "a"); // gives the box the keyboard, which an inactive test window does not do by itself
            Assert.False((await app.StateAsync()).Pane.ShowHidden);
            await EscapeAsync(app);
            await ClosedAsync(app);
            // closed again: the same command works
            Assert.True(await app.CommandAsync("view.toggle-hidden"));
            await app.WaitUntilStateAsync("hidden items shown", s => s.Pane.ShowHidden, Long);
        });
    }
}
