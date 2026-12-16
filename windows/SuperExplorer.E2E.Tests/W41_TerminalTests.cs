using System.Diagnostics;
using System.Text.Json;
using System.Text.RegularExpressions;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_41 · A terminal inside the window: real shells in a fixture profile, checked by the text on the terminal's screen. The
/// user's profile scripts are never run, and copy / paste use the app's private clipboard files.
/// </summary>
public class W41_TerminalTests
{
    private const string Prompt = "PS> ";

    private static List<JsonElement> Terminals(AppState state) => state.Feature("terminal").GetProperty("terminals").EnumerateArray().ToList();
    private static string Screen(AppState state) => Terminals(state) is [var t, ..] ? t.GetProperty("screen").GetString()! : "";
    private static string Flat(AppState state) => Screen(state).Replace("\n", "");
    private static bool Waiting(AppState state) => Terminals(state) is [var t, ..]
        && t.GetProperty("atPrompt").GetBoolean() && t.GetProperty("lineClean").GetBoolean() && Screen(state).TrimEnd().EndsWith(Prompt.TrimEnd(), StringComparison.Ordinal);

    private static Task<AppState> AtPrompt(SuperExplorerApp app) => Until(app, "an empty prompt", Waiting);
    private static Task<AppState> Shows(SuperExplorerApp app, string text) =>
        Until(app, $"the terminal shows {text}", s => Flat(s).Contains(text, StringComparison.Ordinal));

    /// <summary>Waits for something about the terminal; a failure says what its screen held.</summary>
    private static async Task<AppState> Until(SuperExplorerApp app, string what, Func<AppState, bool> done)
    {
        try { return await app.WaitUntilStateAsync(what, done); }
        catch (E2EException e)
        {
            var state = await app.StateAsync();
            var terminals = state.Features.TryGetValue("terminal", out var found) ? found.ToString() : $"none ({state.Windows.Count} windows)";
            throw new E2EException(e.Message + "\nterminal: " + terminals + app.LogTail(25));
        }
    }

    private static async Task Line(SuperExplorerApp app, string text)
    {
        await app.TypeAsync(text);
        await app.KeyAsync("enter");
    }

    private static async Task Run(SuperExplorerApp app, string command) => Assert.True(await app.CommandAsync(command), command + " did not run");

    private static Dictionary<string, string> Profile(Fixture fixture, string userData, string shell = "PowerShell")
    {
        var profile = fixture.At("profile.ps1");
        File.WriteAllText(profile, $"function global:prompt {{ '{Prompt}' }}\n");
        var settings = Path.Combine(userData, "settings", "terminal.json");
        Directory.CreateDirectory(Path.GetDirectoryName(settings)!);
        File.WriteAllText(settings, $$"""{"shell":"{{shell}}","follow":true}""");
        return new() { ["SE_TERMINAL_PROFILE"] = profile };
    }

    private static bool Alive(int pid)
    {
        try
        {
            using var process = Process.GetProcessById(pid);
            return !process.HasExited;
        }
        catch (ArgumentException) { return false; }
    }

    private static async Task Gone(params int[] pids)
    {
        var clock = Stopwatch.StartNew();
        while (pids.Any(Alive) && clock.Elapsed < TimeSpan.FromSeconds(10)) await Task.Delay(100);
        Assert.DoesNotContain(pids, Alive);
    }

