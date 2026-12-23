using System.Diagnostics;
using SuperExplorer.E2EKit;
using Xunit.Abstractions;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_15 · Folders handed over by Windows open as tabs. Paths are delivered through the seam (the same code a second launch ends in),
/// and a few tests start a real second process of the built app on a fixture user-data folder: it must find the running app,
/// hand its arguments over and end.
/// </summary>
public class W15_OpenFromOutsideTests(ITestOutputHelper output)
{
    private static Fixture Folders() => Fixture.Make(new Dictionary<string, Fixture.Item>
    {
        ["Photos/Rome/forum.txt"] = "x",
        ["Photos/beach.txt"] = "sand",
        ["Projects/plan.md"] = "# plan",
        ["Projects/notes.txt"] = "n",
        ["Projects/Archive"] = Fixture.Dir,
        ["Music"] = Fixture.Dir,
    });

    private static PaneSnapshot Active(WindowState window) => window.Tabs[window.ActiveTab].Panes[window.Tabs[window.ActiveTab].ActivePane];

    private static Task Deliver(SuperExplorerApp app, string cwd, params string[] args) =>
        app.SendAsync("open-from-outside.e2e-deliver", new Dictionary<string, object?> { ["args"] = args, ["cwd"] = cwd });

    [Fact]
    public async Task AFolderOpensInANewTabAfterTheCurrentOneAndShows()
    {
        using var fixture = Folders();
        var photos = fixture.At("Photos");
        await SuperExplorerApp.WithAppAsync(photos, async app =>
        {
            await Deliver(app, fixture.Path, fixture.At("Projects"));
            var state = await app.WaitUntilStateAsync("the folder is open in a tab",
                s => s.Window.Tabs.Count == 2 && Active(s.Window).Path == fixture.At("Projects") && Active(s.Window).LoadState == "loaded");
            Assert.Equal(1, state.Window.ActiveTab);
            Assert.Equal(photos, state.Window.Tabs[0].Panes[0].Path); // the first tab is as it was
            Assert.Single(state.Windows);
            app.Screenshot("w_15-open-from-outside");
        });
    }

    [Fact]
    public async Task AFileOpensItsFolderWithTheFileSelectedAndSelectSwitchWorksToo()
    {
        using var fixture = Folders();
        var photos = fixture.At("Photos");
        await SuperExplorerApp.WithAppAsync(photos, async app =>
        {
            await Deliver(app, fixture.Path, fixture.At("Projects/plan.md"));
            var state = await app.WaitUntilStateAsync("plan.md is selected in Projects", s =>
                s.Window.Tabs.Count == 2 && Active(s.Window).Path == fixture.At("Projects") && Active(s.Window).SelectedNames is ["plan.md"]);
            Assert.Equal(2, state.Window.Tabs.Count);

            // Explorer's own spelling, in one argument and in two, and a relative path from the folder of the launch
            await Deliver(app, fixture.Path, "/select," + fixture.At("Photos/beach.txt"));
            await app.WaitUntilStateAsync("beach.txt", s => s.Window.Tabs.Count == 3 && Active(s.Window).SelectedNames is ["beach.txt"]);
            await Deliver(app, fixture.At("Photos"), "/select,", "Rome");
            await app.WaitUntilStateAsync("Rome selected in Photos", s =>
                s.Window.Tabs.Count == 4 && Active(s.Window).Path == photos && Active(s.Window).SelectedNames is ["Rome"]);
        });
    }

    [Fact]
    public async Task MissingPathsAreSkippedRepeatsDroppedAndAtMostThirtyTabsOpen()
    {
        using var fixture = Folders();
        var many = Enumerable.Range(0, 40).ToDictionary(i => $"many/f{i:00}", _ => Fixture.Dir);
        using var big = Fixture.Make(many.ToDictionary(p => p.Key, p => (Fixture.Item)p.Value));
        await SuperExplorerApp.WithAppAsync(fixture.At("Photos"), async app =>
        {
            await Deliver(app, fixture.Path, fixture.At("Gone"), fixture.At("Music"), fixture.At("Music"), "https://example.com");
            var state = await app.WaitUntilStateAsync("one new tab", s => s.Window.Tabs.Count == 2);
            Assert.Equal(fixture.At("Music"), Active(state.Window).Path);

            var folders = Enumerable.Range(0, 40).Select(i => big.At($"many/f{i:00}")).ToArray();
            await Deliver(app, big.Path, folders);
            state = await app.WaitUntilStateAsync("thirty more tabs", s => s.Window.Tabs.Count == 32);
            Assert.Equal(folders[29], Active(state.Window).Path); // the 30th shows, the rest were left out
            var feature = state.Feature("open-from-outside");
            Assert.True(feature.GetProperty("ready").GetBoolean());
        });
    }

    [Fact]
    public async Task ASecondLaunchHandsItsFolderToTheRunningAppAndEnds()
    {
        using var fixture = Folders();
        await SuperExplorerApp.WithAppAsync(fixture.At("Photos"), async app =>
        {
            var (code, elapsed) = await app.SecondLaunchAsync([fixture.At("Projects")]);
            output.WriteLine($"second launch: exit {code} after {elapsed.TotalMilliseconds:0} ms");
            Assert.Equal(0, code);
            await app.WaitUntilStateAsync("the folder is a tab of the running app", s =>
                s.Windows.Count == 1 && s.Window.Tabs.Count == 2 && Active(s.Window).Path == fixture.At("Projects"));

            var (code2, _) = await app.SecondLaunchAsync(["/select," + fixture.At("Projects/notes.txt"), fixture.At("Gone")]);
            Assert.Equal(0, code2);
            await app.WaitUntilStateAsync("notes.txt", s => s.Window.Tabs.Count == 3 && Active(s.Window).SelectedNames is ["notes.txt"]);

            // nothing to open (a plain double-click on the exe, a missing folder): the running app is left as it is
            var (code3, _) = await app.SecondLaunchAsync([]);
            Assert.Equal(0, code3);
            await app.WaitUntilStateAsync("still three tabs", s => s.Window.Tabs.Count == 3);
        });
    }

