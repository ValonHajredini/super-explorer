using System.Text.Json;
using SuperExplorer.E2EKit;
using static SuperExplorer.E2E.Tests.SuperDropFixtures;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_53 · arrange the map like your own room: drag, keys, grey computers, name and colour, the list.</summary>
[Collection("SuperDropMap")] // real mouse and windows: the map's classes take turns
public class W53_SuperDropArrangeTests
{
    private static (double X, double Y)? Place(JsonElement drop, string name)
    {
        var at = drop.Peer(name)!.Value.GetProperty("at");
        return at.ValueKind == JsonValueKind.Object ? (at.GetProperty("x").GetDouble(), at.GetProperty("y").GetDouble()) : null;
    }

    [Fact]
    public async Task AComputerMovesByPointerAndByKeyStaysWhereItWasPutAndResetAsksFirst()
    {
        using var network = Network();
        using var files = Fixture.Make();
        using var dataA = Fixture.Make(prefix: "se-userdata");
        await using var group = await SuperExplorerApp.LaunchManyAsync([Computer(network, files, "Anna-PC", userData: dataA.Path), Computer(network, files, "Bob-PC")]);
        var (a, b) = (group[0], group[1]);
        await b.OpenMap();
        await a.OpenMap();
        await a.SeesExactly("Bob-PC");
        var drop = await a.Drop();
        var bob = drop.Peer("Bob-PC")!.Value.GetProperty("id").GetString()!;
        var before = Place(drop, "Bob-PC")!.Value;
        Assert.False(drop.GetProperty("arrange").GetProperty("handPlaced").GetBoolean());

        // by pointer: pulled down and to the right
        var node = (await a.WaitUntilAsync("node", e => e.WithId("superdrop.peer:" + bob) != null)).WithId("superdrop.peer:" + bob)!;
        var (cx, cy) = (node.Bounds.X + node.Bounds.Width / 2, node.Bounds.Y + 40);
        await a.DragAsync(cx, cy, cx + 90, cy + 70);
        drop = (await a.WaitUntilStateAsync("hand placed", s => s.Feature("superdrop").GetProperty("arrange").GetProperty("handPlaced").GetBoolean())).Feature("superdrop");
        var dropped = Place(drop, "Bob-PC")!.Value;
        Assert.True(dropped.X > before.X + 30 || dropped.Y > before.Y + 30, $"{before} -> {dropped}");
        Assert.NotNull(drop.Peer("Bob-PC")!.Value.GetProperty("placement").GetProperty("angle").GetDouble() as double?);

        // by key: the picked computer moves one step
        await a.ClickAsync("superdrop.peer:" + bob);
        await a.WaitUntilStateAsync("picked", s => s.Feature("superdrop").GetProperty("selected").GetString() == bob);
        await a.KeyAsync("ctrl+shift+left");
        var moved = await a.WaitUntilStateAsync("moved left", s => Place(s.Feature("superdrop"), "Bob-PC") is { } p && p.X < dropped.X - 10);
        var kept = Place(moved.Feature("superdrop"), "Bob-PC")!.Value;
        a.Screenshot("w_53-arranged");

        // remembered: another start of the same app has it where it was put
        await a.QuitAsync();
        await using var again = await SuperExplorerApp.LaunchAsync(files.Path, userData: dataA.Path, env: Computer(network, files, "Anna-PC").Env);
        var back = await again.WaitUntilStateAsync("Bob is back", s => s.Feature("superdrop").Peer("Bob-PC") is { } p && p.GetProperty("placement").ValueKind == JsonValueKind.Object);
        Assert.Equal(moved.Feature("superdrop").Peer("Bob-PC")!.Value.GetProperty("placement").GetProperty("angle").GetDouble(),
            back.Feature("superdrop").Peer("Bob-PC")!.Value.GetProperty("placement").GetProperty("angle").GetDouble(), 3);
        _ = kept;

        // Reset asks first
        await again.OpenMap();
        await again.CommandAsync("superdrop.reset-arrangement");
        await again.WaitForElementAsync("dialog");
        await again.PressInDialogAsync("Cancel");
        Assert.True((await again.Drop()).GetProperty("arrange").GetProperty("handPlaced").GetBoolean());
        await again.CommandAsync("superdrop.reset-arrangement");
        await again.WaitForElementAsync("dialog");
        await again.PressInDialogAsync("Reset");
        await again.WaitUntilStateAsync("reset", s => !s.Feature("superdrop").GetProperty("arrange").GetProperty("handPlaced").GetBoolean());
    }

