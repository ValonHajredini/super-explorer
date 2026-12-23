using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_16 · Make Super Explorer the default file manager. EVERY test runs on the file that stands in for the registry
/// (<c>&lt;user data&gt;\e2e-registry.json</c>): nothing here reads or writes the real registry, and nothing starts Explorer. That the real
/// Windows then sends folders and Win+E here is a hand check (windows_tasks/w_16_default-file-manager.md).
/// </summary>
public class W16_DefaultFileManagerTests
{
    private const string Dir = @"Software\Classes\Directory";
    private const string Drv = @"Software\Classes\Drive";
    private const string WinE = @"Software\Classes\CLSID\{52205fd8-5dfb-447d-801a-d0b52f2e83e1}";

    private static Fixture Folders() => Fixture.Make(new Dictionary<string, Fixture.Item>
    {
        ["Photos/beach.txt"] = "sand",
        ["Projects/plan.md"] = "# plan",
        ["Music"] = Fixture.Dir,
    });

    private static string RegistryFile(SuperExplorerApp app) => Path.Combine(app.UserData, "e2e-registry.json");

    private static Dictionary<string, Dictionary<string, string>> Registry(SuperExplorerApp app) =>
        File.Exists(RegistryFile(app))
            ? JsonSerializer.Deserialize<Dictionary<string, Dictionary<string, string>>>(File.ReadAllText(RegistryFile(app)))!
            : [];

    private static void Seed(SuperExplorerApp app, Dictionary<string, Dictionary<string, string>> keys) =>
        File.WriteAllText(RegistryFile(app), JsonSerializer.Serialize(keys));

    private static async Task<JsonElement> Handler(SuperExplorerApp app) => (await app.StateAsync()).Feature("default-file-manager");

    private static PaneSnapshot Active(WindowState window) => window.Tabs[window.ActiveTab].Panes[window.Tabs[window.ActiveTab].ActivePane];

    /// <summary>Opens Settings through the menu and aims the driver's elements at its window.</summary>
    private static async Task<WindowState> OpenSettings(SuperExplorerApp app)
    {
        var browser = (await app.StateAsync()).Window;
        Assert.True((await app.MenuAsync(["File", "Settings…"])).Performed);
        var state = await app.WaitUntilStateAsync("Settings is open", s => s.Feature("settings").GetProperty("windowHandle").GetInt64() != 0);
        app.UseWindowHandle(state.Feature("settings").GetProperty("windowHandle").GetInt64());
        await app.WaitForElementAsync("settings.open-folders-here");
        return browser;
    }

    /// <summary>The box is in the wanted state AND the registry holds it: the box flips the moment it is clicked, the write follows.</summary>
    private static async Task WaitChecked(SuperExplorerApp app, bool on)
    {
        await app.WaitUntilAsync($"the box is {(on ? "on" : "off")}", els => els.WithId("settings.open-folders-here")?.IsToggledOn == on);
        await app.WaitUntilStateAsync($"the registry says {(on ? "on" : "off")}",
            s => s.Feature("default-file-manager").GetProperty("isOn").GetBoolean() == on
                 && s.Feature("default-file-manager").GetProperty("checkbox").GetBoolean() == on);
    }

    [Fact]
    public async Task SettingsHoldsTheSwitchOffByDefaultWithTheFootnote()
    {
        using var fixture = Folders();
        await SuperExplorerApp.WithAppAsync(fixture.At("Photos"), async app =>
        {
            await OpenSettings(app);
            var elements = await app.WaitUntilAsync("General page", els => els.WithId("settings.title") != null);
            Assert.Equal("General", elements.Text("settings.title"));
            Assert.False(elements.WithId("settings.open-folders-here")!.IsToggledOn);
            var footnote = elements.Text("settings.open-folders-here.footnote")!;
            Assert.Contains("Alt", footnote);
            Assert.Contains("Control Panel", footnote);
            foreach (var staysExplorers in new[] { "desktop", "taskbar", "Open and Save windows", "Show in folder" })
                Assert.Contains(staysExplorers, footnote);
            Assert.Equal(["general", "sidebar", "superdrop"], (await app.StateAsync()).Feature("settings").GetProperty("pages").EnumerateArray().Select(p => p.GetString()!).ToArray());
            Assert.False((await Handler(app)).GetProperty("isOn").GetBoolean());
            Assert.True((await Handler(app)).GetProperty("standIn").GetBoolean());
            Assert.False(File.Exists(RegistryFile(app))); // reading writes nothing
            app.Screenshot("w_16-default-file-manager");
        });
    }