    [Fact]
    public async Task ATerminalRunsInTheFolderFollowsItAndAsksBeforeEndingAJob()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["Work/Sub/inner.txt"] = "i", ["Work/it's $100 & `more`.txt"] = "q", ["Work/a.txt"] = "a", ["data/keep"] = "k",
        });
        var work = fixture.At("Work");
        var sub = fixture.At("Work/Sub");
        var odd = fixture.At("Work/it's $100 & `more`.txt");
        var userData = fixture.At("data");
        var env = Profile(fixture, userData);
        await SuperExplorerApp.WithAppAsync(work, async app =>
        {
            await app.WaitForElementAsync("entry:" + odd);

            // Ctrl+` opens a terminal beside the files, in their folder
            await app.KeyAsync("ctrl+`");
            var state = await AtPrompt(app);
            var terminal = Assert.Single(Terminals(state));
            Assert.Equal(work, terminal.GetProperty("folder").GetString());
            Assert.Equal(2, terminal.GetProperty("number").GetInt32());
            Assert.True(terminal.GetProperty("active").GetBoolean());
            var shell = terminal.GetProperty("pid").GetInt32();
            Assert.True(Alive(shell));

            await Line(app, "echo \"sum-$(40+2)\"; (Get-Location).Path");
            state = await Shows(app, "sum-42");
            await Shows(app, "sum-42" + work);

            // a program cannot put anything on the clipboard
            await Line(app, "[Console]::Write(\"$([char]27)]52;c;aGlqYWNr$([char]7)\"); echo osc-done");
            await Shows(app, "osc-done");
            Assert.False(File.Exists(Path.Combine(userData, "terminal-clipboard.txt")));
            await AtPrompt(app);

            // the header and the file pane follow the shell
            await Line(app, "cd Sub");
            await Until(app, "both panes in Sub", s =>
                Terminals(s)[0].GetProperty("folder").GetString() == sub && s.Window.Tabs[0].Panes[0].Path == sub);
            await AtPrompt(app);

            // and the terminal follows the file pane, only while its line is empty
            await app.KeyAsync("ctrl+`");
            await Until(app, "the files have the keyboard", s => !Terminals(s)[0].GetProperty("active").GetBoolean());
            await Run(app, "go.enclosing");
            await Until(app, "the shell went up", s => Terminals(s)[0].GetProperty("folder").GetString() == work);
            await Shows(app, "Set-Location -LiteralPath");
            await AtPrompt(app);

            await app.KeyAsync("ctrl+`");
            await app.TypeAsync("half");
            await Until(app, "half a line", s => Screen(s).TrimEnd().EndsWith("half", StringComparison.Ordinal));
            var before = Screen(await app.StateAsync());
            await app.KeyAsync("ctrl+`");
            await app.DoubleClickAsync("entry:" + sub);
            await Until(app, "files in Sub", s => s.Window.Tabs[0].Panes[0].Path == sub);
            await Task.Delay(700);
            state = await app.StateAsync();
            Assert.Equal(before, Screen(state)); // nothing was typed after "half"
            Assert.Equal(work, Terminals(state)[0].GetProperty("folder").GetString());
            await Run(app, "go.enclosing");
            await app.WaitForElementAsync("entry:" + odd);
            await app.KeyAsync("ctrl+`");
            await app.KeyAsync("escape");
            await app.KeyAsync("enter");
            await AtPrompt(app);
            await Run(app, "terminal.clear");
            state = await Until(app, "a cleared screen", s => Screen(s).Trim() == Prompt.TrimEnd());
            await Line(app, "echo after-clear");
            state = await Shows(app, "after-clear");
            Assert.Matches(@"^PS> echo after-clear\s*\nafter-clear", Screen(state));
            await AtPrompt(app);
            await Run(app, "terminal.clear");
            await Until(app, "a cleared screen", s => Screen(s).Trim() == Prompt.TrimEnd());

            // a dropped file types its quoted path and no Enter
            var row = (await app.WaitForElementAsync("entry:" + odd)).Bounds;
            var target = (await app.WaitForElementAsync("terminal")).Bounds;
            await app.DragAsync(row.X + 40, row.Y + row.Height / 2, target.X + target.Width / 2, target.Y + target.Height / 2);
            var quoted = "'" + odd.Replace("'", "''") + "'";
            state = await Shows(app, quoted);
            Assert.False(Terminals(state)[0].GetProperty("lineClean").GetBoolean());
            Assert.True(File.Exists(odd));
            // Enter now, and the shell reads it back as that one file
            await app.KeyAsync("home");
            await app.TypeAsync("(Get-Item -LiteralPath ");
            await app.KeyAsync("end");
            await Line(app, ").Length; echo read-ok");
            await Shows(app, "read-ok");
            state = await AtPrompt(app);
            Assert.Matches(@"(?m)^1\s*$", Screen(state));

            // pasted files type their paths too
            await Run(app, "terminal.clear");
            await app.KeyAsync("ctrl+`");
            await app.SelectAsync("entry:" + fixture.At("Work/a.txt"));
            await Run(app, "edit.copy");
            await app.KeyAsync("ctrl+`");
            await app.KeyAsync("ctrl+v");
            await Shows(app, $"'{fixture.At("Work/a.txt")}'");
            await app.KeyAsync("escape");

            // select all, copy
            await Run(app, "terminal.select-all");
            await Until(app, "all selected", s => Terminals(s)[0].GetProperty("selection").GetString()!.Contains(Prompt.TrimEnd()));
            await app.KeyAsync("ctrl+c");
            await Until(app, "copied", _ => File.Exists(Path.Combine(userData, "terminal-clipboard.txt")));
            Assert.Contains(Prompt.TrimEnd(), File.ReadAllText(Path.Combine(userData, "terminal-clipboard.txt")));

            // closing a busy terminal asks; its whole process tree ends with it
            await app.KeyAsync("enter");
            await AtPrompt(app);
            await Line(app, "$p = Start-Process ping -ArgumentList '-n','120','127.0.0.1' -NoNewWindow -PassThru -RedirectStandardOutput out.txt; echo \"child=$($p.Id)=\"; Start-Sleep 120");
            state = await Until(app, "the child runs", s => Regex.IsMatch(Flat(s), @"child=\d+=") && Terminals(s)[0].GetProperty("busy").GetBoolean());
            var child = int.Parse(Regex.Match(Flat(state), @"child=(\d+)=").Groups[1].Value);
            Assert.True(Alive(child));

            await Run(app, "split.close-pane");
            await app.PressInDialogAsync("Cancel");
            await Until(app, "the question is gone", s => !s.Feature("terminal").GetProperty("asking").GetBoolean());
            Assert.Single(Terminals(await app.StateAsync()));
            Assert.True(Alive(shell));

            app.Screenshot("w_41-terminal");

            await Run(app, "split.close-pane");
            await app.PressInDialogAsync("Close anyway");
            await Until(app, "the terminal is gone", s => Terminals(s).Count == 0 && s.Window.Tabs[0].Panes.Count == 1);
            await Gone(shell, child);
        }, userData: userData, env: env);
    }

    /// <summary>The distribution a WSL test runs in; the test is skipped on a machine with none that has bash.</summary>
    private static string? Distro()
    {
        try
        {
            var info = new ProcessStartInfo("wsl.exe") { RedirectStandardOutput = true, RedirectStandardError = true, CreateNoWindow = true, StandardOutputEncoding = System.Text.Encoding.Unicode };
            info.ArgumentList.Add("--list"); info.ArgumentList.Add("--quiet");
            using var list = Process.Start(info)!;
            var names = list.StandardOutput.ReadToEnd().Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).Where(n => n.StartsWith("Ubuntu", StringComparison.OrdinalIgnoreCase)).ToList();
            list.WaitForExit(15000);
            return names.FirstOrDefault();
        }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException) { return null; }
    }

    [Fact]
    public async Task WslIsASettingAndItsShellFollowsTheFolders()
    {
        var distro = Distro();
        if (distro == null) return; // no WSL distribution with bash on this machine: the unit tests cover the command line
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["Work/Sub/inner.txt"] = "i", ["Work/it's $100.txt"] = "q", ["data/keep"] = "k",
        });
        var work = fixture.At("Work");
        var sub = fixture.At("Work/Sub");
        var odd = fixture.At("Work/it's $100.txt");
        var userData = fixture.At("data");
        var settings = Path.Combine(userData, "settings", "terminal.json");
        Directory.CreateDirectory(Path.GetDirectoryName(settings)!);
        File.WriteAllText(settings, JsonSerializer.Serialize(new { shell = "Wsl", distro, follow = true }));
        var wslWork = "/mnt/" + char.ToLowerInvariant(work[0]) + work[2..].Replace('\\', '/');
        await SuperExplorerApp.WithAppAsync(work, async app =>
        {
            await app.WaitForElementAsync("entry:" + odd);
            await app.SelectAsync("entry:" + odd);
            await Run(app, "edit.copy");
            await app.KeyAsync("ctrl+`");
            var state = await Until(app, "a bash prompt", s => Terminals(s) is [var t] && t.GetProperty("atPrompt").GetBoolean() && t.GetProperty("kind").GetString() == "Wsl");
            var terminal = Assert.Single(Terminals(state));
            Assert.Equal(work, terminal.GetProperty("folder").GetString());

            await Line(app, "echo \"sum-$((40+2))\"; pwd");
            await Shows(app, "sum-42" + wslWork);

            // a pasted file is typed quoted for bash, with no Enter
            await app.KeyAsync("ctrl+v");
            await Until(app, "the path", s => Flat(s).Contains("it'\\''s \\$100.txt", StringComparison.Ordinal) || Flat(s).Contains("it'\\''s $100.txt", StringComparison.Ordinal));
            await app.KeyAsync("ctrl+c");
            await Until(app, "a clean prompt", s => Terminals(s)[0].GetProperty("atPrompt").GetBoolean());

            // the header and the file pane follow the shell's cd
            await Line(app, "cd Sub");
            await Until(app, "both panes in Sub", s =>
                Terminals(s)[0].GetProperty("folder").GetString() == sub && s.Window.Tabs[0].Panes[0].Path == sub);
            app.Screenshot("w_41-terminal-wsl");

            // and the terminal follows the file pane
            await app.KeyAsync("ctrl+`");
            await Run(app, "go.enclosing");
            await Until(app, "the shell went up", s => Terminals(s)[0].GetProperty("folder").GetString() == work);
        }, userData: userData);
    }

    [Fact]
    public async Task CommandPromptIsTheSettingAndExitClosesThePane()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["Work/100%OS%.txt"] = "p", ["Work/Sub"] = Fixture.Dir, ["data/keep"] = "k",
        });
        var work = fixture.At("Work");
        var odd = fixture.At("Work/100%OS%.txt");
        var userData = fixture.At("data");
        var env = Profile(fixture, userData, "Cmd");
        env["PROMPT"] = "CMD$G ";
        await SuperExplorerApp.WithAppAsync(work, async app =>
        {
            await app.SelectAsync("entry:" + odd);
            await Run(app, "edit.copy");
            await app.KeyAsync("ctrl+`");
            await Until(app, "a cmd prompt", s => Terminals(s) is [var t] && t.GetProperty("atPrompt").GetBoolean() && Screen(s).Contains("CMD>"));
            await app.KeyAsync("ctrl+v");
            await Until(app, "the path", s => Flat(s).Contains("100\"^%\"OS\"^%\""));
            await app.KeyAsync("home");
            await app.TypeAsync("type ");
            await app.KeyAsync("enter");
            // the file's one letter, so %OS% stayed the name's own
            await Until(app, "the file read", s => Regex.IsMatch(Screen(s), @"(?m)^p\s*$"));

            await Line(app, "cd Sub");
            await Until(app, "followed", s => s.Window.Tabs[0].Panes[0].Path == fixture.At("Work/Sub"));
            // with following off, the panes go their own ways
            await Run(app, "terminal.follow");
            await app.KeyAsync("ctrl+`");
            await Run(app, "go.enclosing");
            await app.WaitUntilStateAsync("files up", s => s.Window.Tabs[0].Panes[0].Path == work);
            await Task.Delay(700);
            Assert.Equal(fixture.At("Work/Sub"), Terminals(await app.StateAsync())[0].GetProperty("folder").GetString());
            await app.KeyAsync("ctrl+`");

            // the shell is a setting
            Assert.True((await app.MenuAsync(["File", "Settings…"])).Performed);
            var open = await app.WaitUntilStateAsync("Settings is open", s => s.Feature("settings").GetProperty("windowHandle").GetInt64() != 0);
            var main = (await app.StateAsync()).Window;
            app.UseWindowHandle(open.Feature("settings").GetProperty("windowHandle").GetInt64());
            await app.SelectAsync("settings.terminal.shell:powershell");
            await app.WaitUntilStateAsync("saved", s => s.Feature("terminal").GetProperty("shell").GetString() == "PowerShell");
            app.UseWindow(main);

            await Line(app, "exit");
            await Until(app, "the pane closed", s => Terminals(s).Count == 0 && s.Window.Tabs[0].Panes.Count == 1);
        }, userData: userData, env: env);
    }

    private static JsonElement Menu(AppState state) => state.Feature("contextmenu");

    private static async Task Busy(SuperExplorerApp app)
    {
        await AtPrompt(app);
        await Line(app, "Start-Sleep 120");
        await Until(app, "busy", s => Terminals(s)[0].GetProperty("busy").GetBoolean());
    }

    private static Task Answered(SuperExplorerApp app) =>
        Until(app, "the question is gone", s => !s.Feature("terminal").GetProperty("asking").GetBoolean());

    [Fact]
    public async Task OpenTerminalHereAndEveryWayOfClosingABusyOneAsks()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Work/Sub/inner.txt"] = "i", ["data/keep"] = "k" });
        var work = fixture.At("Work");
        var sub = fixture.At("Work/Sub");
        var userData = fixture.At("data");
        var env = Profile(fixture, userData);
        env["SE_E2E_CONFIRM_QUIT"] = "1";
        var shell = 0;
        var app = await SuperExplorerApp.LaunchAsync(work, null, userData, "dark", env);
        try
        {
            static bool Previewing(AppState s) => s.Feature("preview").GetProperty("shown").GetBoolean();
            await app.WaitForElementAsync("entry:" + sub);
            if (!Previewing(await app.StateAsync())) await Run(app, "preview.toggle");
            await app.WaitUntilStateAsync("the preview pane", Previewing);

            // the right-click menu of a folder
            await app.WaitForElementAsync("entry:" + sub);
            await app.RightClickAsync("entry:" + sub);
            await app.WaitUntilStateAsync("the menu", s => Menu(s).GetProperty("open").GetBoolean());
            await app.SendAsync("contextmenu.choose", new Dictionary<string, object?> { ["line"] = "terminal-here" });
            var state = await Until(app, "a terminal in Sub", s => Terminals(s) is [var t] && t.GetProperty("folder").GetString() == sub && Waiting(s));
            shell = Terminals(state)[0].GetProperty("pid").GetInt32();
            Assert.Equal(work, state.Window.Tabs[0].Panes[0].Path);
            app.Screenshot("w_41-terminal-dark");

            // the preview pane stays away beside a terminal; asking for it brings it for this tab, the saved wish stays
            await app.WaitUntilStateAsync("no preview", s => !Previewing(s));
            await Run(app, "preview.toggle");
            await app.WaitUntilStateAsync("the preview pane again", Previewing);
            await Run(app, "preview.toggle");
            await app.WaitUntilStateAsync("no preview again", s => !Previewing(s));
            Assert.Contains("true", File.ReadAllText(Path.Combine(userData, "settings", "preview.json")));
            await Busy(app);

            // a smaller layout: from the files, one pane would end the terminal
            await app.KeyAsync("ctrl+`");
            await app.WaitUntilStateAsync("the files have the keyboard", s => !Terminals(s)[0].GetProperty("active").GetBoolean());
            await Run(app, "split.single");
            await app.PressInDialogAsync("Cancel");
            await Answered(app);
            Assert.Equal(2, (await app.StateAsync()).Window.Tabs[0].Panes.Count);

            // closing a tab
            await Run(app, "tab.new");
            await app.WaitUntilStateAsync("two tabs", s => s.Window.Tabs.Count == 2);
            await Run(app, "tab.previous");
            await app.WaitUntilStateAsync("the first tab", s => s.Window.ActiveTab == 0);
            await Run(app, "tab.close");
            await app.PressInDialogAsync("Cancel");
            await Answered(app);
            Assert.Equal(2, (await app.StateAsync()).Window.Tabs.Count);

            // closing the window, and the app
            foreach (var command in new[] { "window.close", "app.exit" })
            {
                await Run(app, command);
                await app.PressInDialogAsync("Cancel");
                await Answered(app);
                Assert.True(Alive(shell), command);
            }

            // the title bar's own close button asks too
            await app.InvokeAsync("Close");
            await app.PressInDialogAsync("Cancel");
            await Answered(app);
            Assert.True(Alive(shell), "the close button");

            // yes: the window goes, and the shell with it
            await Run(app, "app.exit");
            await app.PressInDialogAsync("Close anyway");
            await Gone(shell);
        }
        finally { await app.QuitAsync(); }

        // the next start brings the terminal pane back, with a shell of its own
        await SuperExplorerApp.WithAppAsync(work, async again =>
        {
            var state = await Until(again, "the terminal again", s => Terminals(s) is [var t] && t.GetProperty("folder").GetString() == sub && t.GetProperty("running").GetBoolean());
            Assert.NotEqual(shell, Terminals(state)[0].GetProperty("pid").GetInt32());
        }, userData: userData, env: env);
    }

    [Fact]
    public async Task OpenTerminalHereFromAPathBarCrumbAndFromASidebarRow()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Work/Sub/inner.txt"] = "i", ["Pinned/x.txt"] = "x", ["data/keep"] = "k" });
        var work = fixture.At("Work");
        var sub = fixture.At("Work/Sub");
        var pinned = fixture.At("Pinned");
        var userData = fixture.At("data");
        var env = Profile(fixture, userData);
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.DoubleClickAsync("entry:" + work);
            await app.DoubleClickAsync("entry:" + sub);
            await Until(app, "in Sub", s => s.Window.Tabs[0].Panes[0].Path == sub);
            // a crumb of a parent folder
            await app.WaitForElementAsync("crumb:" + work);
            await app.WithInputAsync(async () =>
            {
                await app.RightClickAsync("crumb:" + work);
                await app.WaitForElementAsync("crumb.menu:open-terminal");
                await app.ClickAsync("crumb.menu:open-terminal");
            });
            var state = await Until(app, "a terminal in Work", s => Terminals(s) is [var t] && t.GetProperty("folder").GetString() == work && Waiting(s));
            Assert.Equal(sub, state.Window.Tabs[0].Panes[0].Path); // the files stayed where they were
            await Run(app, "split.close-pane");
            await Until(app, "no terminal", s => Terminals(s).Count == 0);

            // a pinned folder in the sidebar
            await app.KeyAsync("alt+up");
            await app.KeyAsync("alt+up");
            await Until(app, "in the fixture", s => s.Window.Tabs[0].Panes[0].Path == fixture.Path);
            await app.SelectAsync("entry:" + pinned);
            Assert.True(await app.CommandAsync("favorites.add"));
            await app.WaitForElementAsync("sidebar:" + pinned);
            await app.WithInputAsync(async () =>
            {
                await app.RightClickAsync("sidebar:" + pinned);
                await app.WaitForElementAsync("sidebar.menu:open-terminal");
                await app.ClickAsync("sidebar.menu:open-terminal");
            });
            await Until(app, "a terminal in Pinned", s => Terminals(s) is [var t] && t.GetProperty("folder").GetString() == pinned && Waiting(s));
        }, userData: userData, env: env);
    }
}
