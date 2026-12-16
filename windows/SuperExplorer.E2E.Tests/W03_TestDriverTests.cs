using System.Diagnostics;
using System.Security.Principal;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_03 · Test driver and E2EKit: tests drive the real app.</summary>
public class W03_TestDriverTests
{
    private static Fixture MakeFolders() => Fixture.Make(new Dictionary<string, Fixture.Item>
    {
        ["Alpha/inner.txt"] = "x",
        ["Beta"] = Fixture.Dir,
        ["a.txt"] = "a",
        ["b.txt"] = "b",
        ["c.txt"] = "c",
    });

    private static Task Selected(SuperExplorerApp app, params string[] names) => app.WaitUntilStateAsync(
        $"[{string.Join(", ", names)}] selected", s => s.Pane.SelectedNames.Order().SequenceEqual(names.Order()));

    [Fact]
    public async Task RealClicksKeysAndTyping()
    {
        using var fixture = MakeFolders();
        string Row(string name) => "entry:" + fixture.At(name);
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WithInputAsync(async () =>
            {
                await app.ClickAsync(Row("a.txt"));
                await Selected(app, "a.txt");
                await app.ClickAsync(Row("c.txt"), modifiers: "ctrl");
                await Selected(app, "a.txt", "c.txt");
                await app.ClickAsync(Row("b.txt"));
                await app.ClickAsync(Row("Alpha"), modifiers: "shift");
                await Selected(app, "Alpha", "Beta", "a.txt", "b.txt");
                app.Screenshot("w_03-selected-by-real-clicks");
                await app.ClickAsync(Row("Beta"));
                await app.KeyAsync("down");
                await Selected(app, "a.txt");
                await app.KeyAsync("shift+down");
                await Selected(app, "a.txt", "b.txt");

                await app.TypeAsync("Zq7é"); // (no space: the list takes it to toggle the selection)
                await app.WaitUntilStateAsync("the typed text", s => s.Input.Typed == "Zq7é");

                await app.RightClickAsync(Row("c.txt"));
                await app.WaitUntilStateAsync("the right button", s => s.Input.Pressed is { Right: true });
            });

            await app.DoubleClickAsync(Row("Alpha"));
            await app.WaitUntilStateAsync("Alpha", s => s.Pane.Path == fixture.At("Alpha") && s.Pane.LoadState == "loaded");
            await app.ClickAsync(Row("Alpha/inner.txt"));
            await app.KeyAsync("enter");
            var state = await app.WaitUntilStateAsync("inner.txt opened", s => s.App.Opened.Contains(fixture.At("Alpha/inner.txt")));
            Assert.Equal(1, state.Feature("status-bar").GetProperty("items").GetInt32());
        });
    }

    [Fact]
    public async Task ADragPressesMovesAndReleases()
    {
        using var fixture = MakeFolders();
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            var row = (await app.WaitForElementAsync("entry:" + fixture.At("a.txt"))).Bounds;
            double x = row.X + 60, fromY = row.Y + row.Height / 2, toY = fromY + 80;
            await app.DragAsync(x, fromY, x + 120, toY);
            var input = (await app.WaitUntilStateAsync("the release", s => s.Input.Released != null)).Input;
            Assert.True(input.DragMoves >= 3, $"moves while pressed: {input.DragMoves}");
            Assert.True(input.Released!.X > input.Pressed!.X + 50, "released to the right of the press");
            Assert.True(input.Released.Y > input.Pressed.Y + 40, "released below the press");
        });
    }

    [Fact]
    public async Task MenuLinesAndCommandsRunThroughTheDriver()
    {
        using var fixture = MakeFolders();
        fixture.Hide("c.txt");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            var open = await app.MenuAsync(["File", "Open"], perform: false);
            Assert.True(open is { Found: true, Enabled: false, Performed: false, Key: "Enter" }, open.ToString());

            var hidden = await app.MenuAsync(["View", "Hidden items"]);
            Assert.True(hidden is { Found: true, Performed: true, Key: "Ctrl+H" }, hidden.ToString());
            await app.WaitUntilStateAsync("the hidden file", s => s.Pane.VisibleNames!.Contains("c.txt"));
            Assert.True((await app.MenuAsync(["View", "Hidden items"], perform: false)).Checked);
            Assert.False((await app.MenuAsync(["View", "No such line"])).Found);

            Assert.False(await app.CommandAsync("file.open"), "nothing is selected");
            Assert.False(await app.CommandAsync("no.such.command"));
            Assert.True(await app.CommandAsync("view.toggle-hidden"));
            await app.WaitUntilStateAsync("hidden again", s => !s.Pane.VisibleNames!.Contains("c.txt"));

            var unknown = await Assert.ThrowsAsync<E2EException>(() => app.SendAsync("nonsense"));
            Assert.Contains("unknown command", unknown.Message);
        });
    }

    [Fact]
    public async Task EveryControlAndRowHasAnAutomationId()
    {
        using var fixture = MakeFolders();
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WithInputAsync(async () =>
            {
                await app.ClickAsync("menu.view"); // an open menu's lines are part of the window too
                var elements = await app.WaitUntilAsync("the menu's lines", e => e.WithId("command:view.refresh") != null);
                string[] interactive = ["Button", "CheckBox", "ComboBox", "Edit", "Hyperlink", "ListItem", "MenuItem", "RadioButton", "List"];
                var nameless = elements.Where(e => e.Id.Length == 0 && interactive.Contains(e.ControlType)).ToList();
                Assert.True(nameless.Count == 0, "no automation id: " + string.Join("; ", nameless.Select(e => $"{e.ControlType} \"{e.Name}\"")));
                Assert.All(["menubar", "sidebar", "list", "status.item-count"], id => Assert.NotNull(elements.WithId(id)));
                Assert.Contains("entry:" + fixture.At("a.txt"), elements.IdsWithPrefix("entry:"));
                await app.KeyAsync("escape");
            });
        });
    }

    [Fact]
    public async Task ThePipeIsTheCurrentUsersOnly()
    {
        using var fixture = Fixture.Make();
        await SuperExplorerApp.WithAppAsync(fixture.Path, app =>
        {
            var me = WindowsIdentity.GetCurrent().User!.Value;
            var network = new SecurityIdentifier(WellKnownSidType.NetworkSid, null).Value;
            var rules = app.PipeAccessList();
            Assert.Equal([me], rules.Where(r => r.Allowed).Select(r => r.Sid).Distinct());
            Assert.Contains(new PipeRule(network, false), rules);
            return Task.CompletedTask;
        });
    }

    [Fact]
    public async Task TestModeHasAPrivateClipboardAndRecycleBin()
    {
        using var fixture = MakeFolders();
        using var userData = Fixture.Make(prefix: "se-userdata");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            var state = await app.StateAsync();
            Assert.Equal(userData.Path, state.App.UserData);
            Assert.Equal(userData.At("RecycleBin"), state.App.RecycleBin);
            Assert.Equal(userData.At("clipboard.json"), state.App.ClipboardFile);
            Assert.Null(state.App.Clipboard); // whatever the developer has copied is not there
            userData.Write("clipboard.json", System.Text.Json.JsonSerializer.Serialize(new { paths = new[] { fixture.At("a.txt") }, cut = true }));
            state = await app.StateAsync();
            Assert.Equal([fixture.At("a.txt")], state.App.Clipboard!.Paths);
            Assert.True(state.App.Clipboard.Cut);
        }, userData: userData.Path);
    }

    [Fact]
    public async Task TheAppLeavesWhenTheTestProcessIsGone()
    {
        using var fixture = Fixture.Make();
        // a stand-in for the test process: one this test starts and ends itself
        var start = new ProcessStartInfo("ping", "-n 120 127.0.0.1") { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true };
        using var parent = Process.Start(start)!;
        try
        {
            await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
            {
                Assert.False(app.HasExited);
                parent.Kill();
                Assert.True(await app.WaitForExitAsync(TimeSpan.FromSeconds(10)), "the app is still running");
            }, env: new Dictionary<string, string> { ["SE_E2E_PARENT_PID"] = parent.Id.ToString() });
        }
        finally
        {
            if (!parent.HasExited) parent.Kill();
        }
    }

    [Fact]
    public async Task OnlySoManyTestAppsRunAtOnce()
    {
        using var folder = Fixture.Make(prefix: "se-slots");
        var first = await SlotLock.AcquireAsync(slots: 2, folder: folder.Path);
        using var second = await SlotLock.AcquireAsync(slots: 2, folder: folder.Path);
        Assert.NotEqual(first.Slot, second.Slot);
        await Assert.ThrowsAsync<E2EException>(() => SlotLock.AcquireAsync(slots: 2, wait: TimeSpan.FromMilliseconds(500), folder: folder.Path));
        first.Dispose();
        using var third = await SlotLock.AcquireAsync(slots: 2, wait: TimeSpan.FromSeconds(5), folder: folder.Path);
        Assert.Equal(first.Slot, third.Slot);
    }
}
