using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_19 · Settings. Every test uses fixture folders and the stand-in for the "Run" key (<c>&lt;user data&gt;\e2e-startup.json</c>): nothing
/// here reads or writes the real registry.
/// </summary>
public class W19_SettingsTests
{
    private static Fixture Folders() => Fixture.Make(new Dictionary<string, Fixture.Item>
    {
        ["Work/plan.md"] = "# plan",
        ["Work/report.pdf"] = "x",
        ["Work/.secret"] = "s",
        ["Other/a.txt"] = "a",
        ["Chosen/c.txt"] = "c",
    });

    private static async Task<JsonElement> Prefs(SuperExplorerApp app) => (await app.StateAsync()).Feature("preferences");

    private static string PrefsFile(SuperExplorerApp app) => Path.Combine(app.UserData, "settings", "preferences.json");

    private static async Task OpenSettings(SuperExplorerApp app, string page = "general")
    {
        if (!(await app.StateAsync()).Feature("settings").GetProperty("open").GetBoolean())
            Assert.True((await app.MenuAsync(["File", "Settings…"])).Performed);
        var state = await app.WaitUntilStateAsync("Settings is open", s => s.Feature("settings").GetProperty("windowHandle").GetInt64() != 0);
        app.UseWindowHandle(state.Feature("settings").GetProperty("windowHandle").GetInt64());
        if (page != "general") await app.SelectAsync("settings.page:" + page);
        await app.WaitForElementAsync(page == "general" ? "settings.start-at-sign-in" : "settings.sidebar:sidebar.network");
    }

    private static async Task Choose(SuperExplorerApp app, string radio, Func<JsonElement, bool> saved)
    {
        await app.SelectAsync(radio);
        await app.WaitUntilStateAsync(radio + " saved", s => saved(s.Feature("preferences")));
    }

    private static string Text(JsonElement e, string name) => e.GetProperty(name).GetString() ?? "";

    [Fact]
    public async Task DefaultsAreWhatTheAppDidBeforeTheSettingsExisted()
    {
        using var fixture = Folders();
        await SuperExplorerApp.WithAppAsync(fixture.At("Work"), async app =>
        {
            await OpenSettings(app);
            var elements = await app.WaitUntilAsync("General page", els => els.WithId("settings.show-hidden") != null);
            Assert.True(elements.WithId("settings.new-windows:current")!.IsSelected);
            Assert.True(elements.WithId("settings.default-view:same")!.IsSelected);
            Assert.False(elements.WithId("settings.show-hidden")!.IsToggledOn);
            Assert.True(elements.WithId("settings.show-extensions")!.IsToggledOn);
            Assert.False(elements.WithId("settings.start-at-sign-in")!.IsToggledOn);
            var p = await Prefs(app);
            Assert.Equal("current", Text(p, "newWindows"));
            Assert.Equal(0, p.GetProperty("writes").GetInt32());
            Assert.False(File.Exists(PrefsFile(app))); // reading writes nothing
            Assert.True(p.GetProperty("startup").GetProperty("standIn").GetBoolean());
            Assert.False(p.GetProperty("startup").GetProperty("enabled").GetBoolean());
            app.Screenshot("w_19-settings");
            await app.SelectAsync("settings.page:sidebar");
            await app.WaitForElementAsync("settings.sidebar:sidebar.network");
            foreach (var id in new[] { "sidebar.cloud", "sidebar.cloud", "sidebar.network" })
                Assert.True((await app.WaitUntilAsync("sidebar page", e => e.WithId("settings.sidebar:" + id) != null)).WithId("settings.sidebar:" + id)!.IsToggledOn);
        });
    }

    [Fact]
    public async Task NewTabsAndWindowsOpenWhereTheSettingSays()
    {
        using var fixture = Folders();
        using var home = Fixture.MakeHome();
        await SuperExplorerApp.WithAppAsync(fixture.At("Work"), async app =>
        {
            await OpenSettings(app);
            await Choose(app, "settings.new-windows:home", p => Text(p, "newWindows") == "home");
            var back = (await app.StateAsync()).Windows.Count;
            await app.CommandAsync("tab.new");
            var state = await app.WaitUntilStateAsync("a new tab on home", s => s.Windows[0].Tabs.Count == 2);
            Assert.Equal(app.Home, state.Windows[0].Tabs[state.Windows[0].ActiveTab].Panes[0].Path, ignoreCase: true);

            // a folder I choose: the picker is a file under test
            File.WriteAllText(Path.Combine(app.UserData, "e2e-settings-pick.json"), JsonSerializer.Serialize(new { path = fixture.At("Chosen") }));
            await app.InvokeAsync("settings.new-windows.choose");
            await app.WaitUntilStateAsync("folder chosen", s => Text(s.Feature("preferences"), "newWindows") == "folder");
            Assert.Equal(fixture.At("Chosen"), Text(await Prefs(app), "folder"), ignoreCase: true);
            await app.CommandAsync("tab.new");
            state = await app.WaitUntilStateAsync("a new tab on the chosen folder", s => s.Windows[0].Tabs.Count == 3);
            Assert.Equal(fixture.At("Chosen"), state.Windows[0].Tabs[state.Windows[0].ActiveTab].Panes[0].Path, ignoreCase: true);
            await app.CommandAsync("window.new");
            await app.WaitUntilStateAsync("a new window on the chosen folder", s => s.Windows.Count == back + 1);

            // the chosen folder is gone: the current folder, and a sentence
            Directory.Delete(fixture.At("Chosen"), true);
            var tabs = (await app.StateAsync()).Windows[0].Tabs.Count;
            await app.CommandAsync("tab.new");
            state = await app.WaitUntilStateAsync("a new tab on the current folder", s => s.Windows[0].Tabs.Count == tabs + 1);
            Assert.NotEmpty(Text(await Prefs(app), "lastNotice"));
            await app.PressInDialogAsync("OK");
        });
    }

