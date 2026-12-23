using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;

namespace SuperExplorer.Shell.Tests;

/// <summary>§14 through the engine: six digits on both sides, trust only when both pressed, with the key of the line.</summary>
[Collection("SuperDropEngine")]
public class SuperDropEnginePairingTests
{
    private static async Task<SuperDropPairingInfo> PairingOf(EngineNode node, bool incoming, int seconds = 20)
    {
        await EngineRig.WaitAsync(() => node.Engine.Pairings.Any(p => p.Incoming == incoming && p.Code is not null), $"{node.Name}: a pairing with a code", seconds);
        return node.Engine.Pairings.First(p => p.Incoming == incoming && p.Code is not null);
    }

    [Fact]
    public async Task APairingRidesWithTheFileBothSeeTheSameCodeAndBothPressingTrustsWithTheKey()
    {
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A");
        var b = await rig.NodeAsync("B");
        var fx = rig.Folder();
        var sent = a.Send(b, fx.File("x.txt", "x"));
        var q = await b.NextQuestionAsync();
        var mine = await PairingOf(a, incoming: false);
        var theirs = await PairingOf(b, incoming: true);
        Assert.Equal(mine.Code, theirs.Code);
        Assert.Matches(@"^\d{3} \d{3}$", mine.Code);
        Assert.Same(theirs, q.Pairing);
        // the file and the trust are independent: the file goes first
        b.Engine.Answer(q.TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Test);
        await EngineRig.WaitAsync(() => sent.State == SuperDropOutgoingState.Sent && q.State == SuperDropIncomingState.Saved, "the file arrived");
        Assert.False(a.Trust.Book().IsTrusted(b.Id));
        // the pairing outlives the transfer: pressed afterwards, both are still trusted
        a.Engine.PairingPress(mine.Id, true);
        await EngineRig.WaitAsync(() => mine.MyPress == true, "A pressed");
        Assert.True(mine.NeedsPress == false && theirs.NeedsPress);
        Assert.False(b.Trust.Book().IsTrusted(a.Id), "one press is not trust");
        b.Engine.PairingPress(theirs.Id, true);
        await EngineRig.WaitAsync(() => mine.Result?.Kind == SuperDropPairingResultKind.Trusted && theirs.Result?.Kind == SuperDropPairingResultKind.Trusted, "both trusted");
        Assert.True(a.Trust.Book().IsTrusted(b.Id));
        Assert.True(b.Trust.Book().IsTrusted(a.Id));
        // §14.12: the key of the authenticated line is stored and hashes to the ID
        Assert.NotNull(a.Trust.Book().TrustedEntry(b.Id)!.Key);
        Assert.Equal(b.Id, SuperDropId.FromPublicKey(a.Trust.Book().TrustedEntry(b.Id)!.Key!));
        Assert.Equal("B is now a computer you trust.", mine.Sentence);
    }

    [Fact]
    public async Task TrustWithNoFileAndADontMatchOnEitherSideTrustsNothing()
    {
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A");
        var b = await rig.NodeAsync("B");
        var (mine, sentence) = await a.Engine.StartTrustAsync(b.Id);
        Assert.NotNull(mine);
        Assert.Null(sentence);
        Assert.True(mine!.Alone);
        var theirs = await PairingOf(b, incoming: true);
        Assert.True(theirs.Alone);
        Assert.Equal(mine.Code ?? (await PairingOf(a, false)).Code, theirs.Code);
        Assert.Empty(b.Questions); // never a transfer
        b.Engine.PairingPress(theirs.Id, false);
        await EngineRig.WaitAsync(() => mine.Result is not null && theirs.Result is not null, "both end");
        Assert.Equal(SuperDropPairingResultKind.Rejected, theirs.Result!.Value.Kind);
        Assert.True(theirs.Result.Value.ByMe);
        Assert.Equal(SuperDropPairingResultKind.Rejected, mine.Result!.Value.Kind);
        Assert.Contains("The codes don’t match", mine.Sentence);
        Assert.False(a.Trust.Book().IsTrusted(b.Id));
        Assert.False(b.Trust.Book().IsTrusted(a.Id));
        // the other way round: the initiator says no
        var (second, _) = await a.Engine.StartTrustAsync(b.Id);
        await EngineRig.WaitAsync(() => b.Engine.Pairings.Any(p => p.Code is not null) && second!.Code is not null, "second code");
        a.Engine.PairingPress(second!.Id, false);
        await EngineRig.WaitAsync(() => second.Result is not null, "ends");
        Assert.Equal(SuperDropPairingResultKind.Rejected, second.Result!.Value.Kind);
        Assert.False(a.Trust.Book().IsTrusted(b.Id));
        Assert.False(b.Trust.Book().IsTrusted(a.Id));
    }

