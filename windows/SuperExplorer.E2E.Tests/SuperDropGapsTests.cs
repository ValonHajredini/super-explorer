using System.Text.Json;
using SuperExplorer.E2EKit;
using static SuperExplorer.E2E.Tests.SuperDropFixtures;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// What the first reading of the Super Drop tests found missing (2026-12-23): each test is named for its task. Real copies of the app over real TLS on loopback; the shared folder stands in for the network.
/// </summary>
public class SuperDropGapsTests
{
    private static JsonElement Notes(AppState s) => s.Feature("superdrop");

    private static async Task Trust(W45_SuperDropSendTests.Pair pair)
    {
        await pair.Sender.InvokeAsync("superdrop.peer:" + pair.ReceiverId);
        await pair.Sender.CommandAsync("superdrop.trust");
        await pair.Receiver.WaitUntilAsync("the request", e => e.WithId("superdrop.pair-request.map.match") != null, TimeSpan.FromSeconds(20));
        await pair.Sender.WaitUntilAsync("the code", e => e.WithId("superdrop.pair-match:" + pair.ReceiverId) != null, TimeSpan.FromSeconds(20));
        await pair.Sender.InvokeAsync("superdrop.pair-match:" + pair.ReceiverId);
        await pair.Receiver.InvokeAsync("superdrop.pair-request.map.match");
        await pair.Sender.WaitUntilStateAsync("trusted", s => Notes(s).GetProperty("trust").GetProperty("trusted").GetArrayLength() == 1, TimeSpan.FromSeconds(30));
        await pair.Receiver.WaitUntilStateAsync("trusted", s => Notes(s).GetProperty("trust").GetProperty("trusted").GetArrayLength() == 1, TimeSpan.FromSeconds(30));
    }

    /// <summary>Settings ▸ Super Drop ▸ the trusted list's "Accept without asking" box for this computer.</summary>
    private static async Task SetAcceptWithoutAsking(SuperExplorerApp app, string id)
    {
        var main = (await app.StateAsync()).Window;
        await app.CommandAsync("superdrop.settings");
        var state = await app.WaitUntilStateAsync("Settings is open", s => s.Feature("settings").GetProperty("windowHandle").GetInt64() != 0);
        app.UseWindowHandle(state.Feature("settings").GetProperty("windowHandle").GetInt64());
        try
        {
            await app.WaitForElementAsync("settings.superdrop.accept-without-asking:" + id);
            await app.InvokeAsync("settings.superdrop.accept-without-asking:" + id);
        }
        finally { app.UseWindow(main); }
    }

    private static void Step(string what) => File.AppendAllText(Path.Combine(Path.GetTempPath(), "gaps-steps.log"), DateTime.Now.ToString("HH:mm:ss") + " " + what + "\n");

    private static JsonElement Drop(AppState s) => s.Feature("superdrop");

    private static bool AnyCard(SuperExplorerApp app) => app.Elements().Any(e => e.Id?.StartsWith("superdrop.question.map") == true);

    private static async Task SelectInFiles(SuperExplorerApp app, string path)
    {
        await app.ClickAsync("tab:0");
        await app.WaitForElementAsync("entry:" + path);
        await app.SelectAsync("entry:" + path);
        await app.WaitUntilStateAsync("selected", s => s.Pane.SelectedNames.SequenceEqual([Path.GetFileName(path)]));
    }

    private static JsonElement? TrustOf(AppState s, string id) =>
        Drop(s).GetProperty("trust").GetProperty("trusted").EnumerateArray().Cast<JsonElement?>().FirstOrDefault(t => t!.Value.GetProperty("id").GetString() == id);

    // ---- w_52: Accept without asking