    [Fact]
    public async Task SwitchingOnWritesTheEntriesAndSwitchingOffRemovesOnlyOurs()
    {
        using var fixture = Folders();
        await SuperExplorerApp.WithAppAsync(fixture.At("Photos"), async app =>
        {
            // another program's verb already lives under Directory\shell
            Seed(app, new()
            {
                [Dir + @"\shell\Terminal\command"] = new() { [""] = "wt.exe -d \"%1\"" },
                [Dir + @"\shell\Terminal"] = new() { [""] = "Open in Terminal" },
            });
            await OpenSettings(app);
            await app.InvokeAsync("settings.open-folders-here");
            await WaitChecked(app, true);
            var written = Registry(app);
            Assert.Equal("SuperExplorer", written[Dir + @"\shell"][""]);
            Assert.Equal("SuperExplorer", written[Drv + @"\shell"][""]);
            Assert.Contains("--folder-handler", written[Dir + @"\shell\SuperExplorer\command"][""]);
            Assert.Contains("--folder-handler", written[WinE + @"\shell\opennewwindow\command"][""]);
            Assert.Equal("", written[WinE + @"\shell\opennewwindow\command"]["DelegateExecute"]);
            Assert.True((await Handler(app)).GetProperty("isOn").GetBoolean());

            await app.InvokeAsync("settings.open-folders-here");
            await WaitChecked(app, false);
            var left = Registry(app);
            Assert.Equal("wt.exe -d \"%1\"", left[Dir + @"\shell\Terminal\command"][""]); // theirs is untouched
            Assert.DoesNotContain(left.Keys, k => k.Contains("SuperExplorer") || k.Contains("opennewwindow") || k.StartsWith(Drv));
            Assert.False(left.TryGetValue(Dir + @"\shell", out var shell) && shell.ContainsKey(""));
        });
    }

    [Fact]
    public async Task TheBoxShowsWhatTheRegistryHoldsWhenSettingsOpensAndWhenTheAppComesForward()
    {
        using var fixture = Folders();
        await SuperExplorerApp.WithAppAsync(fixture.At("Photos"), async app =>
        {
            // it was switched on earlier (by the last run of the app): Settings opens with the box on
            Seed(app, new()
            {
                [Dir + @"\shell"] = new() { [""] = "SuperExplorer" },
                [Dir + @"\shell\SuperExplorer\command"] = new() { [""] = "\"C:\\x\\SuperExplorer.exe\" --folder-handler \"%1\"" },
            });
            await OpenSettings(app);
            await WaitChecked(app, true);

            // something else removes it; the app comes forward: the box follows, nothing is written
            var writes = (await Handler(app)).GetProperty("writes").GetInt32();
            Seed(app, []);
            await app.SendAsync("settings.e2e-came-forward");
            await WaitChecked(app, false);
            Assert.Equal(writes, (await Handler(app)).GetProperty("writes").GetInt32());
            Assert.True((await Handler(app)).GetProperty("reads").GetInt32() >= 3);
        });
    }

    [Fact]
    public async Task AnotherProgramsDefaultIsNeverOverwritten()
    {
        using var fixture = Folders();
        await SuperExplorerApp.WithAppAsync(fixture.At("Photos"), async app =>
        {
            Seed(app, new()
            {
                [Dir + @"\shell"] = new() { [""] = "OpenInFiles" },
                [Dir + @"\shell\OpenInFiles\command"] = new() { [""] = "\"C:\\Tools\\Files.exe\" \"%1\"" },
            });
            await OpenSettings(app);
            await app.InvokeAsync("settings.open-folders-here");
            var els = await app.WaitUntilAsync("the note names the other program",
                e => e.Text("settings.open-folders-here.note")?.Contains("Files") == true);
            var written = Registry(app);
            Assert.Equal("OpenInFiles", written[Dir + @"\shell"][""]); // theirs
            Assert.DoesNotContain(Dir + @"\shell\SuperExplorer\command", written.Keys);
            Assert.Equal("SuperExplorer", written[Drv + @"\shell"][""]); // drives were free
            Assert.Equal("Files", (await Handler(app)).GetProperty("folders").GetProperty("other").GetString());

            await app.InvokeAsync("settings.open-folders-here"); // off again
            await WaitChecked(app, false);
            Assert.Equal("OpenInFiles", Registry(app)[Dir + @"\shell"][""]);
        });
    }

