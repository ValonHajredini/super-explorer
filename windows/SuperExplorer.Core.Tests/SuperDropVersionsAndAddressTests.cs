using System.Text.Json;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Core.Tests;

public class SuperDropVersionsAndAddressTests
{
    private static string Word(SuperDropCompatibility c) => c.Kind switch
    {
        SuperDropCompatibilityKind.Works => "works",
        SuperDropCompatibilityKind.PeerNeedsUpdate => "peer_older",
        _ => "peer_newer",
    };

    private static void Check(JsonElement v, SuperDropCompatibility got)
    {
        var expect = v.GetProperty("expect");
        Assert.Equal(expect.GetProperty("result").GetString(), Word(got));
        if (expect.GetProperty("chosen").ValueKind == JsonValueKind.Null) Assert.Equal(0, got.Version);
        else Assert.Equal(expect.GetProperty("chosen").GetInt32(), got.Version);
    }

    private static int[] Ints(JsonElement e) => e.EnumerateArray().Select(x => x.GetInt32()).ToArray();

    [Fact]
    public void EveryListVector()
    {
        foreach (var v in SuperDropSamples.Section("versions.json", "lists"))
            Check(v, SuperDropCompatibility.Decide(Ints(v.GetProperty("mine")), Ints(v.GetProperty("peer"))));
    }

    [Fact]
    public void EveryRangeVector()
    {
        foreach (var v in SuperDropSamples.Section("versions.json", "ranges"))
            Check(v, SuperDropCompatibility.Decide(Ints(v.GetProperty("mine")), v.GetProperty("v").GetInt32(),
                v.GetProperty("vmin").ValueKind == JsonValueKind.Null ? null : v.GetProperty("vmin").GetInt32()));
    }

    [Fact]
    public void TheWordsForTooOld()
    {
        var older = new SuperDropIncompatibility(new(SuperDropCompatibilityKind.PeerNeedsUpdate), "0.9.12");
        Assert.Equal("Needs an update", older.Subtitle);
        Assert.Equal("ANNA-PC has Super Explorer 0.9.12, which can’t work with this one. It needs an update.", older.Reason("ANNA-PC"));
        Assert.Equal("ANNA-PC has an older version of Super Explorer, which can’t work with this one. It needs an update.", (older with { AppVersion = null }).Reason("ANNA-PC"));
        var newer = new SuperDropIncompatibility(new(SuperDropCompatibilityKind.ThisNeedsUpdate));
        Assert.Equal("Newer version", newer.Subtitle);
        Assert.Equal("This PC needs an update to work with ANNA-PC.", newer.Reason("ANNA-PC"));
        Assert.Equal("This Mac needs an update to work with X.", newer.Reason("X", "Mac"));
    }

    [Fact]
    public void AppVersionRules()
    {
        foreach (var ok in new[] { "0.9.19", "1", "1.0", "1234567890.12345" }) Assert.Equal(ok, SuperDropAppVersion.Valid(ok));
        foreach (var bad in new[] { "", ".1", "1.", "1..2", "1.a", "1 2", "12345678901234567", "v1" }) Assert.Null(SuperDropAppVersion.Valid(bad));
        Assert.Equal(1, SuperDropAppVersion.Oldest(0, 3));
        Assert.Equal(1, SuperDropAppVersion.Oldest(5, 3));
        Assert.Equal(3, SuperDropAppVersion.Oldest(3, 3));
        Assert.Equal(1, SuperDropAppVersion.Oldest(null, 3));
    }

    // ------------------------------------------------------------ typed addresses

    [Theory]
    [InlineData("192.168.1.23", "192.168.1.23", 45871, SuperDropAddressKind.IPv4)]
    [InlineData("  10.0.0.5:5000 \n", "10.0.0.5", 5000, SuperDropAddressKind.IPv4)]
    [InlineData("[fe80::1%en0]:7000", "fe80::1%en0", 7000, SuperDropAddressKind.IPv6)]
    [InlineData("[2001:db8::2]", "2001:db8::2", 45871, SuperDropAddressKind.IPv6)]
    [InlineData("anna-pc.local", "anna-pc.local", 45871, SuperDropAddressKind.Name)]
    [InlineData("Office-PC", "Office-PC", 45871, SuperDropAddressKind.Name)]
    [InlineData("office.example.com:6000", "office.example.com", 6000, SuperDropAddressKind.Name)]
    [InlineData("host:65535", "host", 65535, SuperDropAddressKind.Name)]
    [InlineData("host:1", "host", 1, SuperDropAddressKind.Name)]
    public void GoodAddresses(string typed, string host, int port, SuperDropAddressKind kind) =>
        Assert.Equal(new SuperDropTypedAddress(host, port, kind), SuperDropTypedAddress.Parse(typed));

    [Fact]
    public void BadAddressesAreNothing()
    {
        foreach (var text in new[] { "", "   ", "http://192.168.1.2", "192.168.1.2/x", "me@192.168.1.2", "192.168.1.2 :80", "an na.local", "192.168.1.256", "1.2.3", "1.2.3.4.5",
            "host:0", "host:65536", "host:", ":80", "host:80:80", "名前.local", "host:+80", "host:8 0", "\0", "2001:db8::2", "fe80::1:5000", "[2001:db8::2", "[2001:db8::2]x",
            "[not-an-address]", "[fe80::1%]", "-bad.local", "bad-.local", "a..b", ".local", "anna.local.", new string('a', 64) + ".local",
            string.Join('.', Enumerable.Repeat("abcdefghi", 26)), "01.2.3.4"})
            Assert.Null(SuperDropTypedAddress.Parse(text));
        Assert.Null(SuperDropTypedAddress.Parse(null));
    }