    [Fact]
    public async Task W52_AcceptWithoutAskingLandsTheFileWithNoCardAndStoppingTrustEndsIt()
    {
        await using var pair = await W45_SuperDropSendTests.Pair.StartAsync();
        var (anna, office, annaId, officeId) = (pair.Sender, pair.Receiver, pair.SenderId, pair.ReceiverId);
        var downloads = pair.Downloads;

        // Anna and Office trust each other through the real pairing
        await anna.InvokeAsync("superdrop.peer:" + officeId);
        await anna.CommandAsync("superdrop.trust");
        await office.WaitUntilAsync("the request", e => e.WithId("superdrop.pair-request.map.match") != null, TimeSpan.FromSeconds(20));
        await anna.WaitUntilAsync("the code", e => e.WithId("superdrop.pair-match:" + officeId) != null, TimeSpan.FromSeconds(20));
        await anna.InvokeAsync("superdrop.pair-match:" + officeId);
        await office.InvokeAsync("superdrop.pair-request.map.match");
        await office.WaitUntilStateAsync("trusted", s => TrustOf(s, annaId) is not null, TimeSpan.FromSeconds(30));
        await anna.WaitUntilStateAsync("trusted", s => TrustOf(s, officeId) is not null, TimeSpan.FromSeconds(30));

        // Settings ▸ Super Drop: "Accept without asking" for Anna
        var main = (await office.StateAsync()).Window;
        await office.CommandAsync("superdrop.settings");
        var settings = await office.WaitUntilStateAsync("Settings is open", s => s.Feature("settings").GetProperty("windowHandle").GetInt64() != 0);
        office.UseWindowHandle(settings.Feature("settings").GetProperty("windowHandle").GetInt64());
        await office.WaitForElementAsync("settings.superdrop.accept-without-asking:" + annaId);
        await office.InvokeAsync("settings.superdrop.accept-without-asking:" + annaId);
        office.UseWindow(main);
        await office.WaitUntilStateAsync("switch is on", s => TrustOf(s, annaId)!.Value.GetProperty("acceptWithoutAsking").GetBoolean());

        // the trusted computer's file lands with no card, and the person is told (the notice that replaces the question)
        pair.SenderFiles.Write("Auto.txt", "no card please");
        await pair.SendAsync(pair.SenderFiles.At("Auto.txt"));
        await office.WaitUntilStateAsync("saved with no card", s => Drop(s).GetProperty("incoming").EnumerateArray().Any(i => i.GetProperty("state").GetString() == "saved"), TimeSpan.FromSeconds(30));
        Assert.Equal("no card please", File.ReadAllText(Path.Combine(downloads, "Auto.txt")));
        Assert.False(AnyCard(office));
        var told = await office.WaitUntilStateAsync("the notice", s => Drop(s).GetProperty("notifications").GetProperty("delivered").EnumerateArray()
            .Any(d => d.GetProperty("category").GetString() == "superdrop.receiving"), TimeSpan.FromSeconds(10));
        Assert.Contains(Drop(told).GetProperty("notifications").GetProperty("delivered").EnumerateArray(), d => d.GetProperty("title").GetString()!.Contains("Auto.txt") && d.GetProperty("title").GetString()!.Contains("Anna-PC"));
        Assert.True(Drop(told).GetProperty("incoming").EnumerateArray().Last().GetProperty("acceptedWithoutAsking").GetBoolean());

        // stopping trust ends it: Anna's next file asks
        await office.InvokeAsync("superdrop.peer:" + annaId);
        await office.CommandAsync("superdrop.map.stop-trusting");
        await office.WaitUntilStateAsync("not trusted", s => TrustOf(s, annaId) is null);
        pair.SenderFiles.Write("Again.txt", "now ask");
        await pair.SendAsync(pair.SenderFiles.At("Again.txt"));
        await office.WaitForElementAsync("superdrop.question.map.accept", TimeSpan.FromSeconds(20));
        Assert.False(File.Exists(Path.Combine(downloads, "Again.txt")));
    }