    [Fact]
    public async Task ATrustedComputerThatLeavesStaysGreyWithLastSeenAndCannotBeSentTo()
    {
        using var network = Network();
        using var files = Fixture.Make();
        using var dataA = Fixture.Make(prefix: "se-userdata");
        using var dataB = Fixture.Make(prefix: "se-userdata");
        var idB = await SuperDropTrusted.MakeIdentity(network, files, "Bob-PC", dataB.Path);
        SuperDropTrusted.Trust(dataA.Path, (idB, "Bob-PC"));
        await using var a = await SuperExplorerApp.LaunchAsync(files.Path, userData: dataA.Path, env: Computer(network, files, "Anna-PC").Env);
        var bob = await SuperExplorerApp.LaunchAsync(files.Path, userData: dataB.Path, env: Computer(network, files, "Bob-PC").Env);
        await bob.OpenMap();
        await a.OpenMap();
        await a.SeesExactly("Bob-PC");
        Assert.True((await a.Drop()).Peer("Bob-PC")!.Value.GetProperty("trusted").GetBoolean());
        Assert.False((await a.Drop()).Peer("Bob-PC")!.Value.GetProperty("offline").GetBoolean());
        await bob.QuitAsync();
        var gone = await a.WaitUntilStateAsync("Bob is grey", s => s.Feature("superdrop").Peer("Bob-PC") is { } p && p.GetProperty("offline").GetBoolean());
        var peer = gone.Feature("superdrop").Peer("Bob-PC")!.Value;
        Assert.False(peer.GetProperty("canSend").GetBoolean());
        Assert.Contains("Last seen", peer.GetProperty("lastSeen").GetString());
        Assert.Contains("Last seen", (await a.WaitUntilAsync("label", e => e.WithId("superdrop.last-seen:" + idB) != null)).Text("superdrop.last-seen:" + idB));
        a.Screenshot("w_53-grey");
        // a day later
        await a.SendAsync("superdrop.e2e-clock", new Dictionary<string, object?> { ["seconds"] = 7200 });
        await a.WaitUntilStateAsync("two hours", s => s.Feature("superdrop").Peer("Bob-PC")!.Value.GetProperty("lastSeen").GetString()!.Contains("2 hours"));
    }

    [Fact]
    public async Task NameAndColourAreSeenByTheOtherComputerAndTheListSortsTheSameComputers()
    {
        using var network = Network();
        using var files = Fixture.Make();
        await using var group = await SuperExplorerApp.LaunchManyAsync([Computer(network, files, "Anna-PC"), Computer(network, files, "Bob-PC"), Computer(network, files, "Carl-PC")]);
        var (a, b, c) = (group[0], group[1], group[2]);
        foreach (var app in group.Apps) await app.OpenMap();
        await a.SeesExactly("Bob-PC", "Carl-PC");

        // Settings: name and colour
        await a.CommandAsync("superdrop.settings");
        var state = await a.WaitUntilStateAsync("Settings is open", s => s.Feature("settings").GetProperty("windowHandle").GetInt64() != 0);
        a.UseWindowHandle(state.Feature("settings").GetProperty("windowHandle").GetInt64());
        await a.WaitForElementAsync("settings.superdrop.name");
        a.SetText("settings.superdrop.name", "Zed-Desk");
        await a.ClickAsync("settings.superdrop.colour:teal");
        await b.WaitUntilStateAsync("Bob sees the new name", s => s.Feature("superdrop").Peer("Zed-Desk") is { } p && p.GetProperty("colour").GetString() == "teal");
        a.Screenshot("w_53-settings");

        // the list: same computers, sorted
        await b.CommandAsync("superdrop.show-list");
        await b.WaitUntilStateAsync("list", s => s.Feature("superdrop").GetProperty("page").GetString() == "list");
        var rows = await b.WaitUntilAsync("rows", e => e.IdsWithPrefix("superdrop.list.row:").Count == 2);
        Assert.Equal(2, rows.IdsWithPrefix("superdrop.list.row:").Count);
        var names = (await b.Drop()).GetProperty("map").GetProperty("list").GetProperty("rows").EnumerateArray().Select(r => r.GetString()).ToList();
        Assert.Equal(["Carl-PC", "Zed-Desk"], names);
        await b.ClickAsync("superdrop.list.header:name");
        var desc = await b.WaitUntilStateAsync("descending", s => !s.Feature("superdrop").GetProperty("map").GetProperty("list").GetProperty("ascending").GetBoolean());
        Assert.Equal(["Zed-Desk", "Carl-PC"], desc.Feature("superdrop").GetProperty("map").GetProperty("list").GetProperty("rows").EnumerateArray().Select(r => r.GetString()).ToList());
        b.Screenshot("w_53-list");
        _ = c;
    }
}
