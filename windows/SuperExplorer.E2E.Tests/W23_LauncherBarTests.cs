using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_23 · "Open here" launcher bar. Nothing is ever launched under test: a launch is written down in <c>features.launcher.launches</c>.
/// The default apps are the stand-ins E2EKit asks for (<c>SE_LAUNCHER_DEFAULTS=terminal</c> → cmd.exe), never the developer's own.
/// Fixture folders only; the folder names are hostile on purpose.
/// </summary>
public class W23_LauncherBarTests
{
    private static readonly string System32 = Environment.SystemDirectory;
    private static readonly string Cmd = Path.Combine(System32, "cmd.exe");
    private static readonly string Notepad = Path.Combine(System32, "notepad.exe");
    private static readonly string Mmc = Path.Combine(System32, "mmc.exe");

    private static JsonElement Launcher(AppState s) => s.Feature("launcher");
    private static JsonElement Bar(AppState s) => Launcher(s).GetProperty("bar");
    private static List<string> ItemIds(AppState s) => Bar(s).GetProperty("items").EnumerateArray().Select(i => i.GetProperty("id").GetString()!).ToList();
    private static List<string> Titles(AppState s) => Bar(s).GetProperty("items").EnumerateArray().Select(i => i.GetProperty("title").GetString()!).ToList();
    private static JsonElement Launches(AppState s) => Launcher(s).GetProperty("launches");
    private static JsonElement Sheet(AppState s) => Launcher(s).GetProperty("sheet");
    private static bool SheetOpen(AppState s) => Sheet(s).ValueKind == JsonValueKind.Object;

    private static Task<AppState> Settled(SuperExplorerApp app, Func<AppState, bool> more) =>
        app.WaitUntilStateAsync("the bar has settled", s => Launcher(s).GetProperty("bar").ValueKind == JsonValueKind.Object
            && Bar(s).GetProperty("settled").GetBoolean() && more(s));

    /// <summary>A user data folder that already holds these sets.</summary>
    private static Fixture UserDataWith(Dictionary<string, object> sets)
    {
        var data = Fixture.Make(prefix: "se-userdata");
        data.Write("settings/launcher.json", JsonSerializer.Serialize(new { sets }));
        return data;
    }

    private static object App(string id, string path, string appId, string[]? when = null) => new Dictionary<string, object?>
    {
        ["id"] = id, ["kind"] = "app", ["appPath"] = path, ["appId"] = appId,
        ["showWhen"] = when == null ? new { type = "always" } : new { type = "has", patterns = when },
    };

    private static object Command(string id, string label, string command) => new Dictionary<string, object?>
    {
        ["id"] = id, ["kind"] = "command", ["label"] = label, ["command"] = command, ["showWhen"] = new { type = "always" },
    };