    [Fact]
    public async Task CtrlCommaOpensSettingsWithTheRealKeyboard()
    {
        using var fixture = Folders();
        await SuperExplorerApp.WithAppAsync(fixture.At("Photos"), async app =>
        {
            await app.WithInputAsync(async () => await app.KeyAsync("ctrl+,"));
            await app.WaitUntilStateAsync("Settings is open", s => s.Feature("settings").GetProperty("open").GetBoolean());
        });
    }

    // MARK: launches through the entries

    private static readonly string[] Marker = ["--folder-handler"];

    [Fact]
    public async Task AFolderFromOurVerbOpensAsATabAndNoFolderOpensHome()
    {
        using var fixture = Folders();
        using var home = Fixture.Make(new Dictionary<string, Fixture.Item> { ["h.txt"] = "x" });
        await SuperExplorerApp.WithAppAsync(fixture.At("Photos"), async app =>
        {
            var (code, _) = await app.SecondLaunchAsync([.. Marker, fixture.At("Projects")]);
            Assert.Equal(0, code);
            await app.WaitUntilStateAsync("Projects is a tab", s => s.Window.Tabs.Count == 2 && Active(s.Window).Path == fixture.At("Projects"));

            // Win+E passes no folder
            var (code2, _) = await app.SecondLaunchAsync(Marker);
            Assert.Equal(0, code2);
            await app.WaitUntilStateAsync("a home tab", s => s.Window.Tabs.Count == 3 && Active(s.Window).Path == app.Home);
            Assert.False(File.Exists(Path.Combine(app.UserData, "e2e-explorer.log")));
        }, home: home.Path);
    }

    [Fact]
    public async Task AltAndPlacesWithoutAPathGoBackToExplorer()
    {
        using var fixture = Folders();
        await SuperExplorerApp.WithAppAsync(fixture.At("Photos"), async app =>
        {
            var log = Path.Combine(app.UserData, "e2e-explorer.log");
            var (code, _) = await app.SecondLaunchAsync([.. Marker, fixture.At("Projects")],
                env: new Dictionary<string, string> { ["SE_ALT_DOWN"] = "1" });
            Assert.Equal(0, code);
            foreach (var place in new[] { "shell:Downloads", "::{26EE0668-A00A-44D7-9371-BEB064C98683}", "::{645FF040-5081-101B-9F08-00AA002F954E}" })
                Assert.Equal(0, (await app.SecondLaunchAsync([.. Marker, place])).ExitCode);

            var lines = File.ReadAllLines(log);
            Assert.Equal(4, lines.Length);
            Assert.StartsWith(fixture.At("Projects") + "\t", lines[0]);
            Assert.StartsWith("shell:Downloads\t", lines[1]);
            Assert.StartsWith("::{645FF040", lines[3]);
            // none of them opened a tab: they stayed in Explorer
            Assert.Single((await app.StateAsync()).Window.Tabs);
        });
    }

    [Fact]
    public async Task RemovingFromTheCommandLineLeavesNothingOfOursWithTheSwitchOn()
    {
        using var fixture = Folders();
        await SuperExplorerApp.WithAppAsync(fixture.At("Photos"), async app =>
        {
            Seed(app, new() { [Dir + @"\shell\Terminal\command"] = new() { [""] = "wt.exe" } });
            await OpenSettings(app);
            await app.InvokeAsync("settings.open-folders-here");
            await WaitChecked(app, true);

            // what an uninstaller runs
            Assert.Equal(0, (await app.SecondLaunchAsync(["--remove-folder-handler"])).ExitCode);
            var left = Registry(app);
            Assert.Equal(["wt.exe"], left[Dir + @"\shell\Terminal\command"].Values.ToArray());
            Assert.DoesNotContain(left.Keys, k => k.Contains("SuperExplorer", StringComparison.OrdinalIgnoreCase) || k.Contains("opennewwindow"));
            Assert.False((await Handler(app)).GetProperty("isOn").GetBoolean());
        });
    }
}