    [Fact]
    public async Task ACancelledPickLeavesTheChoiceAlone()
    {
        using var fixture = Folders();
        await SuperExplorerApp.WithAppAsync(fixture.At("Work"), async app =>
        {
            await OpenSettings(app);
            await app.SelectAsync("settings.new-windows:folder"); // nothing chosen yet, no pick file: cancelled
            await app.WaitUntilAsync("back on current", els => els.WithId("settings.new-windows:current")?.IsSelected == true);
            Assert.Equal("current", Text(await Prefs(app), "newWindows"));
        });
    }

    [Fact]
    public async Task TheDefaultViewIsTheOneNewTabsStartIn()
    {
        using var fixture = Folders();
        await SuperExplorerApp.WithAppAsync(fixture.At("Work"), async app =>
        {
            await OpenSettings(app);
            await Choose(app, "settings.default-view:icon", p => p.GetProperty("defaultView").GetString() == "icon");
            await app.CommandAsync("tab.new");
            var state = await app.WaitUntilStateAsync("a new tab in icons", s => s.Windows[0].Tabs.Count == 2);
            Assert.Equal("icon", state.Windows[0].Tabs[state.Windows[0].ActiveTab].Panes[0].ViewMode);
            Assert.Equal("list", state.Windows[0].Tabs[0].Panes[0].ViewMode); // open tabs keep theirs
            await Choose(app, "settings.default-view:same", p => p.GetProperty("defaultView").ValueKind == JsonValueKind.Null);
        });
    }

    [Fact]
    public async Task HiddenFilesAreShownInEveryOpenTab()
    {
        using var fixture = Folders();
        await SuperExplorerApp.WithAppAsync(fixture.At("Work"), async app =>
        {
            await app.CommandAsync("tab.new");
            await app.WaitUntilStateAsync("two tabs", s => s.Windows[0].Tabs.Count == 2);
            await OpenSettings(app);
            await app.InvokeAsync("settings.show-hidden");
            await app.WaitUntilStateAsync("every tab shows hidden files", s => s.Windows[0].Tabs.All(t => t.Panes.All(p => p.ShowHidden)));
            await app.InvokeAsync("settings.show-hidden");
            await app.WaitUntilStateAsync("no tab does", s => s.Windows[0].Tabs.All(t => t.Panes.All(p => !p.ShowHidden)));
        });
    }

    [Fact]
    public async Task ExtensionsComeAndGoInTheListAndTheIcons()
    {
        using var fixture = Folders();
        await SuperExplorerApp.WithAppAsync(fixture.At("Work"), async app =>
        {
            async Task<string[]> ListTexts() =>
                (await app.StateAsync()).Feature("search").GetProperty("list") is { ValueKind: JsonValueKind.Object } list
                    ? list.GetProperty("rows").EnumerateArray().Select(r => r.GetProperty("text").GetString()!).ToArray() : [];
            await WaitFor(async () => (await ListTexts()).Contains("report.pdf"));
            await OpenSettings(app);
            await app.InvokeAsync("settings.show-extensions");
            await app.WaitUntilStateAsync("saved", s => !s.Feature("preferences").GetProperty("showExtensions").GetBoolean());
            await WaitFor(async () => (await ListTexts()).Contains("report") && (await ListTexts()).Contains("plan"));
            Assert.DoesNotContain("report.pdf", await ListTexts());

            // the rows, selection and renaming still know the whole name
            Assert.True(File.Exists(fixture.At("Work/report.pdf")));
            var window = (await app.StateAsync()).Window;
            app.UseWindow(window);
            await app.InvokeAsync("toolbar.view.menu");
            await app.InvokeAsync("toolbar.view.as-icons");
            await app.WaitUntilStateAsync("icons", s => s.Pane.ViewMode == "icon");
            await WaitFor(async () => (await app.StateAsync()).Feature("icon-view").GetProperty("tiles").EnumerateArray()
                .Any(t => t.GetProperty("label").GetString() == "report"));
            Assert.Contains((await app.StateAsync()).Feature("icon-view").GetProperty("tiles").EnumerateArray(),
                t => t.GetProperty("name").GetString() == "report.pdf");

            // and they come back
            await OpenSettings(app);
            await app.InvokeAsync("settings.show-extensions");
            await WaitFor(async () => (await app.StateAsync()).Feature("icon-view").GetProperty("tiles").EnumerateArray()
                .Any(t => t.GetProperty("label").GetString() == "report.pdf"));
        });
    }

