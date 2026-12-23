using System.Text.Json;
using SuperExplorer.E2EKit;
using static SuperExplorer.E2E.Tests.SuperDropFixtures;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_52 · who can see this PC, per network, and where received files go.</summary>
[Collection("SuperDropMap")] // real mouse and windows: the map's classes take turns
public class W52_SuperDropVisibilityTests
{
    [Fact]
    public async Task OnlyTrustedAndNobodyHideThisPcFromOthersAndEveryoneShowsItAgain()
    {
        using var network = Network();
        using var files = Fixture.Make();
        using var dataA = Fixture.Make(prefix: "se-userdata");
        using var dataB = Fixture.Make(prefix: "se-userdata");
        using var dataC = Fixture.Make(prefix: "se-userdata");
        var idA = await SuperDropTrusted.MakeIdentity(network, files, "Anna-PC", dataA.Path);
        var idB = await SuperDropTrusted.MakeIdentity(network, files, "Bob-PC", dataB.Path);
        SuperDropTrusted.Trust(dataA.Path, (idB, "Bob-PC"));
        SuperDropTrusted.Trust(dataB.Path, (idA, "Anna-PC"));
        await using var group = await SuperExplorerApp.LaunchManyAsync(
        [
            Computer(network, files, "Anna-PC", userData: dataA.Path), Computer(network, files, "Bob-PC", userData: dataB.Path), Computer(network, files, "Carl-PC", userData: dataC.Path),
        ]);
        var (a, b, c) = (group[0], group[1], group[2]);
        await c.OpenMap();
        await a.SeesExactly("Bob-PC", "Carl-PC");
        Assert.True((await a.Drop()).Peer("Bob-PC")!.Value.GetProperty("trusted").GetBoolean());

        await a.CommandAsync("superdrop.visibility.trusted");
        await a.WaitUntilStateAsync("only trusted", s => s.Feature("superdrop").GetProperty("visibility").GetProperty("mode").GetString() == "trusted");
        await c.SeesExactly("Bob-PC");                 // the stranger no longer sees Anna
        await b.SeesExactly("Anna-PC", "Carl-PC");     // the one who trusts her still does, under the name it stored
        Assert.Contains("Only computers you trust", (await a.WaitUntilAsync("my line", e => e.WithId("superdrop.me.state") != null)).Text("superdrop.me.state"));
        a.Screenshot("w_52-trusted-only");

        await a.CommandAsync("superdrop.visibility.nobody");
        // Bob trusts Anna, so she stays on his map, grey, with "Last seen" (§17.4); a stranger would be gone
        await b.WaitUntilStateAsync("Anna is grey", s => s.Feature("superdrop").Peer("Anna-PC") is { } p && p.GetProperty("offline").GetBoolean());
        await c.SeesExactly("Bob-PC"); // a stranger's map has no grey Anna
        Assert.Contains("Last seen", (await b.Drop()).Peer("Anna-PC")!.Value.GetProperty("lastSeen").GetString());
        b.Screenshot("w_52-trusted-away");
        Assert.False((await a.Drop()).GetProperty("advertising").GetBoolean());
        Assert.Equal(2, (await a.Drop()).GetProperty("peers").GetArrayLength()); // it still looks around

        await a.CommandAsync("superdrop.visibility.everyone");
        await c.SeesExactly("Anna-PC", "Bob-PC");
    }

