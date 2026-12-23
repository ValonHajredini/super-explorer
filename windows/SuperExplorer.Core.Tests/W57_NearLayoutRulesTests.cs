using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Core.Tests;

public class W57_NearLayoutRulesTests
{
    private static SuperDropId Id(byte seed) => SuperDropId.FromBytes(Enumerable.Repeat(seed, 20).ToArray())!;

    [Fact]
    public void AComputerPlacedByHandIsDrawnWhereTheHandPutItWhateverTheLayoutSays()
    {
        var book = new SuperDropPeerBook(Id(255));
        var a = Id(1);
        var b = Id(2);
        book.Placements = new Dictionary<SuperDropId, SuperDropPlacement> { [a] = new(0.25, 1.0) };
        book.Upsert(SuperDropHello.Create(a, "A", SuperDropOS.Mac));
        book.Upsert(SuperDropHello.Create(b, "B", SuperDropOS.Mac));
        book.SetLayoutPlaces(new Dictionary<SuperDropId, SuperDropPlacement> { [a] = new(0.75, 2.0), [b] = new(0.5, 1.5) });
        Assert.Equal(new SuperDropPlacement(0.25, 1.0), book.Peer(a)!.ShownPlace);   // by hand: never moved by the layout
        Assert.Equal(new SuperDropPlacement(0.5, 1.5), book.Peer(b)!.ShownPlace);    // not placed: the layout
    }
}