    [Fact]
    public async Task ASideThatAlreadyTrustsOnlyNeedsTheOtherSidesYes()
    {
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A");
        var b = await rig.NodeAsync("B");
        // B trusts A already; A does not trust B
        b.Trust.Update(book => book.Trust(a.Id, "A", DateTimeOffset.UtcNow));
        var fx = rig.Folder();
        a.Send(b, fx.File("x.txt"));
        var mine = await PairingOf(a, incoming: false);
        var theirs = await PairingOf(b, incoming: true);
        await EngineRig.WaitAsync(() => theirs.MyPress == true, "B said yes by itself");
        Assert.True(mine.NeedsPress);
        a.Engine.PairingPress(mine.Id, true);
        await EngineRig.WaitAsync(() => mine.Result?.Kind == SuperDropPairingResultKind.Trusted, "trusted");
        await EngineRig.WaitAsync(() => theirs.Result?.Kind == SuperDropPairingResultKind.Trusted, "B finished too");
        Assert.True(a.Trust.Book().IsTrusted(b.Id));
        Assert.NotNull(b.Trust.Book().TrustedEntry(a.Id)!.Key); // the key is added to the entry that was there
    }

    [Fact]
    public async Task TwoMinutesWithoutAnAnswerTrustNothing()
    {
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A", timings: new SuperDropEngineTimings { Pairing = TimeSpan.FromSeconds(1) });
        var b = await rig.NodeAsync("B");
        var (mine, _) = await a.Engine.StartTrustAsync(b.Id);
        await EngineRig.WaitAsync(() => mine!.Result is not null, "times out", 15);
        Assert.Equal(SuperDropPairingResultKind.TimedOut, mine!.Result!.Value.Kind);
        Assert.Equal("Trusting B timed out. Nothing was trusted.", mine.Sentence);
        var theirs = b.Engine.Pairings.FirstOrDefault();
        await EngineRig.WaitAsync(() => b.Engine.Pairings.Count == 0, "the other side ends too");
        Assert.False(a.Trust.Book().IsTrusted(b.Id));
        Assert.False(b.Trust.Book().IsTrusted(a.Id));
    }

    [Fact]
    public async Task ALookalikeIsFlaggedAndBlockDuringAQuestionEndsItAtOnce()
    {
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("Office PC");
        var twin = await rig.NodeAsync("Office PC");
        var b = await rig.NodeAsync("B");
        b.Trust.Update(book => book.Trust(a.Id, "Office PC", DateTimeOffset.UtcNow));
        var fx = rig.Folder();
        var sent = twin.Send(b, fx.File("x.txt"));
        var q = await b.NextQuestionAsync();
        Assert.Equal("Office PC", q.LookalikeOf);
        var theirs = await PairingOf(b, incoming: true);
        Assert.Equal("Office PC", theirs.LookalikeOf);
        // Block while the question and the pairing are open
        b.Trust.Update(book => book.Block(twin.Id, "Office PC", DateTimeOffset.UtcNow));
        b.Engine.Forget(twin.Id);
        await EngineRig.WaitAsync(() => q.IsFinished && theirs.Result is not null && sent.IsFinished, "everything ends");
        Assert.NotEqual(SuperDropPairingResultKind.Trusted, theirs.Result!.Value.Kind);
        Assert.False(b.Trust.Book().IsTrusted(twin.Id));
        Assert.Empty(EngineRig.Left(b.Inbox.Path));
        // and a blocked computer is never trusted by a pairing that is still on the line
        Assert.False(b.Engine.Pairings.Any());
    }

    [Fact]
    public async Task AComputerThatDidNotSayPairIsNeverAskedAndAPairMessageFromItEndsTheLine()
    {
        await using var rig = new EngineRig();
        var b = await rig.NodeAsync("B");
        await using var peer = await RawPeer.ConnectAsync(b);
        await peer.SendHello(pair: false);
        await peer.ExpectAsync<SuperDropMessage.Hello>();
        await peer.Send(new SuperDropMessage.Pair(new string('a', 64), true));
        Assert.True(await peer.ClosedAsync());
        Assert.Empty(b.Engine.Pairings);
        Assert.Empty(b.Questions);
    }
}
