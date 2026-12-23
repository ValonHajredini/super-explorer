using SuperExplorer.E2EKit;
using static SuperExplorer.E2E.Tests.SuperDropFixtures;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_44 · Super Drop: the map. Several real app copies find each other through a shared folder that stands in for the network.</summary>
[Collection("SuperDropMap")] // real mouse and windows: the map's classes take turns
public class W44_SuperDropMapTests
{
    [Fact]
    public async Task NobodyWhoNeverOpenedItHasAKeyAListenerOrAnAnnouncement()
    {
        using var network = Network();
        using var files = Fixture.Make();
        await SuperExplorerApp.WithAppsAsync([Computer(network, files, "Lonely")], async group =>
        {
            var app = group[0];
            await app.WaitForElementAsync("sidebar:superdrop"); // the way in is there
            var drop = await app.Drop();
            Assert.False(drop.GetProperty("used").GetBoolean());
            Assert.False(drop.GetProperty("started").GetBoolean());
            Assert.False(drop.GetProperty("advertising").GetBoolean());
            Assert.False(drop.GetProperty("browsing").GetBoolean());
            Assert.False(File.Exists(Path.Combine(app.UserData, "superdrop", "identity.json")));
            Assert.Empty(Directory.GetFiles(network.Path));
        });
    }

    [Fact]
    public async Task OpeningItShowsMeInTheMiddleAndAnEmptyMapSaysSo()
    {
        using var network = Network();
        using var files = Fixture.Make();
        await SuperExplorerApp.WithAppsAsync([Computer(network, files, "Desk")], async group =>
        {
            var app = group[0];
            await app.ClickAsync("sidebar:superdrop");
            await app.WaitUntilStateAsync("the map is open", s => s.Pane.ViewMode == "superdrop");
            await app.WaitForElementAsync("superdrop.me");
            var drop = await app.Drop();
            Assert.True(drop.GetProperty("started").GetBoolean());
            Assert.True(drop.GetProperty("advertising").GetBoolean());
            Assert.Equal("Desk", drop.GetProperty("me").GetProperty("name").GetString());
            var elements = await app.WaitUntilAsync("empty map", e => e.WithId("superdrop.empty") != null);
            Assert.Contains("Looking for computers", elements.WithId("superdrop.empty")!.Name);
            Assert.Contains("Desk", elements.WithId("superdrop.me")!.Name);
            Assert.Contains("Visible to everyone", elements.WithId("superdrop.me.state")!.Name);
            Assert.Single(Directory.GetFiles(network.Path, "*.json")); // announced itself, now that it was opened
            // the address bar names the map, not the folder it was opened from; the status bar says nothing of a folder
            var bar = await app.WaitUntilAsync("crumb", e => e.Any(x => x.Id.StartsWith("crumb:") && x.Name == "Super Drop"));
            Assert.DoesNotContain(bar, x => x.Id.StartsWith("crumb:") && x.Name.StartsWith("se-fixture"));
            Assert.True(string.IsNullOrEmpty(bar.Text("status.volume")), bar.Text("status.volume"));
            Assert.True(string.IsNullOrEmpty(bar.Text("status.item-count")));
            app.Screenshot("w_44-empty");
        });
    }

    [Fact]
    public async Task ComputersFindEachOtherAndALeavingOneGoes()
    {
        using var network = Network();
        using var files = Fixture.Make();
        await using var group = await SuperExplorerApp.LaunchManyAsync(
        [
            Computer(network, files, "Anna-PC", appearance: "light"), Computer(network, files, "Office-PC", appearance: "light"), Computer(network, files, "Dark-PC", appearance: "dark"),
        ]);
        foreach (var app in group.Apps) await app.OpenMap();
        var a = group[0];
        await a.SeesExactly("Dark-PC", "Office-PC");
        var drop = await a.Drop();
        var office = drop.Peer("Office-PC")!.Value;
        var id = office.GetProperty("id").GetString()!;
        Assert.Equal("win", office.GetProperty("os").GetString());
        Assert.Contains("Windows", office.GetProperty("subtitle").GetString());
        Assert.Contains(id[..8].ToUpperInvariant(), office.GetProperty("subtitle").GetString()!.ToUpperInvariant());
        var elements = await a.WaitUntilAsync("both nodes", e => e.WithId("superdrop.peer:" + id) != null);
        Assert.Null(elements.WithId("superdrop.empty"));
        Assert.Contains("Office-PC", elements.WithId("superdrop.peer:" + id)!.Name);
        // nodes do not lie over each other or over me
        var boxes = elements.Where(e => e.Id.StartsWith("superdrop.peer:") || e.Id == "superdrop.me").Select(e => e.Bounds).ToList();
        for (var i = 0; i < boxes.Count; i++)
            for (var j = i + 1; j < boxes.Count; j++)
                Assert.False(boxes[i].IntersectsWith(boxes[j]), $"{i} and {j} overlap: {boxes[i]} {boxes[j]}");
        a.Screenshot("w_44-map");
        await group[2].WaitUntilStateAsync("two tabs", st => st.Window.Tabs.Count == 2);
        await Task.Delay(700); // the tab strip of a window that is not in front draws a moment late
        group[2].Screenshot("w_44-map-dark");
        // a computer that quits leaves the map
        await group[1].QuitAsync();
        await a.SeesExactly("Dark-PC");
    }

