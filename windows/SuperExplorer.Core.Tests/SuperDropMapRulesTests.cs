using SuperExplorer.Core.SuperDrop;
using Xunit;

namespace SuperExplorer.Core.Tests;

/// <summary>w_44 / w_52 / w_53: what the map says, which service is which computer, how big the map must be, how the list sorts.</summary>
public sealed class SuperDropMapRulesTests
{
    private static SuperDropId Id(byte seed) => SuperDropId.FromBytes(Enumerable.Repeat(seed, 20).ToArray());

    private static SuperDropHello Hello(byte seed, string name = "ANNA-MBP", string os = "mac") =>
        SuperDropHello.Create(Id(seed), name, new SuperDropOS(os));

    [Fact]
    public void TheLineUnderANameSaysSystemIdAndRoad()
    {
        var hello = Hello(1);
        Assert.Equal($"Mac · {hello.Id.Short} · Wi-Fi", SuperDropMapText.Subtitle(hello, SuperDropRoadKind.Wifi, null, false));
        Assert.Equal($"Mac · {hello.Id.Short}", SuperDropMapText.Subtitle(hello, null, null, false));
        Assert.Equal($"Mac · {hello.Id.Short}", SuperDropMapText.Subtitle(hello, SuperDropRoadKind.Other, null, false)); // a road nobody can tell is not named
        Assert.Equal($"Windows · {hello.Id.Short} · Cable", SuperDropMapText.Subtitle(Hello(1, os: "win"), SuperDropRoadKind.Cable, null, false));
        Assert.StartsWith("Computer · ", SuperDropMapText.Subtitle(Hello(1, os: "linux"), null, null, false));
    }

    [Fact]
    public void ANeededUpdateOrATypedAddressSaysMoreThanTheSystem()
    {
        var old = new SuperDropIncompatibility(new SuperDropCompatibility(SuperDropCompatibilityKind.PeerNeedsUpdate));
        var newer = new SuperDropIncompatibility(new SuperDropCompatibility(SuperDropCompatibilityKind.ThisNeedsUpdate));
        Assert.Equal("Needs an update", SuperDropMapText.Subtitle(Hello(1), null, old, true));
        Assert.Equal("Newer version", SuperDropMapText.Subtitle(Hello(1), null, newer, false));
        Assert.Equal("Added by address", SuperDropMapText.Subtitle(Hello(1), null, null, true));
    }

    [Fact]
    public void ThisPcHasItsOwnWords()
    {
        var id = Id(2);
        Assert.Equal("This PC · " + id.Short, SuperDropMapText.MeSubtitle(id));
        Assert.Equal("Visible to everyone", SuperDropMapText.VisibilityText(new(SuperDropVisibility.Everyone, false)));
        Assert.Equal("Only computers you trust", SuperDropMapText.VisibilityText(new(SuperDropVisibility.Trusted, false)));
        Assert.Equal("Hidden", SuperDropMapText.VisibilityText(new(SuperDropVisibility.Nobody, false)));
        Assert.Equal("Hidden: this network is set to Public in Windows",
            SuperDropMapText.VisibilityText(new(SuperDropVisibility.Nobody, false, HiddenByPublicNetwork: true)));
    }

    [Fact]
    public void TheLabelSaysEverythingOnce()
    {
        var hello = Hello(3);
        var label = SuperDropMapText.NodeLabel("ANNA-MBP", hello, SuperDropRoadKind.Cable, trusted: true, blocked: false, lookalikeOf: null,
            lastSeenText: null, anotherNetwork: false, incompatible: null, addedByAddress: false);
        Assert.Equal($"ANNA-MBP, Mac, ID {hello.Id.Short}, reached over Cable, trusted", label);
        var grey = SuperDropMapText.NodeLabel("ANNA-MBP", hello, null, true, false, null, "Last seen 2 hours ago", false, null, false);
        Assert.EndsWith("last seen 2 hours ago, not on this network now, so files can’t be sent to it", grey);
        var twin = SuperDropMapText.NodeLabel("OFFICE-PC", Hello(4, "OFFICE-PC", "win"), null, false, false, "OFFICE-PC", null, false, null, false);
        Assert.Contains("Not the OFFICE-PC you trust", twin);
    }

    [Fact]
    public void TheSettingsReadAsTheSafeThingWhenDamaged()
    {
        Assert.False(SuperDropSettings.FromJson("{ nonsense").Used);
        Assert.False(SuperDropSettings.FromJson(null).Used);
        var round = SuperDropSettings.FromJson(new SuperDropSettings(true, SuperDropPage.List, true).ToJson());
        Assert.Equal(new SuperDropSettings(true, SuperDropPage.List, true), round);
        Assert.Equal(SuperDropPage.Map, SuperDropSettings.FromJson("""{"used":true,"page":"nonsense"}""").Page);
    }