    [Fact]
    public async Task APublicNetworkHidesThisPcUntilThePersonChoosesAndTheChoiceIsKept()
    {
        using var network = Network();
        using var files = Fixture.Make();
        using var dataA = Fixture.Make(prefix: "se-userdata");
        await using var group = await SuperExplorerApp.LaunchManyAsync(
        [
            Computer(network, files, "Cafe-PC", networkId: "cafe:public", userData: dataA.Path, appearance: "dark"), Computer(network, files, "Other-PC"),
        ]);
        var (a, b) = (group[0], group[1]);
        await b.OpenMap();
        await a.OpenMap();
        var drop = await a.Drop();
        Assert.Equal("nobody", drop.GetProperty("visibility").GetProperty("mode").GetString());
        Assert.True(drop.GetProperty("visibility").GetProperty("hiddenByPublic").GetBoolean());
        var elements = await a.WaitUntilAsync("the question", e => e.WithId("superdrop.network-line.everyone") != null);
        Assert.Contains("Public in Windows", elements.Text("superdrop.notice:superdrop.network-line") ?? elements.WithId("superdrop.notice:superdrop.network-line")?.Name ?? "");
        Assert.Contains("hidden", elements.WithId("superdrop.me.state")!.Name, StringComparison.OrdinalIgnoreCase);
        Assert.Empty((await b.Drop()).GetProperty("peers").EnumerateArray()); // nobody announced
        a.Screenshot("w_52-public-network");

        await a.ClickAsync("superdrop.network-line.everyone");
        await a.WaitUntilStateAsync("chose everyone", s => s.Feature("superdrop").GetProperty("visibility").GetProperty("mode").GetString() == "everyone");
        await b.SeesExactly("Cafe-PC");
        Assert.Null((await a.WaitUntilAsync("question gone", e => e.WithId("superdrop.network-line.everyone") == null)).WithId("superdrop.network-line.everyone"));
        var settings = Path.Combine(dataA.Path, "settings", "superdrop-visibility.json");
        Assert.True(File.Exists(settings)); // remembered for this network
    }

    [Fact]
    public async Task ANetworkNobodyHasSeenAsksOnceWithThreeChoices()
    {
        using var network = Network();
        using var files = Fixture.Make();
        using var data = Fixture.Make(prefix: "se-userdata");
        Directory.CreateDirectory(Path.Combine(data.Path, "superdrop"));
        File.WriteAllText(Path.Combine(data.Path, "superdrop", "e2e-network-id"), "");
        await using var group = await SuperExplorerApp.LaunchManyAsync([Computer(network, files, "New-PC", userData: data.Path)]);
        var a = group[0];
        await a.OpenMap();
        var drop = await a.Drop();
        Assert.Equal("nobody", drop.GetProperty("visibility").GetProperty("mode").GetString()); // hidden until the person says
        var elements = await a.WaitUntilAsync("the question", e => e.WithId("superdrop.network-line.trusted") != null);
        Assert.NotNull(elements.WithId("superdrop.network-line.nobody"));
        a.Screenshot("w_52-new-network");
        await a.ClickAsync("superdrop.network-line.trusted");
        await a.WaitUntilStateAsync("chose trusted", s => s.Feature("superdrop").GetProperty("visibility").GetProperty("mode").GetString() == "trusted");
        Assert.Null((await a.WaitUntilAsync("question gone", e => e.WithId("superdrop.network-line.trusted") == null)).WithId("superdrop.network-line.trusted"));
    }

    [Fact]
    public async Task ReceivedFilesGoToTheChosenFolderAndFallBackToDownloadsWhenItIsGone()
    {
        using var network = Network();
        using var files = Fixture.Make();
        using var chosen = Fixture.Make(new Dictionary<string, Fixture.Item> { ["keep.txt"] = "x" });
        await SuperExplorerApp.WithAppsAsync([Computer(network, files, "Desk")], async group =>
        {
            var app = group[0];
            await app.OpenMap();
            Assert.EndsWith("Downloads", (await app.Drop()).GetProperty("receiveFolder").GetProperty("folder").GetString());
            await app.CommandAsync("superdrop.settings");
            var state = await app.WaitUntilStateAsync("Settings is open", s => s.Feature("settings").GetProperty("windowHandle").GetInt64() != 0);
            app.UseWindowHandle(state.Feature("settings").GetProperty("windowHandle").GetInt64());
            await app.WaitForElementAsync("settings.superdrop.receive-choose");
            File.WriteAllText(Path.Combine(app.UserData, "e2e-superdrop-receive-pick.json"), JsonSerializer.Serialize(new { path = chosen.Path }));
            await app.ClickAsync("settings.superdrop.receive-choose");
            await app.WaitUntilStateAsync("chosen", s => s.Feature("superdrop").GetProperty("receiveFolder").GetProperty("folder").GetString() == chosen.Path);
            app.Screenshot("w_52-settings");
            Directory.Delete(chosen.Path, true);
            await app.CommandAsync("superdrop.e2e-network-refresh");
            var fell = await app.WaitUntilStateAsync("fallback", s => s.Feature("superdrop").GetProperty("receiveFolder").GetProperty("folder").GetString()!.EndsWith("Downloads"));
            Assert.NotNull(fell.Feature("superdrop").GetProperty("receiveFolder").GetProperty("notice").GetString());
        });
    }