    [Fact]
    public async Task TheInstallerAsksTheRunningAppToEndAndWaitsUntilItHas()
    {
        using var fixture = Folders();
        await SuperExplorerApp.WithAppAsync(fixture.At("Photos"), async app =>
        {
            using var running = System.Diagnostics.Process.GetProcessById(app.ProcessId);
            var (code, elapsed) = await app.SecondLaunchAsync(["--quit"], TimeSpan.FromSeconds(30));
            output.WriteLine($"--quit: exit {code} after {elapsed.TotalMilliseconds:0} ms");
            Assert.Equal(0, code);
            Assert.True(running.HasExited, "--quit returned while the app was still running");
            // with nothing running it is a no-op
            var (again, _) = await app.SecondLaunchAsync(["--quit"], TimeSpan.FromSeconds(30));
            Assert.Equal(0, again);
        });
    }

    [Fact]
    public async Task FoldersGivenAtLaunchOpenAfterTheSavedWindowsAreBackAndTheColdStartIsMeasured()
    {
        using var fixture = Folders();
        using var data = Fixture.Make(prefix: "se-userdata");
        var photos = fixture.At("Photos");
        var projects = fixture.At("Projects");

        // a first run leaves a saved window with two tabs
        await SuperExplorerApp.WithAppAsync(photos, async app =>
        {
            await Deliver(app, fixture.Path, fixture.At("Music"));
            await app.WaitUntilStateAsync("two tabs", s => s.Window.Tabs.Count == 2);
        }, userData: data.Path);

        // the next one is started with a folder: the saved tabs come back and the folder is one more
        var clock = Stopwatch.StartNew();
        var app2 = await SuperExplorerApp.LaunchAsync(photos, userData: data.Path, args: [projects]);
        try
        {
            var state = await app2.WaitUntilStateAsync("the saved tabs and the folder", s =>
                s.Window.Tabs.Count == 3 && Active(s.Window).Path == projects && Active(s.Window).LoadState == "loaded");
            output.WriteLine($"launch with a folder, session restored: folder listed after {clock.ElapsedMilliseconds} ms");
            Assert.Equal([photos, fixture.At("Music"), projects], state.Window.Tabs.Select(t => t.Panes[0].Path).ToArray());
        }
        finally { await app2.QuitAsync(); }

        // a cold start with nothing saved: the folder IS the window (no home tab beside it)
        using var fresh = Fixture.Make(prefix: "se-userdata");
        clock.Restart();
        var app3 = await SuperExplorerApp.LaunchAsync(photos, userData: fresh.Path, args: [projects]);
        try
        {
            var ms = clock.ElapsedMilliseconds;
            var state = await app3.StateAsync();
            output.WriteLine($"COLD START: folder listed {ms} ms after the process started (debug build)");
            Assert.Single(state.Window.Tabs);
            Assert.Equal(projects, Active(state.Window).Path);
            Assert.True(ms < 15000, $"{ms} ms");
        }
        finally { await app3.QuitAsync(); }
    }

    [Fact]
    public async Task ACopyThatIsKilledIsReplacedByTheNextLaunchAtOnceTenTimes()
    {
        using var fixture = Folders();
        using var data = Fixture.Make(prefix: "se-userdata");
        using var home = Fixture.MakeHome();
        var app = await SuperExplorerApp.LaunchAsync(fixture.At("Photos"), home.Path, data.Path);
        try
        {
            for (var i = 0; i < 10; i++)
            {
                using (var process = Process.GetProcessById(app.ProcessId)) { process.Kill(); await process.WaitForExitAsync(); }
                await app.QuitAsync(); // lets go of its pipe and slot; the process is gone already
                var clock = Stopwatch.StartNew();
                app = await SuperExplorerApp.LaunchAsync(fixture.At("Photos"), home.Path, data.Path); // the very next launch must become the app
                output.WriteLine($"relaunch {i + 1}: {clock.ElapsedMilliseconds} ms");
            }
        }
        finally { await app.QuitAsync(); }
    }

    [Fact]
    public async Task ALaunchWhileTheOldCopyIsClosingWaitsForThePlaceAndTheFolderOpensExactlyOnce()
    {
        using var fixture = Folders();
        using var data = Fixture.Make(prefix: "se-userdata");
        using var home = Fixture.MakeHome();
        var first = await SuperExplorerApp.LaunchAsync(fixture.At("Photos"), home.Path, data.Path);
        await first.SendAsync("quit"); // the quit is asked for and acknowledged (the copy begins to close), and the next one is started at once with a folder
        var closing = first.QuitAsync();
        SuperExplorerApp second;
        try { second = await SuperExplorerApp.LaunchAsync(fixture.At("Photos"), home.Path, data.Path, args: [fixture.At("Projects")]); }
        finally { await closing; }
        try
        {
            var state = await second.WaitUntilStateAsync("the folder is open", s => s.Window.Tabs.Any(t => t.Panes.Any(p => p.Path == fixture.At("Projects"))));
            await Task.Delay(1500); // a folder that was delivered twice would show as a second tab by now
            state = await second.StateAsync();
            Assert.Equal(1, state.Window.Tabs.Count(t => t.Panes.Any(p => p.Path == fixture.At("Projects"))));
        }
        finally { await second.QuitAsync(); }
    }
}