    [Fact]
    public async Task TheBarOffersTheDefaultAppsAndAButtonOpensTheFolder()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Projects/api/main.go"] = "x", ["Projects/notes.txt"] = "n" });
        var projects = fixture.At("Projects");
        await SuperExplorerApp.WithAppAsync(projects, async app =>
        {
            var state = await Settled(app, s => ItemIds(s).Count == 1);
            Assert.Equal(["default:terminal"], ItemIds(state));
            Assert.Equal(["Windows Terminal"], Titles(state));
            Assert.Equal("Alt+1", Bar(state).GetProperty("items")[0].GetProperty("shortcut").GetString());
            Assert.True(Bar(state).GetProperty("isDefault").GetBoolean());
            Assert.Contains("used by all subfolders", Bar(state).GetProperty("origin").GetString());
            Assert.Equal(projects, Bar(state).GetProperty("target").GetString());
            Assert.Empty(File.ReadAllText(Path.Combine(app.UserData, "app.log")).Split('\n').Where(l => l.StartsWith("launch ")));
            // the default set is derived, never saved
            Assert.False(File.Exists(Path.Combine(app.UserData, "settings", "launcher.json")));

            var elements = await app.WaitUntilAsync("the bar", e => e.WithId("launcher.chip:default:terminal") != null);
            Assert.NotNull(elements.WithId("launcher.bar"));
            Assert.NotNull(elements.WithId("launcher.add"));
            Assert.NotNull(elements.WithId("launcher.origin"));
            Assert.Equal("Open here in Windows Terminal", elements.WithId("launcher.chip:default:terminal")!.Name);
            app.Screenshot("w_23-launcher-bar");

            await app.InvokeAsync("launcher.chip:default:terminal");
            var launches = (await app.WaitUntilStateAsync("a launch", s => Launches(s).GetArrayLength() == 1)).Feature("launcher").GetProperty("launches");
            Assert.Equal(projects, launches[0].GetProperty("folder").GetString());
            Assert.Equal(projects, launches[0].GetProperty("workingDirectory").GetString());
            Assert.Equal(Cmd, launches[0].GetProperty("program").GetString(), ignoreCase: true);
            Assert.Equal(0, launches[0].GetProperty("arguments").GetArrayLength()); // a terminal is told the folder by its working directory only

            // one selected folder is the target; a file, or nothing, leaves it the pane's folder
            await app.SelectAsync("entry:" + fixture.At("Projects/api"));
            await Settled(app, s => Bar(s).GetProperty("target").GetString() == fixture.At("Projects/api"));
            await app.InvokeAsync("launcher.chip:default:terminal");
            var second = (await app.WaitUntilStateAsync("a second launch", s => Launches(s).GetArrayLength() == 2)).Feature("launcher").GetProperty("launches");
            Assert.Equal(fixture.At("Projects/api"), second[1].GetProperty("folder").GetString());
            await app.SelectAsync("entry:" + fixture.At("Projects/notes.txt"));
            await Settled(app, s => Bar(s).GetProperty("target").GetString() == projects);
        });
    }

    [Fact]
    public async Task AltNAndTheFileMenuOpenTheNthAppAndTheLinesNameThem()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Work/a.txt"] = "a" });
        var work = fixture.At("Work");
        await SuperExplorerApp.WithAppAsync(work, async app =>
        {
            var state = await Settled(app, s => ItemIds(s).Count == 1);
            // the menu says which app each line opens, and has no line for an app that is not there
            var lines = Launcher(state).GetProperty("menu");
            Assert.Equal("Open Here in Windows Terminal", lines[0].GetProperty("title").GetString());
            Assert.True(lines[0].GetProperty("enabled").GetBoolean());
            Assert.False(lines[0].GetProperty("hidden").GetBoolean());
            Assert.True(lines[1].GetProperty("hidden").GetBoolean());
            Assert.False(lines[1].GetProperty("enabled").GetBoolean());
            Assert.Equal("Alt+1", (await app.MenuAsync(["File", "Open Here in Windows Terminal"], perform: false)).Key);

            Assert.True((await app.MenuAsync(["File", "Open Here in Windows Terminal"])).Performed);
            await app.WaitUntilStateAsync("launched from the menu", s => Launches(s).GetArrayLength() == 1);

            // the keys: Alt+1 opens the first, Alt+2 has nobody to open
            await app.WaitForElementAsync("entry:" + fixture.At("Work/a.txt"));
            await app.SelectAsync("entry:" + fixture.At("Work/a.txt"));
            await app.KeyAsync("alt+1");
            await app.WaitUntilStateAsync("launched by Alt+1", s => Launches(s).GetArrayLength() == 2);
            await app.KeyAsync("alt+2");
            await app.SendAsync("idle");
            Assert.Equal(2, (await app.StateAsync()).Feature("launcher").GetProperty("launches").GetArrayLength());
            Assert.False((await app.CommandAsync("launcher.open2")));
        });
    }

    [Fact]
    public async Task AFoldersOwnSetIsUsedBySubfoldersShowWhenFollowsTheFilesAndACommandNeverGetsTheFolderInItsText()
    {
        const string hostile = "a&b $x %PATH% it's;(x)";
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["Projects/api/src/x.txt"] = "x", ["Projects/" + hostile + "/f.txt"] = "f", ["Other/o.txt"] = "o",
        });
        var projects = fixture.At("Projects");
        var api = fixture.At("Projects/api");
        using var data = UserDataWith(new Dictionary<string, object>
        {
            [projects] = new { inherit = true, items = new object[] { App("t", Cmd, "terminal"), App("vs", Mmc, "vs", ["*.sln", "*.csproj"]), Command("c", "say hi", "echo hi") } },
        });
        await SuperExplorerApp.WithAppAsync(api, async app =>
        {
            var state = await Settled(app, s => ItemIds(s).Count == 2);
            Assert.Equal(["t", "c"], ItemIds(state)); // Visual Studio only where there is a solution or a project
            Assert.Equal(projects, Bar(state).GetProperty("setFolder").GetString());
            Assert.False(Bar(state).GetProperty("isDefault").GetBoolean());
            Assert.Equal("Set on Projects · used by api", Bar(state).GetProperty("origin").GetString());

            // a solution file appears (made behind the app's back): the bar follows
            fixture.Write("Projects/api/App.sln", "x");
            state = await Settled(app, s => ItemIds(s).Count == 3);
            Assert.Equal(["t", "vs", "c"], ItemIds(state));
            Assert.Equal(["Alt+1", "Alt+2", "Alt+3"], Bar(state).GetProperty("items").EnumerateArray().Select(i => i.GetProperty("shortcut").GetString()).ToArray());
            File.Delete(fixture.At("Projects/api/App.sln"));
            await Settled(app, s => ItemIds(s).Count == 2);

            // the command runs in the folder: the folder is its working directory and appears in no argument
            await app.InvokeAsync("launcher.chip:c");
            var launch = (await app.WaitUntilStateAsync("the command", s => Launches(s).GetArrayLength() == 1)).Feature("launcher").GetProperty("launches")[0];
            Assert.Equal("echo hi", launch.GetProperty("command").GetString());
            Assert.Matches("(?i)(powershell|pwsh)\\.exe$", launch.GetProperty("program").GetString());
            Assert.Equal(["-NoLogo", "-NoExit", "-Command", "echo hi"], launch.GetProperty("arguments").EnumerateArray().Select(a => a.GetString()).ToArray());
            Assert.Equal(api, launch.GetProperty("workingDirectory").GetString());

            // a folder whose name is full of shell characters
            var folder = fixture.At("Projects/" + hostile);
            await app.CommandAsync("go.enclosing");
            await app.InvokeAsync("entry:" + folder);
            await Settled(app, s => s.Pane.Path == folder && Bar(s).GetProperty("target").GetString() == folder);
            await app.InvokeAsync("launcher.chip:c");
            var hostileLaunch = (await app.WaitUntilStateAsync("the second command", s => Launches(s).GetArrayLength() == 2)).Feature("launcher").GetProperty("launches")[1];
            Assert.Equal(folder, hostileLaunch.GetProperty("workingDirectory").GetString());
            Assert.DoesNotContain(hostileLaunch.GetProperty("arguments").EnumerateArray(), a => a.GetString()!.Contains("PATH"));
            Assert.Equal("Set on Projects · used by " + hostile, Bar(await app.StateAsync()).GetProperty("origin").GetString());

            // outside the set's folder the default serves again
            await app.CommandAsync("go.enclosing");
            await app.CommandAsync("go.enclosing");
            var outside = await Settled(app, s => s.Pane.Path == fixture.Path && Bar(s).GetProperty("isDefault").GetBoolean());
            Assert.Equal(["default:terminal"], ItemIds(outside));
        }, userData: data.Path);
    }

    [Fact]
    public async Task TheSheetEditsAFoldersSetAndSavesItOrResetsIt()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Work/api/a.txt"] = "a" });
        var api = fixture.At("Work/api");
        await SuperExplorerApp.WithAppAsync(api, async app =>
        {
            await Settled(app, s => ItemIds(s).Count == 1);
            Assert.True((await app.MenuAsync(["File", "Set apps for this folder…"])).Performed);
            var state = await app.WaitUntilStateAsync("the sheet", SheetOpen);
            Assert.Equal("inherit", Sheet(state).GetProperty("source").GetString());
            Assert.Equal(1, Sheet(state).GetProperty("items").GetArrayLength());
            var elements = await app.WaitUntilAsync("its controls", e => e.WithId("launcher.source.custom") != null && e.WithId("launcher.add-app") != null);
            Assert.NotNull(elements.WithId("launcher.source.same"));
            Assert.NotNull(elements.WithId("launcher.sheet.origin"));
            app.Screenshot("w_23-launcher-sheet");

            // add an app through the picker (a file stands in for it) — editing flips "Same as" to Custom
            File.WriteAllText(Path.Combine(app.UserData, "e2e-launcher-pick.json"), JsonSerializer.Serialize(new { path = Notepad }));
            await app.InvokeAsync("launcher.add-app");
            state = await app.WaitUntilStateAsync("an app was added", s => Sheet(s).GetProperty("items").GetArrayLength() == 2);
            Assert.Equal("custom", Sheet(state).GetProperty("source").GetString());
            Assert.Equal("Notepad", Sheet(state).GetProperty("items")[1].GetProperty("title").GetString());
            Assert.Equal(Notepad, Sheet(state).GetProperty("items")[1].GetProperty("path").GetString(), ignoreCase: true);
            Assert.False(File.Exists(Path.Combine(app.UserData, "e2e-launcher-pick.json")));
            var notepad = Sheet(state).GetProperty("items")[1].GetProperty("id").GetString()!;

            // add a command
            await app.InvokeAsync("launcher.add-command");
            await app.WaitForElementAsync("launcher.command.text");
            app.SetText("launcher.command.label", "dev");
            app.SetText("launcher.command.text", "npm run dev");
            await app.InvokeAsync("launcher.command.commit");
            state = await app.WaitUntilStateAsync("a command was added", s => Sheet(s).GetProperty("items").GetArrayLength() == 3);
            Assert.Equal("npm run dev", Sheet(state).GetProperty("items")[2].GetProperty("command").GetString());
            var command = Sheet(state).GetProperty("items")[2].GetProperty("id").GetString()!;

            // reorder: the command goes above Notepad
            await app.InvokeAsync("launcher.up:" + command);
            state = await app.WaitUntilStateAsync("moved up", s => Sheet(s).GetProperty("items")[1].GetProperty("id").GetString() == command);
            Assert.Equal(notepad, Sheet(state).GetProperty("items")[2].GetProperty("id").GetString());

            // Notepad shows only where there is a go.mod — a custom pattern, still blank: Save refuses
            await app.ExpandAsync("launcher.when:" + notepad);
            await app.SelectAsync($"launcher.when:{notepad}:custom");
            await app.WaitUntilStateAsync("a blank pattern", s => Sheet(s).GetProperty("items")[2].GetProperty("showWhen")[0].GetString() == "");
            await app.PressInDialogAsync("Save");
            state = await app.WaitUntilStateAsync("refused", s => Sheet(s).ValueKind == JsonValueKind.Object && Sheet(s).GetProperty("problem").ValueKind == JsonValueKind.String);
            Assert.Contains("pattern", Sheet(state).GetProperty("problem").GetString());
            Assert.Equal(0, Launcher(state).GetProperty("writes").GetInt32());

            app.SetText("launcher.pattern:" + notepad, "go.mod, *.go");
            await app.WaitUntilStateAsync("a pattern", s => Sheet(s).GetProperty("items")[2].GetProperty("showWhen").GetArrayLength() == 2);
            app.Screenshot("w_23-launcher-sheet-edited");
            await app.PressInDialogAsync("Save");
            state = await app.WaitUntilStateAsync("saved", s => !SheetOpen(s) && Launcher(s).GetProperty("writes").GetInt32() == 1);
            var saved = Launcher(state).GetProperty("sets").GetProperty(api);
            Assert.True(saved.GetProperty("inherit").GetBoolean());
            Assert.Equal(["app", "command", "app"], saved.GetProperty("items").EnumerateArray().Select(i => i.GetProperty("kind").GetString()).ToArray());
            Assert.Equal(["go.mod", "*.go"], saved.GetProperty("items")[2].GetProperty("showWhen").EnumerateArray().Select(p => p.GetString()).ToArray());
            Assert.Contains("npm run dev", File.ReadAllText(Path.Combine(app.UserData, "settings", "launcher.json")));
            // the bar now shows the folder's own set: Notepad waits for a go.mod
            state = await Settled(app, s => Bar(s).GetProperty("setFolder").GetString() == api && ItemIds(s).Count == 2);
            Assert.Equal(["Windows Terminal", "dev"], Titles(state));
            fixture.Write("Work/api/go.mod", "module x");
            state = await Settled(app, s => ItemIds(s).Count == 3);
            Assert.Equal(["Windows Terminal", "dev", "Notepad"], Titles(state));

            // reopen: the folder has its own set; "Reset to inherited" and Save take it away again
            Assert.True((await app.MenuAsync(["File", "Set apps for this folder…"])).Performed);
            state = await app.WaitUntilStateAsync("the sheet again", SheetOpen);
            Assert.Equal("custom", Sheet(state).GetProperty("source").GetString());
            await app.InvokeAsync("launcher.reset");
            await app.WaitUntilStateAsync("same as", s => Sheet(s).GetProperty("source").GetString() == "inherit");
            await app.PressInDialogAsync("Save");
            state = await app.WaitUntilStateAsync("reset", s => !SheetOpen(s) && Launcher(s).GetProperty("sets").EnumerateObject().Count() == 0);
            await Settled(app, s => Bar(s).GetProperty("isDefault").GetBoolean() && ItemIds(s).Count == 1);
        });
    }

    [Fact]
    public async Task CancellingTheSheetChangesNothing()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Work/a.txt"] = "a" });
        await SuperExplorerApp.WithAppAsync(fixture.At("Work"), async app =>
        {
            await Settled(app, s => ItemIds(s).Count == 1);
            await app.MenuAsync(["File", "Set apps for this folder…"]);
            await app.WaitUntilStateAsync("the sheet", SheetOpen);
            File.WriteAllText(Path.Combine(app.UserData, "e2e-launcher-pick.json"), JsonSerializer.Serialize(new { path = Notepad }));
            await app.InvokeAsync("launcher.add-app");
            await app.WaitUntilStateAsync("an app", s => Sheet(s).GetProperty("items").GetArrayLength() == 2);
            await app.PressInDialogAsync("Cancel");
            var state = await app.WaitUntilStateAsync("closed", s => !SheetOpen(s));
            Assert.Equal(0, Launcher(state).GetProperty("writes").GetInt32());
            Assert.False(File.Exists(Path.Combine(app.UserData, "settings", "launcher.json")));
            Assert.Equal(1, Bar(state).GetProperty("items").GetArrayLength());
        });
    }

    [Fact]
    public async Task TheBarIsHiddenWhileTheListShowsSearchResults()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Work/needle.txt"] = "a", ["Work/hay.txt"] = "b" });
        await SuperExplorerApp.WithAppAsync(fixture.At("Work"), async app =>
        {
            await Settled(app, s => ItemIds(s).Count == 1);
            Assert.False(Bar(await app.StateAsync()).GetProperty("layout").GetProperty("hidden").GetBoolean());
            await app.WaitForElementAsync("search.field");
            app.SetText("search.field", "needle");
            await app.WaitUntilStateAsync("hidden while searching", s => Bar(s).GetProperty("hidden").GetBoolean() && Bar(s).GetProperty("layout").GetProperty("hidden").GetBoolean());
            Assert.Null(app.Element("launcher.bar"));
            app.SetText("search.field", "");
            await app.WaitUntilStateAsync("back", s => !Bar(s).GetProperty("hidden").GetBoolean() && !Bar(s).GetProperty("layout").GetProperty("hidden").GetBoolean());
            await app.WaitForElementAsync("launcher.bar");
        });
    }

    [Fact]
    public async Task ANarrowWindowTurnsTheBarIntoIconsThenAMenuAndNothingIsLost()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Projects/api/x.txt"] = "x" });
        var projects = fixture.At("Projects");
        using var data = UserDataWith(new Dictionary<string, object>
        {
            [projects] = new
            {
                inherit = true,
                items = new object[]
                {
                    App("t", Cmd, "terminal"), App("n", Notepad, "n1"), App("m", Mmc, "m1"), Command("c1", "install dependencies", "npm install"),
                    Command("c2", "run the development server", "npm run dev"),
                },
            },
        });
        await SuperExplorerApp.WithAppAsync(projects, async app =>
        {
            var state = await Settled(app, s => ItemIds(s).Count == 5);
            var frame = state.Window.Frame!;
            var all = ItemIds(state);
            var styles = new List<string>();
            var sawOverflow = false;
            var sawNoTitle = false;
            string? previous = null;
            var first = Bar(state).GetProperty("layout").GetProperty("width").GetDouble();
            var scale = frame.Width / first;
            var barMargin = frame.Width - first; // what the window has beside the bar
            foreach (var width in new[] { 0, 700, 560, 450, 350, 280 })
            {
                await app.SendAsync("tabs.e2e-window", new Dictionary<string, object?> { ["x"] = frame.X, ["y"] = frame.Y, ["width"] = (width == 0 ? first : width) * scale, ["height"] = frame.Height });
                // the window follows asynchronously, and may stop at its minimum: wait until the bar has the room the window now has
                var want = (width == 0 ? first : width) * scale;
                double? lastFrame = null;
                await app.WaitUntilStateAsync($"the bar {width} wide", s =>
                {
                    var now = s.Window.Frame!.Width;
                    var stopped = now <= want + 1 || lastFrame == now;
                    lastFrame = now;
                    return stopped && Math.Abs(Bar(s).GetProperty("layout").GetProperty("width").GetDouble() - (now - barMargin)) < 2;
                });
                await app.SendAsync("idle");
                await app.SendAsync("idle");
                state = await app.StateAsync();
                var fit = Bar(state).GetProperty("layout").GetProperty("fit");
                var visible = fit.GetProperty("visible").EnumerateArray().Select(v => v.GetString()!).ToList();
                var overflow = fit.GetProperty("overflow").EnumerateArray().Select(v => v.GetString()!).ToList();
                // nothing is lost: every app is a button or a line of the » menu, in order
                Assert.Equal(all, visible.Concat(overflow).ToList());
                var style = fit.GetProperty("style").GetString()!;
                styles.Add(style);
                sawOverflow |= overflow.Count > 0;
                sawNoTitle |= !fit.GetProperty("titleShown").GetBoolean();
                if (overflow.Count > 0) Assert.True(fit.GetProperty("overflowShown").GetBoolean());
                if (style == "full") Assert.Empty(overflow);
                if (previous == "icons") Assert.Equal("icons", style); // never back to names while the window shrinks
                previous = style;
                // the elements: the buttons that are visible are there, the others are not
                var elements = await app.WaitUntilAsync($"the buttons at {width}", e => visible.All(id => e.WithId("launcher.chip:" + id) != null));
                foreach (var id in overflow) Assert.Null(elements.WithId("launcher.chip:" + id));
                if (overflow.Count > 0) Assert.NotNull(elements.WithId("launcher.overflow"));
            }
            Assert.True(sawOverflow, string.Join(",", styles));
            app.Screenshot("w_23-launcher-bar-narrow");
        }, userData: data.Path);
    }
}