    [Fact]
    public async Task W52_AComputerWithTheTrustedNameButAnotherKeyStillAsks()
    {
        using var network = Network();
        using var filesA = Fixture.Make();
        using var filesO = Fixture.Make();
        using var filesC = Fixture.Make();
        using var dataA = Fixture.Make();
        using var dataO = Fixture.Make();
        // the real Anna's key is made once; Office trusts her key, with the switch on
        var annaId = await SuperDropTrusted.MakeIdentity(network, filesA, "Anna-PC", dataA.Path);
        Directory.CreateDirectory(Path.Combine(dataO.Path, "settings"));
        File.WriteAllText(Path.Combine(dataO.Path, "settings", "superdrop-trust.json"),
            "{\"trusted\":[{\"id\":\"" + annaId + "\",\"name\":\"Anna-PC\",\"since\":1700000000,\"acceptWithoutAsking\":true}],\"blocked\":[]}");
        var strangerEnv = new Dictionary<string, string> { ["SE_SUPERDROP_HARDWARE_ID"] = "hw-impostor" };
        await using var group = await SuperExplorerApp.LaunchManyAsync([Computer(network, filesC, "Anna-PC", more: strangerEnv), Computer(network, filesO, "Office-PC", userData: dataO.Path)]);
        var (stranger, office) = (group[0], group[1]);
        foreach (var app in group.Apps) await app.OpenMap();
        await stranger.SeesExactly("Office-PC");
        var officeId = (await office.Drop()).MyId();
        filesC.Write("Fake.txt", "i am not anna");
        File.WriteAllText(Path.Combine(stranger.UserData, "e2e-superdrop-pick.json"), JsonSerializer.Serialize(new { paths = new[] { filesC.At("Fake.txt") } }));
        await stranger.InvokeAsync("superdrop.peer:" + officeId);
        await stranger.CommandAsync("superdrop.send-files");
        await office.WaitForElementAsync("superdrop.question.map.accept", TimeSpan.FromSeconds(30));
        Assert.False(File.Exists(Path.Combine(office.Home, "Downloads", "Fake.txt")));
    }

    // ---- w_47: speed, time left and the current file on the row

    [Fact]
    public async Task W47_TheTransferRowShowsSpeedTimeLeftAndTheCurrentFileWhileItRuns()
    {
        await using var pair = await W45_SuperDropSendTests.Pair.StartAsync();
        var big = pair.SenderFiles.At("Big.bin");
        using (var f = new FileStream(big, FileMode.Create)) { var chunk = new byte[1 << 20]; new Random(5).NextBytes(chunk); for (var i = 0; i < 600; i++) f.Write(chunk); }
        await pair.SendAsync(big);
        await pair.Receiver.WaitForElementAsync("superdrop.question.map.accept", TimeSpan.FromSeconds(20));
        await pair.Receiver.InvokeAsync("superdrop.question.map.accept");
        foreach (var app in new[] { pair.Sender, pair.Receiver })
        {
            var state = await app.WaitUntilStateAsync("speed, time left and the file", s => s.Feature("transfers").GetProperty("external").EnumerateArray().Any(e =>
                e.GetProperty("line").GetString()!.Contains("/s") && e.GetProperty("line").GetString()!.Contains("left") && e.GetProperty("current").GetString()!.Contains("Big.bin")),
                TimeSpan.FromSeconds(60));
            var row = state.Feature("transfers").GetProperty("external").EnumerateArray().First(e => e.GetProperty("line").GetString()!.Contains("/s"));
            Assert.Contains(" of ", row.GetProperty("line").GetString());
            Assert.True(row.GetProperty("cancellable").GetBoolean());
        }
        await pair.Sender.InvokeAsync("superdrop.cancel:" + pair.ReceiverId);
        await pair.Receiver.WaitUntilStateAsync("ended", s => Drop(s).GetProperty("incoming").EnumerateArray().All(i => i.GetProperty("state").GetString() != "receiving"), TimeSpan.FromSeconds(30));
    }