    [Fact]
    public void AComputerIsGoneWhenItsLastServiceIs()
    {
        var book = new SuperDropServiceBook();
        var a = Id(5);
        book.Found("one", a, [new SuperDropRoad(SuperDropRoadKind.Wifi)]);
        book.Found("two", a, [new SuperDropRoad(SuperDropRoadKind.Cable)]);
        Assert.Equal(SuperDropRoadKind.Cable, SuperDropRoads.Best(book.RoadsOf(a)));
        Assert.Equal((a, true), book.Gone("one"));
        Assert.Equal(SuperDropRoadKind.Cable, SuperDropRoads.Best(book.RoadsOf(a)));
        Assert.Equal((a, false), book.Gone("two"));
        Assert.False(book.Has(a));
        Assert.Null(book.Gone("two"));
    }

    [Fact]
    public void AServiceThatChangesItsComputerTellsWhoItWas()
    {
        var book = new SuperDropServiceBook();
        book.Found("x", Id(6), []);
        var (id, previous) = book.Found("x", Id(7), []);
        Assert.Equal(Id(7), id);
        Assert.Equal(Id(6), previous);
        Assert.False(book.Has(Id(6)));
    }

    [Fact]
    public void TheMapNeedsMoreRoomWithMoreRingsAndShrinksButNeverBelowTheLeast()
    {
        Assert.Equal(1, SuperDropMapPlan.Rings([]));
        Assert.Equal(1, SuperDropMapPlan.Rings([(0, null)]));
        Assert.Equal(2, SuperDropMapPlan.Rings([(8, null)])); // slot 8 is the first of ring 2
        Assert.Equal(3, SuperDropMapPlan.Rings([(0, new SuperDropPlacement(0.1, 2.4))]));
        var one = SuperDropMapPlan.Need(1, 1);
        var two = SuperDropMapPlan.Need(2, 1);
        Assert.True(two.Width > one.Width && two.Height > one.Height);
        Assert.Equal(1, SuperDropMapPlan.Shrink(1, 5000, 5000));
        Assert.Equal(SuperDropMapPlan.LeastShrink, SuperDropMapPlan.Shrink(4, 400, 300));
        var between = SuperDropMapPlan.Shrink(1, 900, 480);
        Assert.InRange(between, SuperDropMapPlan.LeastShrink, 1);
        Assert.Equal(1, SuperDropMapPlan.Shrink(1, double.NaN, 500)); // never a broken size
    }

    [Fact]
    public void TheListSortsByAnyColumnBothWays()
    {
        SuperDropListRow Row(byte seed, string name, string system, string road) =>
            new(Id(seed), name, system, Id(seed).Short, road, "", false, false);
        var rows = new[] { Row(1, "bravo", "Mac", "Wi-Fi"), Row(2, "Alpha", "Windows", ""), Row(3, "charlie", "Mac", "Cable") };
        Assert.Equal(["Alpha", "bravo", "charlie"], SuperDropListSort.Sorted(rows, SuperDropListColumn.Name, true).Select(r => r.Name));
        Assert.Equal(["charlie", "bravo", "Alpha"], SuperDropListSort.Sorted(rows, SuperDropListColumn.Name, false).Select(r => r.Name));
        Assert.Equal(["Alpha", "charlie", "bravo"], SuperDropListSort.Sorted(rows, SuperDropListColumn.Road, true).Select(r => r.Name));
    }

    [Fact]
    public void ThePretendNetworksOfATestAreRealOnesInDisguise()
    {
        var home = SuperDropFakeNetworks.Parse("home:private,cafe:public");
        Assert.Equal(2, home.Count);
        Assert.False(home[0].CountsAsPublic);
        Assert.True(home[1].CountsAsPublic);
        Assert.True(SuperDropNetworkFingerprint.IsFingerprint(home[0].Link.Fingerprint!));
        Assert.NotEqual(home[0].Link.Fingerprint, home[1].Link.Fingerprint);
        Assert.Equal(home[0].Link.Fingerprint, SuperDropFakeNetworks.Parse("home").Single().Link.Fingerprint);
        Assert.Empty(SuperDropFakeNetworks.Parse("offline"));
        Assert.True(SuperDropFakeNetworks.Parse("pending").Single().Link.IsPending);
        Assert.Null(SuperDropFakeNetworks.Parse("").Single().Link.Fingerprint);
        Assert.False(SuperDropFakeNetworks.Parse(null).Single().CountsAsPublic); // an e2e app with no say is on a private network
    }

    [Fact]
    public void APublicNetworkHidesThisPcUntilThePersonChooses()
    {
        var book = new SuperDropNetworkBook();
        var cafe = SuperDropFakeNetworks.Parse("cafe:public");
        var state = book.StateForWindows(cafe);
        Assert.Equal(SuperDropVisibility.Nobody, state.Mode);
        Assert.True(state.HiddenByPublicNetwork);
        book.Set(SuperDropVisibility.Everyone, cafe[0].Link.Fingerprint, DateTimeOffset.UtcNow);
        var chosen = book.StateForWindows(cafe);
        Assert.Equal(SuperDropVisibility.Everyone, chosen.Mode);
        Assert.False(chosen.HiddenByPublicNetwork);
        Assert.Equal(SuperDropVisibility.Everyone, book.StateForWindows(SuperDropFakeNetworks.Parse("home:private")).Mode);
    }
}