    [Fact]
    public async Task TheListenerMovesToTheDefaultPortWhenThisPcStopsBeingHidden()
    {
        using var network = Network();
        using var files = Fixture.Make();
        var probe = new System.Net.Sockets.TcpListener(System.Net.IPAddress.Loopback, 0);
        probe.Start();
        var wanted = ((System.Net.IPEndPoint)probe.LocalEndpoint).Port;
        probe.Stop(); // free, and the one this run calls "the default"
        await SuperExplorerApp.WithAppsAsync([Computer(network, files, "Cafe-PC", networkId: "cafe:public", more: new Dictionary<string, string> { ["SE_SUPERDROP_DEFAULT_PORT"] = wanted.ToString() })], async group =>
        {
            var app = group[0];
            await app.OpenMap();
            await app.WaitUntilStateAsync("listening", s => s.Feature("superdrop").GetProperty("listening").GetBoolean());
            var hidden = (await app.Drop()).GetProperty("port").GetInt32();
            Assert.NotEqual(wanted, hidden); // Nobody: any port
            await app.ClickAsync("superdrop.network-line.everyone");
            var moved = await app.WaitUntilStateAsync("on the default port", s => s.Feature("superdrop").GetProperty("port").GetInt32() == wanted);
            Assert.True(moved.Feature("superdrop").GetProperty("advertising").GetBoolean());
            Assert.Contains(":" + wanted, moved.Feature("superdrop").GetProperty("me").GetProperty("address").GetString()); // the address line says the new port
        });
    }

    [Fact]
    public async Task ASlowLookAtTheNetworksNeverStopsTheWindow()
    {
        using var network = Network();
        using var files = Fixture.Make();
        // every read of the connections takes 3 s (what a slow gateway look-up does): the window keeps answering, and this PC waits as "hidden, no question" until the first read is in
        await SuperExplorerApp.WithAppsAsync([Computer(network, files, "Slow-PC", more: new Dictionary<string, string> { ["SE_SUPERDROP_NETWORK_DELAY_MS"] = "3000" })], async group =>
        {
            var app = group[0];
            await app.OpenMap();
            var early = (await app.Drop());
            var seen = app.LogLines().Count; // opening the map (building its views) is not what is looked at: the reads that follow are
            Assert.False(early.GetProperty("listening").GetBoolean()); // the first read is not in: nothing listens, nothing is announced
            Assert.False(early.GetProperty("advertising").GetBoolean());
            Assert.True(early.GetProperty("visibility").GetProperty("pending").GetBoolean()); // hidden, and no question yet
            Assert.Equal(System.Text.Json.JsonValueKind.Null, early.GetProperty("visibility").GetProperty("question").ValueKind);
            await app.WaitUntilStateAsync("listening after the first read", s => s.Feature("superdrop").GetProperty("listening").GetBoolean());
            await Task.Delay(8000); // two more reads (one every three ticks) go by
            var stalls = app.LogLines().Skip(seen).Where(l => l.StartsWith("stall ", StringComparison.Ordinal)).Select(l => int.Parse(l[6..], System.Globalization.CultureInfo.InvariantCulture)).DefaultIfEmpty(0).Max();
            Assert.True(stalls < 100, $"the UI thread stood still for {stalls} ms.{app.LogTail(30)}");
            Assert.True((await app.Drop()).GetProperty("visibility").GetProperty("reads").GetInt32() >= 2);
        });
    }
}