    // ---- w_50: the check after pairing, gone after Stop trusting

    [Fact]
    public async Task W50_TheGreenCheckShowsOnBothSidesAfterPairingAndGoesAfterStopTrusting()
    {
        await using var pair = await W45_SuperDropSendTests.Pair.StartAsync();
        Assert.DoesNotContain("trusted", (await pair.Sender.WaitUntilAsync("node", e => e.WithId("superdrop.peer:" + pair.ReceiverId) != null)).WithId("superdrop.peer:" + pair.ReceiverId)!.Name);
        await pair.Sender.InvokeAsync("superdrop.peer:" + pair.ReceiverId);
        await pair.Sender.CommandAsync("superdrop.trust");
        await pair.Receiver.WaitUntilAsync("the request", e => e.WithId("superdrop.pair-request.map.match") != null, TimeSpan.FromSeconds(20));
        await pair.Sender.WaitUntilAsync("the code", e => e.WithId("superdrop.pair-match:" + pair.ReceiverId) != null, TimeSpan.FromSeconds(20));
        await pair.Sender.InvokeAsync("superdrop.pair-match:" + pair.ReceiverId);
        await pair.Receiver.InvokeAsync("superdrop.pair-request.map.match");
        await pair.Sender.WaitUntilAsync("a check on the sender", e => e.WithId("superdrop.peer:" + pair.ReceiverId)?.Name.Contains("trusted") == true, TimeSpan.FromSeconds(30));
        await pair.Receiver.WaitUntilAsync("a check on the receiver", e => e.WithId("superdrop.peer:" + pair.SenderId)?.Name.Contains("trusted") == true, TimeSpan.FromSeconds(30));
        pair.Receiver.Screenshot("w_50-check");
        await pair.Receiver.InvokeAsync("superdrop.peer:" + pair.SenderId);
        await pair.Receiver.CommandAsync("superdrop.map.stop-trusting");
        await pair.Receiver.WaitUntilAsync("the check is gone", e => e.WithId("superdrop.peer:" + pair.SenderId)?.Name.Contains("trusted") == false, TimeSpan.FromSeconds(20));
    }

    // ---- w_55: needs an update

    [Fact]
    public async Task W55_AComputerOfAnotherProtocolSaysNeedsAnUpdateAndSendingIsOff()
    {
        await using var pair = await W45_SuperDropSendTests.Pair.StartAsync(receiverEnv: new Dictionary<string, string> { ["SE_SUPERDROP_PROTOCOLS"] = "2" });
        var state = await pair.Sender.WaitUntilStateAsync("incompatible", s => Drop(s).Peer("Office-PC") is { } p && p.GetProperty("incompatible").ValueKind == JsonValueKind.String, TimeSpan.FromSeconds(20));
        var peer = Drop(state).Peer("Office-PC")!.Value;
        Assert.False(peer.GetProperty("canSend").GetBoolean());
        var node = (await pair.Sender.WaitUntilAsync("the node", e => e.WithId("superdrop.peer:" + pair.ReceiverId) != null)).WithId("superdrop.peer:" + pair.ReceiverId)!;
        Assert.Matches("(?i)update|newer", node.Name + peer.GetProperty("incompatible").GetString());
        await pair.Sender.WaitForElementAsync("superdrop.offline-reason:" + pair.ReceiverId);
        pair.Sender.Screenshot("w_55-needs-update");
        pair.SenderFiles.Write("No.txt", "x");
        await pair.SendAsync(pair.SenderFiles.At("No.txt"));
        await Task.Delay(1500);
        Assert.Empty(Drop(await pair.Sender.StateAsync()).GetProperty("outgoing").EnumerateArray());
        Assert.False(AnyCard(pair.Receiver));
    }

    // ---- w_46: Show on an arrival