    [Fact]
    public void TheTextShowsThePortOnlyWhenItIsNotTheDefault()
    {
        Assert.Equal("10.0.0.5:5000", SuperDropTypedAddress.Parse("10.0.0.5:5000")!.Text);
        Assert.Equal("10.0.0.5", SuperDropTypedAddress.Parse("10.0.0.5:45871")!.Text);
        Assert.Equal("[2001:db8::2]", SuperDropTypedAddress.Parse("[2001:db8::2]")!.Text);
        Assert.Equal("127.0.0.1:45871", SuperDropTypedAddress.Parse("127.0.0.1")!.FullText);
    }

    [Fact]
    public void OwnAddressesAreOnlyOnesAnotherComputerCanUse()
    {
        var all = new[] { ("Wi-Fi", "192.168.1.23"), ("Ethernet", "10.0.0.4"), ("Loopback", "127.0.0.1"), ("Ethernet 2", "169.254.3.4"), ("Wi-Fi", "192.168.1.23"), ("X", "fe80::1"), ("Y", "0.0.0.0") };
        Assert.Equal(["10.0.0.4", "192.168.1.23"], SuperDropLocalAddresses.Choose(all));
        Assert.Empty(SuperDropLocalAddresses.Choose([("Loopback", "127.0.0.1")]));
        Assert.Null(SuperDropLocalAddresses.Text([], 45871));
        Assert.Equal("192.168.1.23", SuperDropLocalAddresses.Text(["192.168.1.23"], 45871));
        Assert.Equal("192.168.1.23:50210, 10.0.0.4:50210", SuperDropLocalAddresses.Text(["192.168.1.23", "10.0.0.4"], 50210));
    }

    // ------------------------------------------------------------ the typed store

    private static SuperDropId Id(byte b) => SuperDropId.FromBytes(Enumerable.Repeat(b, 20).ToArray());
    private static readonly string Home = new('a', 32), Office = new('b', 32);
    private static readonly DateTimeOffset T0 = DateTimeOffset.FromUnixTimeSeconds(1_800_000_000);

    private static SuperDropTypedEntry Entry(byte b, string[]? networks = null, double age = 0) => new()
    {
        Id = Id(b), Name = "N" + b, OS = "win", Address = "10.0.0." + b, LastSeen = T0.AddSeconds(age), Networks = networks ?? [Home],
    };

    [Fact]
    public void TheTypedBookIsBoundedAndMergesTheNewerSighting()
    {
        var book = new SuperDropTypedBook();
        for (var i = 0; i < 40; i++) book.Remember(Entry((byte)i, age: i));
        Assert.Equal(32, book.Entries.Count);
        Assert.Null(book.Entry(Id(7)));
        Assert.NotNull(book.Entry(Id(8)));
        book.Remember(Entry(20, age: -50)); // an older sighting keeps the newer date
        Assert.Equal(T0.AddSeconds(20), book.Entry(Id(20))!.LastSeen);
        book.NoteSeen(Id(20), T0.AddSeconds(500));
        book.NoteSeen(Id(99), T0);
        Assert.Equal(T0.AddSeconds(500), book.Entry(Id(20))!.LastSeen);
        book.Forget(Id(20));
        Assert.Null(book.Entry(Id(20)));
    }

    [Fact]
    public void TheTypedBookIsLenient()
    {
        var good = new SuperDropTypedBook();
        good.Remember(Entry(1, [Home, "bad", Home, Office]));
        var json = good.ToJson().Replace("]}", ",{\"id\":\"nope\",\"address\":\"1.1.1.1\"},{\"id\":\"" + Id(2).Text + "\",\"address\":\"not an address\"},7]}");
        var book = SuperDropTypedBook.FromJson(json);
        Assert.Single(book.Entries);
        Assert.Equal([Home, Office], book.Entry(Id(1))!.Networks);
        Assert.Empty(SuperDropTypedBook.FromJson("junk").Entries);
        var files = new SuperDropMemoryFiles();
        var store = new SuperDropTypedStore(files);
        store.Update(b => b.Remember(Entry(3)));
        Assert.Single(store.Book().Entries);
    }

    [Fact]
    public void ARetryObeysTheModeTheTrustAndTheNetwork()
    {
        var e = Entry(1);
        string[] home = [Home];
        Assert.True(SuperDropTypedRetry.MayRetry(e, SuperDropVisibility.Everyone, false, home));
        foreach (var mode in new[] { SuperDropVisibility.Everyone, SuperDropVisibility.Trusted, SuperDropVisibility.Nobody })
            Assert.False(SuperDropTypedRetry.MayRetry(e, mode, true, [Office])); // a café never gets a line meant for the office
        Assert.False(SuperDropTypedRetry.MayRetry(e, SuperDropVisibility.Nobody, true, home));
        Assert.False(SuperDropTypedRetry.MayRetry(e, SuperDropVisibility.Trusted, false, home));
        Assert.True(SuperDropTypedRetry.MayRetry(e, SuperDropVisibility.Trusted, true, home));
        Assert.False(SuperDropTypedRetry.MayRetry(e, SuperDropVisibility.Everyone, true, []));
        Assert.False(SuperDropTypedRetry.MayRetry(Entry(2, []), SuperDropVisibility.Everyone, true, home));
        Assert.True(SuperDropTypedRetry.MayRetry(e, SuperDropVisibility.Everyone, false, [Office, Home]));
    }
}