    private static async Task WaitFor(Func<Task<bool>> condition)
    {
        var until = DateTime.UtcNow + TimeSpan.FromSeconds(15);
        while (!await condition())
        {
            if (DateTime.UtcNow > until) throw new E2EException("Timed out waiting for the names to change.");
            await Task.Delay(100);
        }
    }

    [Fact]
    public async Task SidebarSectionsGoAndComeBackAndAreRemembered()
    {
        using var fixture = Folders();
        using var userData = Fixture.Make(prefix: "se-userdata");
        // a section with nothing in it is not drawn, so Cloud gets a folder
        var env = new Dictionary<string, string> { ["SE_CLOUD_DIRS"] = fixture.At("Chosen") };
        static string[] Sections(AppState s) => s.Feature("sidebar").GetProperty("sections").EnumerateArray().Select(x => x.GetProperty("id").GetString()!).ToArray();
        await SuperExplorerApp.WithAppAsync(fixture.At("Work"), async app =>
        {
            Assert.Contains("sidebar.cloud", Sections(await app.WaitUntilStateAsync("sidebar", s => Sections(s).Contains("favorites"))));
            await OpenSettings(app, "sidebar");
            await app.InvokeAsync("settings.sidebar:sidebar.cloud");
            await app.WaitUntilStateAsync("Cloud is gone", s => !Sections(s).Contains("sidebar.cloud"));
            Assert.Contains("favorites", Sections(await app.StateAsync())); // favorites cannot be switched off
            Assert.Contains("sidebar.cloud", (await Prefs(app)).GetProperty("hiddenSections").EnumerateArray().Select(e => e.GetString()));
        }, userData: userData.Path, env: env);
        await SuperExplorerApp.WithAppAsync(fixture.At("Work"), async app =>
        {
            var state = await app.WaitUntilStateAsync("sidebar again", s => Sections(s).Contains("favorites"));
            Assert.DoesNotContain("sidebar.cloud", Sections(state)); // after a relaunch
            await OpenSettings(app, "sidebar");
            await app.InvokeAsync("settings.sidebar:sidebar.cloud");
            await app.WaitUntilStateAsync("Cloud is back", s => Sections(s).Contains("sidebar.cloud"));
        }, userData: userData.Path, env: env);
    }

    [Fact]
    public async Task StartAtSignInWritesTheStandInNeverTheRealKey()
    {
        using var fixture = Folders();
        await SuperExplorerApp.WithAppAsync(fixture.At("Work"), async app =>
        {
            var file = Path.Combine(app.UserData, "e2e-startup.json");
            await OpenSettings(app);
            await app.InvokeAsync("settings.start-at-sign-in");
            await app.WaitUntilStateAsync("on", s => s.Feature("preferences").GetProperty("startup").GetProperty("enabled").GetBoolean());
            Assert.Contains("SuperExplorer", File.ReadAllText(file));
            await app.WaitUntilAsync("box on", els => els.WithId("settings.start-at-sign-in")?.IsToggledOn == true);
            await app.InvokeAsync("settings.start-at-sign-in");
            await app.WaitUntilStateAsync("off", s => !s.Feature("preferences").GetProperty("startup").GetProperty("enabled").GetBoolean());
            Assert.False(File.Exists(file));
        });
    }

    [Fact]
    public async Task AFileThatCannotBeReadIsTheDefaultsAndChoicesSurviveARelaunch()
    {
        using var fixture = Folders();
        using var userData = Fixture.Make(prefix: "se-userdata");
        Directory.CreateDirectory(Path.Combine(userData.Path, "settings"));
        File.WriteAllText(Path.Combine(userData.Path, "settings", "preferences.json"), "{ this is not json");
        await SuperExplorerApp.WithAppAsync(fixture.At("Work"), async app =>
        {
            var p = await Prefs(app);
            Assert.Equal("current", Text(p, "newWindows"));
            Assert.True(p.GetProperty("showExtensions").GetBoolean());
            await OpenSettings(app);
            await app.InvokeAsync("settings.show-extensions");
            await app.WaitUntilStateAsync("saved", s => !s.Feature("preferences").GetProperty("showExtensions").GetBoolean());
        }, userData: userData.Path);
        await SuperExplorerApp.WithAppAsync(fixture.At("Work"), async app =>
        {
            Assert.False((await Prefs(app)).GetProperty("showExtensions").GetBoolean());
            Assert.Contains("showExtensions", File.ReadAllText(PrefsFile(app)));
        }, userData: userData.Path);
    }
}