    [Fact]
    public async Task W46_ShowOnAnArrivalOpensTheFolderWithTheFileSelected()
    {
        await using var pair = await W45_SuperDropSendTests.Pair.StartAsync();
        await pair.Receiver.SendAsync("superdrop.test.app-inactive"); // nobody sees it arrive: the second notification is for that person
        pair.SenderFiles.Write("Arrived.txt", "here");
        await pair.SendAsync(pair.SenderFiles.At("Arrived.txt"));
        await pair.Receiver.WaitForElementAsync("superdrop.question.map.accept", TimeSpan.FromSeconds(20));
        await pair.Receiver.InvokeAsync("superdrop.question.map.accept");
        var state = await pair.Receiver.WaitUntilStateAsync("an arrival toast", s => Drop(s).GetProperty("notifications").GetProperty("delivered").EnumerateArray()
            .Any(d => d.GetProperty("category").GetString() == "superdrop.received" && d.GetProperty("actions").EnumerateArray().Any(a => a.GetString() == "Show")), TimeSpan.FromSeconds(30));
        Assert.NotNull(state);
        await pair.Receiver.SendAsync("superdrop.test.notification.show");
        await pair.Receiver.WaitUntilStateAsync("the folder is shown with the file selected", s => s.Pane.Path.TrimEnd('\\') == pair.Downloads.TrimEnd('\\') && s.Pane.SelectedNames.SequenceEqual(["Arrived.txt"]), TimeSpan.FromSeconds(30));
    }

    // ---- w_54: blocked refused, the Drop Stack's Send, the palette line

    [Fact]
    public async Task W54_ABlockedComputerCannotBeSentToAndTheDropStackAndThePaletteLineSendACopy()
    {
        await using var pair = await W45_SuperDropSendTests.Pair.StartAsync();
        pair.SenderFiles.Write("Stacked.txt", "from the stack");
        pair.SenderFiles.Write("Palette.txt", "from the palette");

        // blocked: no send, the reason is on the node (the drop's cursor asks the same CanSend)
        await pair.Sender.InvokeAsync("superdrop.peer:" + pair.ReceiverId);
        await pair.Sender.CommandAsync("superdrop.map.block");
        var blocked = await pair.Sender.WaitUntilStateAsync("blocked", s => Drop(s).Peer("Office-PC") is { } p && p.GetProperty("blocked").GetBoolean());
        Assert.False(Drop(blocked).Peer("Office-PC")!.Value.GetProperty("canSend").GetBoolean());
        await SelectInFiles(pair.Sender, pair.SenderFiles.At("Stacked.txt"));
        await pair.Sender.CommandAsync("superdrop.send-to.1");
        await Task.Delay(1500);
        Assert.False(AnyCard(pair.Receiver));
        await pair.Sender.ClickAsync("tab:1");
        await pair.Sender.InvokeAsync("superdrop.peer:" + pair.ReceiverId);
        await pair.Sender.CommandAsync("superdrop.map.unblock");
        await pair.Sender.WaitUntilStateAsync("unblocked", s => Drop(s).Peer("Office-PC") is { } p && !p.GetProperty("blocked").GetBoolean());

        // the Drop Stack's Send: a copy, and the stack stays as it is
        await SelectInFiles(pair.Sender, pair.SenderFiles.At("Stacked.txt"));
        await pair.Sender.CommandAsync("dropstack.add");
        await pair.Sender.WaitUntilStateAsync("in the stack", s => s.Feature("dropstack").GetProperty("count").GetInt32() == 1);
        await pair.Sender.InvokeAsync("dropstack.send");
        await pair.Sender.WaitForElementAsync("dropstack.send:" + pair.ReceiverId);
        await pair.Sender.InvokeAsync("dropstack.send:" + pair.ReceiverId);
        await pair.Receiver.WaitForElementAsync("superdrop.question.map.accept", TimeSpan.FromSeconds(20));
        await pair.Receiver.InvokeAsync("superdrop.question.map.accept");
        await pair.Receiver.WaitUntilStateAsync("saved", s => Drop(s).GetProperty("incoming").EnumerateArray().Any(i => i.GetProperty("state").GetString() == "saved"), TimeSpan.FromSeconds(30));
        Assert.Equal("from the stack", File.ReadAllText(Path.Combine(pair.Downloads, "Stacked.txt")));
        Assert.True(File.Exists(pair.SenderFiles.At("Stacked.txt")));
        Assert.Equal(1, (await pair.Sender.StateAsync()).Feature("dropstack").GetProperty("count").GetInt32());

        // the palette / File menu line "Send to <computer>"
        await SelectInFiles(pair.Sender, pair.SenderFiles.At("Palette.txt"));
        await pair.Sender.CommandAsync("superdrop.send-to.1");
        await pair.Receiver.WaitForElementAsync("superdrop.question.map.accept", TimeSpan.FromSeconds(20));
        await pair.Receiver.InvokeAsync("superdrop.question.map.accept");
        await pair.Receiver.WaitUntilStateAsync("saved twice", s => Drop(s).GetProperty("incoming").EnumerateArray().Count(i => i.GetProperty("state").GetString() == "saved") == 2, TimeSpan.FromSeconds(30));
        Assert.Equal("from the palette", File.ReadAllText(Path.Combine(pair.Downloads, "Palette.txt")));
        Assert.True(File.Exists(pair.SenderFiles.At("Palette.txt")));
    }

