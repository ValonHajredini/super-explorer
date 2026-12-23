using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Core.Tests;

public class SuperDropArrangementTests
{
    private static SuperDropPlacement P(System.Text.Json.JsonElement e) => new(e.GetProperty("angle").GetDouble(), e.GetProperty("distance").GetDouble());
    private static List<SuperDropPoint> Points(SuperDropArrangement a, System.Text.Json.JsonElement list) => list.EnumerateArray().Select(x => a.Point(P(x))).ToList();

    [Fact]
    public void EveryPointVector()
    {
        foreach (var v in SuperDropSamples.Section("placements.json", "points"))
        {
            var pt = new SuperDropArrangement(v.GetProperty("shrink").GetDouble()).Point(P(v));
            Assert.Equal(v.GetProperty("point")[0].GetDouble(), pt.X, 2);
            Assert.Equal(v.GetProperty("point")[1].GetDouble(), pt.Y, 2);
        }
    }

    [Fact]
    public void EverySettleVector()
    {
        foreach (var v in SuperDropSamples.Section("placements.json", "settle"))
        {
            var a = new SuperDropArrangement(v.GetProperty("shrink").GetDouble());
            var got = a.Settle(P(v.GetProperty("drop")), Points(a, v.GetProperty("others")));
            var want = P(v.GetProperty("settled"));
            Assert.True(want == got, $"{v.GetProperty("name").GetString()}: wanted {want}, got {got}");
        }
    }

    [Fact]
    public void EverySlotVector()
    {
        foreach (var v in SuperDropSamples.Section("placements.json", "slots"))
        {
            var a = new SuperDropArrangement();
            var taken = v.GetProperty("taken").EnumerateArray().Select(x => x.GetInt32()).ToHashSet();
            Assert.Equal(v.GetProperty("next").GetInt32(), a.NextFreeSlot(taken, Points(a, v.GetProperty("placed"))));
        }
    }

    [Fact]
    public void EveryClampVector()
    {
        foreach (var v in SuperDropSamples.Section("placements.json", "clamp"))
        {
            var got = new SuperDropArrangement().Clamped(P(v));
            Assert.True(P(v.GetProperty("clamped")) == got);
        }
    }

    [Fact]
    public void APointAndItsPlaceAreTheSameThing()
    {
        var a = new SuperDropArrangement();
        var p = new SuperDropPlacement(0.3, 1.7);
        var back = a.PlacementAt(a.Point(p));
        Assert.Equal(p.Angle, back.Angle, 3);
        Assert.Equal(p.Distance, back.Distance, 3);
    }

    private static SuperDropId Id(byte b) => SuperDropId.FromBytes(Enumerable.Repeat(b, 20).ToArray());

    [Fact]
    public void AHandPlacedComputerLeavesItsSlotAndTheNextSkipsItsSpot()
    {
        var me = Id(255);
        var book = new SuperDropPeerBook(me);
        var a = Id(1);
        var b = Id(2);
        book.Placements = new Dictionary<SuperDropId, SuperDropPlacement> { [a] = new(0.25, 1.0) }; // slot 0's own place
        book.Upsert(SuperDropHello.Create(a, "A", SuperDropOS.Mac));
        book.Upsert(SuperDropHello.Create(b, "B", SuperDropOS.Mac));
        Assert.Equal(new SuperDropPlacement(0.25, 1.0), book.Peer(a)!.Placement);
        Assert.Equal(1, book.Peer(b)!.Slot);
        book.ResetPlacements();
        Assert.Null(book.Peer(a)!.Placement);
        Assert.NotEqual(book.Peer(a)!.Slot, book.Peer(b)!.Slot);
    }

    [Fact]
    public void TheBookIsBoundedAndForgetsTheOneUnseenLongest()
    {
        var book = new SuperDropArrangementBook();
        for (var i = 0; i < 520; i++)
            book.NoteSeen(SuperDropId.FromBytes(Enumerable.Range(0, 20).Select(x => (byte)(x == 0 ? i & 255 : x == 1 ? i >> 8 : 0)).ToArray()), DateTimeOffset.FromUnixTimeSeconds(1000 + i), "win", null);
        Assert.Equal(500, book.Entries.Count);
        Assert.Equal(DateTimeOffset.FromUnixTimeSeconds(1020), book.Entries.Min(e => e.Seen));
    }

    [Fact]
    public void AStoreWithDamageKeepsTheGoodEntries()
    {
        var good = Id(7);
        var json = "{\"entries\":[{\"id\":\"" + good.Text + "\",\"placement\":{\"angle\":1.25,\"distance\":9},\"seen\":100,\"os\":\"win\",\"model\":\"Laptop\"},"
            + "{\"id\":\"nope\"},5,{\"id\":\"" + Id(8).Text + "\",\"placement\":{\"angle\":\"x\",\"distance\":1},\"seen\":1}]}";
        var book = SuperDropArrangementBook.FromJson(json);
        Assert.Equal(2, book.Entries.Count);
        Assert.Equal(new SuperDropPlacement(0.25, 3.0), book.PlacementOf(good));
        Assert.Null(book.PlacementOf(Id(8)));
        Assert.Empty(SuperDropArrangementBook.FromJson("not json").Entries);
        var again = SuperDropArrangementBook.FromJson(book.ToJson());
        Assert.Equal(2, again.Entries.Count);
        Assert.Equal("Laptop", again.Entry(good)!.Model);
        book.ResetPlacements();
        Assert.Empty(book.Placements);
    }

    [Fact]
    public void TheProfileCleansAndCutsAndTheEmptyNameMeansTheComputerName()
    {
        var id = Id(3);
        Assert.Null(new SuperDropProfile("  \u202e ").Name);
        Assert.Equal("OFFICE-PC", new SuperDropProfile(null, "bogus").EffectiveName(" OFFICE-PC ", id));
        Assert.Equal("Computer " + id.Short, new SuperDropProfile().EffectiveName("", id));
        Assert.Equal("Me", new SuperDropProfile("Me", "Pink").EffectiveName("x", id));
        Assert.Equal("pink", SuperDropProfile.FromJson(new SuperDropProfile("Me", "Pink").ToJson()).Colour);
        Assert.Null(SuperDropProfile.FromJson("[1]").Name);
        Assert.True(SuperDropProfile.IsAtLimit(new string('a', 63)));
        Assert.False(SuperDropProfile.IsAtLimit(new string('a', 62)));
    }

    [Fact]
    public void LastSeenSaysWhenAndNeverFromTheFuture()
    {
        var now = DateTimeOffset.UnixEpoch.AddDays(10);
        Assert.Equal("Last seen 2 hours ago", SuperDropLastSeen.Text(now.AddHours(-2), now));
        Assert.Equal("Last seen just now", SuperDropLastSeen.Text(now.AddHours(5), now));
    }
}