    [Fact]
    public async Task AComputerThatOpenedItBeforeComesBackWithoutBeingOpened()
    {
        using var network = Network();
        using var files = Fixture.Make();
        using var userData = Fixture.Make(prefix: "se-userdata");
        string id;
        await using (var first = await SuperExplorerApp.LaunchAsync(files.Path, userData: userData.Path, env: Computer(network, files, "Back").Env))
        {
            await first.OpenMap();
            id = (await first.Drop()).MyId();
        }
        await Task.Delay(1500); // the first copy's single-instance claim is let go a moment after it quit
        await using var second = await SuperExplorerApp.LaunchAsync(files.Path, userData: userData.Path, env: Computer(network, files, "Back").Env);
        var state = await second.WaitUntilStateAsync("started by itself", s => s.Feature("superdrop").GetProperty("started").GetBoolean());
        Assert.Equal(id, state.Feature("superdrop").MyId()); // the same computer: the key was kept
        Assert.False(state.Feature("superdrop").GetProperty("identityCreated").GetBoolean());
    }

    /// <summary>
    /// Right-clicks the node and reads the flyout. Called inside <c>WithInputAsync</c>: when the input is given back the window loses the keyboard and a flyout is dismissed
    /// with it (the sidebar's menu test is made the same way).
    /// </summary>
    private static async Task<IReadOnlyList<UIElement>> Flyout(SuperExplorerApp app, string node, string line)
    {
        for (var attempt = 0; attempt < 3; attempt++)
        {
            await app.RightClickAsync(node); // a busy machine can swallow a click: asked again when nothing opened within 4 s
            for (var i = 0; i < 14; i++)
            {
                await Task.Delay(300);
                var elements = app.Elements();
                if (elements.WithId(line) != null) return elements;
            }
        }
        throw new Xunit.Sdk.XunitException("the menu line " + line + " never showed");
    }

    [Fact]
    public async Task TheNodesRightClickMenuBlocksAndUnblocksAndAWakeLooksAgain()
    {
        using var network = Network();
        using var files = Fixture.Make();
        await using var group = await SuperExplorerApp.LaunchManyAsync([Computer(network, files, "Anna-PC"), Computer(network, files, "Bob-PC")]);
        var (a, b) = (group[0], group[1]);
        await b.OpenMap();
        await a.OpenMap();
        await a.SeesExactly("Bob-PC");
        var bob = (await a.Drop()).Peer("Bob-PC")!.Value.GetProperty("id").GetString()!;

        await a.WithInputAsync(async () =>
        {
            var menu = await Flyout(a, "superdrop.peer:" + bob, "superdrop.menu:move-left");
            Assert.NotNull(menu.WithId("superdrop.menu:block"));
            Assert.Null(menu.WithId("superdrop.menu:stop-trusting")); // not trusted
            await a.ClickAsync("superdrop.menu:block");
        });
        await a.WaitUntilStateAsync("blocked", s => s.Feature("superdrop").Peer("Bob-PC") is { } p && p.GetProperty("blocked").GetBoolean());
        await a.WithInputAsync(async () =>
        {
            await Flyout(a, "superdrop.peer:" + bob, "superdrop.menu:unblock");
            await a.ClickAsync("superdrop.menu:unblock");
        });
        await a.WaitUntilStateAsync("unblocked", s => s.Feature("superdrop").Peer("Bob-PC") is { } p && !p.GetProperty("blocked").GetBoolean());

        // a wake: the networks are read again and the one hook is raised
        var before = (await a.Drop()).GetProperty("visibility").GetProperty("reads").GetInt32();
        await a.SendAsync("superdrop.e2e-wake");
        var after = await a.WaitUntilStateAsync("woke", s => s.Feature("superdrop").GetProperty("wakes").GetInt32() == 1);
        Assert.True(after.Feature("superdrop").GetProperty("visibility").GetProperty("reads").GetInt32() > before);
        Assert.Equal("SuperDropDirectoryTransport", after.Feature("superdrop").GetProperty("transport").GetString()); // under e2e only: a real run says SuperDropDnsSdTransport
    }

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern bool SetWindowPos(nint window, nint after, int x, int y, int width, int height, uint flags);

    [Fact]
    public async Task ASmallWindowWithANoticeKeepsThisPcAndEveryNameInView()
    {
        using var network = Network();
        using var files = Fixture.Make();
        await using var group = await SuperExplorerApp.LaunchManyAsync([Computer(network, files, "Cafe-PC", networkId: "cafe:public"), Computer(network, files, "Other-PC")]);
        var (a, b) = (group[0], group[1]);
        await b.OpenMap();
        await a.OpenMap();
        var handle = (await a.StateAsync()).Window.Handle;
        SetWindowPos((nint)handle, 0, 100, 60, 1000, 520, 0x0004 | 0x0010); // SWP_NOZORDER | SWP_NOACTIVATE
        await a.WaitForElementAsync("superdrop.network-line.everyone"); // the notice is up under the map
        await Task.Delay(800);
        var elements = a.Elements();
        var scroll = elements.WithId("superdrop.map")!.Bounds;
        var notice = elements.First(e => e.Id.StartsWith("superdrop.notice:")).Bounds;
        foreach (var id in new[] { "superdrop.me", "superdrop.me.address" })
        {
            var box = elements.WithId(id)!.Bounds;
            Assert.True(box.Bottom <= notice.Top + 1, $"{id} {box} is under the notice {notice}");
            Assert.True(box.Bottom <= scroll.Bottom + 1 && box.Top >= scroll.Top - 1, $"{id} {box} is outside the map {scroll}");
        }
        a.Screenshot("w_44-small-window");
    }
}
