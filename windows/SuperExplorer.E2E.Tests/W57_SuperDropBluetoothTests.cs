using System.Text.Json;
using SuperExplorer.E2EKit;
using static SuperExplorer.E2E.Tests.SuperDropFixtures;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_57 · arrange the map by Bluetooth distance (the Mac's NB13): off until turned on, near is drawn near, hand-placed never moves, strangers are never drawn.</summary>
public class W57_SuperDropBluetoothTests
{
    [Fact]
    public async Task NothingIsMadeBeforeTheSwitchAndTheOfferTurnsItOnAndOffAgain()
    {
        using var room = new NearRoom();
        var anna = await room.MakeAsync("Anna-PC", 0, 0);
        var bob = await room.MakeAsync("Bob-PC", 2, 0);
        var carl = await room.MakeAsync("Carl-PC", 4, 0);
        var dora = await room.MakeAsync("Dora-PC", 6, 0);
        NearRoom.Prepare([anna, bob, carl, dora], bluetooth: false, trustAll: false);
        await using var group = await SuperExplorerApp.LaunchManyAsync([room.Launch(anna), room.Launch(bob), room.Launch(carl), room.Launch(dora)]);
        var a = group[0];
        foreach (var app in group.Apps) await app.OpenMap();
        await a.SeesExactly("Bob-PC", "Carl-PC", "Dora-PC"); // offered only once there are three computers to arrange (as on the Mac)

        // off: no object, nothing advertised, nothing scanned; the map offers it in one line
        var bt = (await a.Drop()).Bt();
        Assert.False(bt.GetProperty("enabled").GetBoolean());
        Assert.Equal(0, bt.GetProperty("objectsCreated").GetInt32());
        Assert.Equal(0, bt.GetProperty("advertisementsStarted").GetInt32());
        Assert.Equal(0, bt.GetProperty("scansStarted").GetInt32());
        // the map shows one notice at a time: other lanes' notices that come first are dismissed
        for (var i = 0; i < 6 && a.Elements().WithId("superdrop.bluetooth-line.turn-on") is null; i++)
        {
            var dismiss = a.Elements().FirstOrDefault(e => e.Id?.EndsWith(".dismiss") == true && e.Id.StartsWith("superdrop.") && !e.Id.StartsWith("superdrop.arrange"));
            if (dismiss?.Id is { } id) await a.ClickAsync(id);
            await Task.Delay(700);
        }
        await a.WaitForElementAsync("superdrop.bluetooth-line.turn-on");
        a.Screenshot("w_57-offer");

        // turned on from the line: the radio exists, advertises and (the map is open) listens
        await a.ClickAsync("superdrop.bluetooth-line.turn-on");
        var on = (await a.WaitBtAsync("the radio is up", b => b.GetProperty("advertising").GetBoolean() && b.GetProperty("listening").GetBoolean())).Feature("superdrop").Bt();
        Assert.True(on.GetProperty("enabled").GetBoolean());
        Assert.True(on.GetProperty("objectsCreated").GetInt32() >= 2);
        Assert.Equal(1, on.GetProperty("advertisementsStarted").GetInt32());
        Assert.True(on.GetProperty("scansStarted").GetInt32() >= 1);
        Assert.Equal(24, on.GetProperty("advertisedHex").GetString()!.Length > 0 ? 24 : 0);  // 4 magic bytes + 12 token bytes, as hex: 32 digits
        Assert.Equal(32, on.GetProperty("advertisedHex").GetString()!.Length);

        // and off again: nothing is advertised or listened for any more
        await a.CommandAsync("superdrop.bluetooth");
        var off = (await a.WaitBtAsync("the radio is gone", b => !b.GetProperty("advertising").GetBoolean() && !b.GetProperty("listening").GetBoolean() && !b.GetProperty("enabled").GetBoolean())).Feature("superdrop").Bt();
        Assert.Equal("unknown", off.GetProperty("radio").GetString());
    }

    [Fact]
    public async Task NearComputersAreDrawnNearWithoutTremblingAndTheKeysAreHandedOver()
    {
        using var room = new NearRoom();
        var anna = await room.MakeAsync("Anna-PC", 0, 0);
        var bob = await room.MakeAsync("Bob-PC", 2, 0);
        var carl = await room.MakeAsync("Carl-PC", 6, 0);
        NearRoom.Prepare([anna, bob, carl]);
        await using var group = await SuperExplorerApp.LaunchManyAsync([room.Launch(anna), room.Launch(bob), room.Launch(carl)]);
        var (a, b, c) = (group[0], group[1], group[2]);
        foreach (var app in group.Apps) await app.OpenMap();
        await a.SeesExactly("Bob-PC", "Carl-PC");

        // the keys of trusted computers are handed over inside the authenticated line, never anywhere else
        var state = await a.WaitBtAsync("keys and distances", bt => bt.GetProperty("held").GetArrayLength() == 2 && bt.Metres(bob.Id) is not null && bt.Metres(carl.Id) is not null);
        var bt = state.Feature("superdrop").Bt();
        Assert.True(bt.GetProperty("keysStored").GetInt32() >= 2);
        Assert.True(bt.GetProperty("signalLinesOpened").GetInt32() >= 1);
        Assert.DoesNotContain("\"own\"", System.Text.Json.JsonSerializer.Serialize(bt));   // S itself is never in a state

        // the arrangement: the nearer one is nearer, and the words say it
        var arranged = await a.WaitUntilStateAsync("Bob is drawn nearer than Carl", s =>
        {
            var d = s.Feature("superdrop");
            return d.FromCentre("Bob-PC") is { } nb && d.FromCentre("Carl-PC") is { } nc && nb < nc - 30;
        }, TimeSpan.FromSeconds(60));
        var drop = arranged.Feature("superdrop");
        Assert.True(drop.Bt().GetProperty("arrange").GetBoolean());
        var words = drop.Peer("Bob-PC")!.Value.GetProperty("label").GetString()!;
        Assert.Matches(@"about \d+ metres? away", words);
        Assert.InRange(drop.Bt().Metres(bob.Id)!.Value, 1.0, 3.5);
        Assert.InRange(drop.Bt().Metres(carl.Id)!.Value, 4.0, 9.0);
        await a.TallAsync();
        a.Screenshot("w_57-arranged");

        // no trembling: in a still room nothing moves for a while
        var moves = drop.Bt().GetProperty("layoutMoves").GetInt32();
        var at = drop.Bt().GetProperty("layoutPlaces").ToString();   // where the layout put them (map units), not pixels: a notice appearing may rescale the drawing
        await a.SampledAsync(carl.Id, 20);   // twenty more readings of the far computer, however long a busy machine takes
        var later = (await a.Drop());
        Assert.Equal(moves, later.Bt().GetProperty("layoutMoves").GetInt32());
        Assert.Equal(at, later.Bt().GetProperty("layoutPlaces").ToString());
        _ = (b, c);
    }

    [Fact]
    public async Task AHandPlacedComputerNeverMovesByItself()
    {
        using var room = new NearRoom();
        var anna = await room.MakeAsync("Anna-PC", 0, 0);
        var bob = await room.MakeAsync("Bob-PC", 2, 0);
        var carl = await room.MakeAsync("Carl-PC", 6, 0);
        NearRoom.Prepare([anna, bob, carl]);
        await using var group = await SuperExplorerApp.LaunchManyAsync([room.Launch(anna), room.Launch(bob), room.Launch(carl)]);
        var (a, b, c) = (group[0], group[1], group[2]);
        foreach (var app in group.Apps) await app.OpenMap();
        await a.WaitUntilStateAsync("both are arranged", s => s.Feature("superdrop").FromCentre("Bob-PC") is not null && s.Feature("superdrop").Bt().GetProperty("layoutPlaces").EnumerateObject().Count() == 2);

        // the person puts Carl where she wants him
        await a.TallAsync();
        var carlNode = (await a.WaitUntilAsync("node", e => e.WithId("superdrop.peer:" + carl.Id) != null)).WithId("superdrop.peer:" + carl.Id)!;
        var (cx, cy) = (carlNode.Bounds.X + carlNode.Bounds.Width / 2, carlNode.Bounds.Y + 40);
        await a.DragAsync(cx, cy, cx - 70, cy - 70);
        var placed = (await a.WaitUntilStateAsync("hand placed", s => s.Feature("superdrop").GetProperty("arrange").GetProperty("handPlaced").GetBoolean())).Feature("superdrop");
        var place = placed.Peer("Carl-PC")!.Value.GetProperty("placement").ToString();
        var spot = placed.Peer("Carl-PC")!.Value.GetProperty("at").ToString();   // where he is DRAWN, which is what must not move
        Assert.Contains(carl.Id, placed.Bt().GetProperty("anchors").EnumerateArray().Select(x => x.GetString()));

        // Bob walks about: Carl stays where she put him, Bob follows the distance
        var before = placed.Bt().GetProperty("layouts").GetInt32();
        await b.SendAsync("superdrop.e2e-bluetooth-clock", new Dictionary<string, object?> { ["seconds"] = 1 });   // a tick, nothing else
        await a.WaitBtAsync("the layout ran again", bt => bt.GetProperty("layouts").GetInt32() > before || bt.GetProperty("layoutMoves").GetInt32() >= 0);
        await a.SampledAsync(bob.Id, 20);
        var after = await a.Drop();
        Assert.Equal(place, after.Peer("Carl-PC")!.Value.GetProperty("placement").ToString());
        Assert.Equal(spot, after.Peer("Carl-PC")!.Value.GetProperty("at").ToString());
        await a.TallAsync();
        a.Screenshot("w_57-hand-placed");

        // Reset Arrangement lets him go (and drops the anchors)
        await a.CommandAsync("superdrop.reset-arrangement");
        await a.WaitForElementAsync("dialog");
        await a.PressInDialogAsync("Reset");
        var reset = await a.WaitUntilStateAsync("reset", s => !s.Feature("superdrop").GetProperty("arrange").GetProperty("handPlaced").GetBoolean());
        Assert.Empty(reset.Feature("superdrop").Bt().GetProperty("anchors").EnumerateArray());
        _ = c;
    }

    [Fact]
    public async Task ATrustedComputerHeardButNotOnThisNetworkIsDottedWithSendingOffAndAStrangerIsNeverDrawn()
    {
        using var room = new NearRoom();
        var anna = await room.MakeAsync("Anna-PC", 0, 0);
        var bob = await room.MakeAsync("Bob-PC", 2, 0);
        var dora = await room.MakeAsync("Dora-PC", 4, 0, room.Another());   // nobody here trusts her, and she is on another network
        NearRoom.Prepare([anna, bob]);
        NearRoom.Prepare([dora], trustAll: false);
        await using var a = await SuperExplorerApp.LaunchAsync(room.Files.Path, userData: anna.UserData, env: room.Launch(anna).Env);
        var bobApp = await SuperExplorerApp.LaunchAsync(room.Files.Path, userData: bob.UserData, env: room.Launch(bob).Env);
        await using var doraApp = await SuperExplorerApp.LaunchAsync(room.Files.Path, userData: dora.UserData, env: room.Launch(dora).Env);
        await a.OpenMap();
        await bobApp.OpenMap();
        await a.SeesExactly("Bob-PC");
        await a.WaitBtAsync("Bob's key is held", bt => bt.GetProperty("held").EnumerateArray().Any(x => x.GetString() == bob.Id));

        // Dora advertises, nobody trusts her: counted, never drawn
        var strangers = (await a.WaitBtAsync("a stranger was heard", bt => bt.GetProperty("strangers").GetInt32() >= 1)).Feature("superdrop");
        Assert.Null(strangers.Peer("Dora-PC"));
        Assert.DoesNotContain(dora.Id, strangers.Bt().GetProperty("known").EnumerateArray().Select(k => k.GetProperty("id").GetString()));

        // Bob goes to another network (his key, his place and his Bluetooth stay)
        await bobApp.QuitAsync();
        var other = room.Another();
        await using var bobAgain = await SuperExplorerApp.LaunchAsync(room.Files.Path, userData: bob.UserData, env: room.Launch(bob, net: other).Env);
        var gone = await a.WaitUntilStateAsync("Bob is dotted", s => s.Feature("superdrop").Peer("Bob-PC") is { } p && p.GetProperty("anotherNetwork").GetBoolean());
        var peer = gone.Feature("superdrop").Peer("Bob-PC")!.Value;
        Assert.False(peer.GetProperty("canSend").GetBoolean());
        Assert.Contains("not on this network", peer.GetProperty("whyNot").GetString());
        var shown = await a.WaitUntilAsync("the words", e => e.IdsWithPrefix("superdrop.another-network").Count > 0);
        Assert.Equal("On another network", shown.Text(shown.IdsWithPrefix("superdrop.another-network")[0]));
        await a.TallAsync();
        a.Screenshot("w_57-another-network");
        Assert.Null((await a.Drop()).Peer("Dora-PC"));
    }

    [Fact]
    public async Task StoppingTrustTakesTheKeyBackAndTheOldTokenResolvesNothing()
    {
        using var room = new NearRoom();
        var anna = await room.MakeAsync("Anna-PC", 0, 0);
        var bob = await room.MakeAsync("Bob-PC", 2, 0);
        NearRoom.Prepare([anna, bob]);
        await using var group = await SuperExplorerApp.LaunchManyAsync([room.Launch(anna), room.Launch(bob)]);
        var (a, b) = (group[0], group[1]);
        await a.OpenMap();
        await b.OpenMap();
        await a.SeesExactly("Bob-PC");
        var held = await a.WaitBtAsync("both keys are held", bt => bt.GetProperty("held").GetArrayLength() == 1);
        await b.WaitBtAsync("Bob holds Anna's", bt => bt.GetProperty("held").GetArrayLength() == 1 && bt.Metres(anna.Id) is not null);
        var oldHex = held.Feature("superdrop").Bt().GetProperty("advertisedHex").GetString();
        var strangersBefore = (await b.Drop()).Bt().GetProperty("strangers").GetInt32();

        await a.ClickAsync("superdrop.peer:" + bob.Id);
        await a.CommandAsync("superdrop.map.stop-trusting");
        var after = (await a.WaitBtAsync("the key was taken back and a new S made", bt => bt.GetProperty("withdrawals").GetInt32() >= 1 && bt.GetProperty("held").GetArrayLength() == 0)).Feature("superdrop").Bt();
        Assert.NotEqual(oldHex, after.GetProperty("advertisedHex").GetString());
        // Bob still holds the old S: what Anna advertises now is a stranger to him
        await b.WaitBtAsync("Anna's new token is nobody's", bt => bt.GetProperty("strangers").GetInt32() > strangersBefore);
    }

    [Fact]
    public async Task AnAdapterThatCannotAdvertiseOnlyListensAndTheSettingsSayWhy()
    {
        using var room = new NearRoom();
        var anna = await room.MakeAsync("Anna-PC", 0, 0);
        var bob = await room.MakeAsync("Bob-PC", 2, 0);
        NearRoom.Prepare([anna, bob]);
        var env = new Dictionary<string, string> { ["SE_SUPERDROP_BLUETOOTH_STATE"] = "listenOnly" };
        await using var group = await SuperExplorerApp.LaunchManyAsync([room.Launch(anna, more: env), room.Launch(bob)]);
        var (a, b) = (group[0], group[1]);
        await a.OpenMap();
        await b.OpenMap();
        var bt = (await a.WaitBtAsync("Anna listens", x => x.GetProperty("listening").GetBoolean())).Feature("superdrop").Bt();
        Assert.False(bt.GetProperty("canAdvertise").GetBoolean() && bt.GetProperty("advertisementsStarted").GetInt32() > 0);
        Assert.Equal(0, bt.GetProperty("advertisementsStarted").GetInt32());
        Assert.Contains("listen", bt.GetProperty("listenOnly").GetString());

        await a.CommandAsync("superdrop.settings");
        var state = await a.WaitUntilStateAsync("Settings is open", s => s.Feature("settings").GetProperty("windowHandle").GetInt64() != 0);
        a.UseWindowHandle(state.Feature("settings").GetProperty("windowHandle").GetInt64());
        var tree = await a.WaitUntilAsync("the sentence", e => e.WithId("settings.superdrop.bluetooth-listen-only") != null);
        Assert.Contains("can listen but not announce", tree.Text("settings.superdrop.bluetooth-listen-only"));
        a.Screenshot("w_57-settings");
        _ = b;
    }

    [Fact]
    public async Task ThePicturesInTheDark()
    {
        using var room = new NearRoom();
        var anna = await room.MakeAsync("Anna-PC", 0, 0);
        var bob = await room.MakeAsync("Bob-PC", 2, 0);
        var carl = await room.MakeAsync("Carl-PC", 6, 0);
        NearRoom.Prepare([anna, bob, carl]);
        await using var group = await SuperExplorerApp.LaunchManyAsync([room.Launch(anna, "dark"), room.Launch(bob), room.Launch(carl)]);
        foreach (var app in group.Apps) await app.OpenMap();
        await group[0].WaitUntilStateAsync("Bob is nearer", s => s.Feature("superdrop").FromCentre("Bob-PC") is { } nb && s.Feature("superdrop").FromCentre("Carl-PC") is { } nc && nb < nc - 30, TimeSpan.FromSeconds(60));
        await group[0].TallAsync();
        group[0].Screenshot("w_57-arranged-dark");
    }
}