    // ---- w_48: names Windows cannot hold, through the UI

    [Fact]
    public async Task W48_SeveralNamesWindowsCannotHoldAreChangedAndBothSidesCountThem()
    {
        await using var pair = await W45_SuperDropSendTests.Pair.StartAsync();
        var paths = new[] { "PRN.txt", "AUX.md", "ok.txt" }.Select(n => pair.SenderFiles.Path + @"\" + n).ToArray();
        foreach (var path in paths) File.WriteAllText(@"\\?\" + path, Path.GetFileName(path));
        try
        {
            File.WriteAllText(Path.Combine(pair.Sender.UserData, "e2e-superdrop-pick.json"), JsonSerializer.Serialize(new { paths }));
            await pair.Sender.InvokeAsync("superdrop.peer:" + pair.ReceiverId);
            await pair.Sender.CommandAsync("superdrop.send-files");
            var els = await pair.Receiver.WaitUntilAsync("the question", e => e.WithId("superdrop.question.map.names") != null, TimeSpan.FromSeconds(30));
            Assert.Contains("2", els.WithId("superdrop.question.map.names")!.Name);
            await pair.Receiver.InvokeAsync("superdrop.question.map.accept");
            await pair.Receiver.WaitUntilStateAsync("saved", s => Drop(s).GetProperty("incoming").EnumerateArray().Any(i => i.GetProperty("state").GetString() == "saved"), TimeSpan.FromSeconds(30));
            Assert.Equal("PRN.txt", File.ReadAllText(@"\\?\" + Path.Combine(pair.Downloads, "PRN_.txt")));
            Assert.Equal("AUX.md", File.ReadAllText(@"\\?\" + Path.Combine(pair.Downloads, "AUX_.md")));
            Assert.Equal("ok.txt", File.ReadAllText(Path.Combine(pair.Downloads, "ok.txt")));
            await pair.Sender.WaitUntilAsync("the sender is told", e => e.WithId("superdrop.names.show:" + pair.ReceiverId) != null, TimeSpan.FromSeconds(30));
            var names = Drop(await pair.Sender.StateAsync()).GetProperty("outgoing").EnumerateArray().Last().GetProperty("names").ToString();
            Assert.Contains("PRN_.txt", names);
            Assert.Contains("AUX_.md", names);
        }
        finally { foreach (var path in paths) File.Delete(@"\\?\" + path); }
    }
}
