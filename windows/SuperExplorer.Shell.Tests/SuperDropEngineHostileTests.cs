using System.Security.Cryptography;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;
using Xunit.Abstractions;

namespace SuperExplorer.Shell.Tests;

/// <summary>A peer written by hand on the real line that breaks the rules: the engine closes the line, answers nothing it must not, and leaves nothing behind.</summary>
[Collection("SuperDropEngine")]
public class SuperDropEngineHostileTests(ITestOutputHelper output)
{
    private static SuperDropEntry File(string path, long size) => new(path, SuperDropEntryKind.File, size);
    private static SuperDropEntry Folder(string path) => new(path, SuperDropEntryKind.Folder);

    private static async Task<(RawPeer Peer, SuperDropMessage.Offer Offer)> OfferAsync(EngineNode to, IReadOnlyList<SuperDropEntry> entries, bool listToo = true, bool hello = true)
    {
        var peer = await RawPeer.ConnectAsync(to);
        if (hello) { await peer.SendHello(); await peer.ExpectAsync<SuperDropMessage.Hello>(); }
        var (offer, parts) = RawPeer.Offer(entries);
        await peer.Send(offer);
        if (listToo) foreach (var part in parts) await peer.Send(part);
        return (peer, offer);
    }

    private async Task AssertNothingLeftAsync(EngineNode node, int seconds = 10)
    {
        await EngineRig.WaitAsync(() => node.Engine.Incoming.All(i => i.IsFinished), "every incoming ends", seconds);
        await EngineRig.WaitAsync(() => EngineRig.Left(node.Inbox.Path).Count == 0, "the inbox is empty: " + string.Join(",", EngineRig.Left(node.Inbox.Path)), seconds);
    }

    [Fact]
    public async Task BytesBeforeTheAcceptCloseTheLineAndWriteNothing()
    {
        await using var rig = new EngineRig();
        var b = await rig.NodeAsync("B");
        var (peer, offer) = await OfferAsync(b, [File("a.txt", 3)]);
        await using var _ = peer;
        await b.NextQuestionAsync();
        await peer.Send(new SuperDropMessage.File(offer.Id, 0));
        await peer.SendData(0, [1, 2, 3]);
        Assert.True(await peer.ClosedAsync());
        await AssertNothingLeftAsync(b);
        Assert.Equal(SuperDropIncomingState.Failed, b.Questions[0].State);
    }

    [Fact]
    public async Task ADotDotInTheListClosesTheLineBeforeAnythingIsMade()
    {
        await using var rig = new EngineRig();
        var b = await rig.NodeAsync("B");
        foreach (var bad in new[] { "../evil.txt", "a/../../b", "/abs.txt", "a//b", "a/./b" })
        {
            var (peer, _) = await OfferAsync(b, [File(bad, 1)]);
            await using var __ = peer;
            Assert.True(await peer.ClosedAsync(), "closed for " + bad);
        }
        await AssertNothingLeftAsync(b);
    }

    [Fact]
    public async Task AWrongHashRemovesEverythingAndSaysChecksum()
    {
        await using var rig = new EngineRig();
        var b = await rig.NodeAsync("B");
        var (peer, offer) = await OfferAsync(b, [Folder("d"), File("d/a.txt", 3), File("d/b.txt", 3)]);
        await using var _ = peer;
        var q = await b.NextQuestionAsync();
        b.Engine.Answer(q.TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Test);
        await peer.ExpectAsync<SuperDropMessage.Accept>();
        await peer.Send(new SuperDropMessage.File(offer.Id, 1));
        await peer.SendData(0, "abc"u8.ToArray());
        await peer.Send(new SuperDropMessage.FileEnd(offer.Id, 1, Convert.ToHexStringLower(SHA256.HashData("abc"u8))));
        await peer.Send(new SuperDropMessage.File(offer.Id, 2));
        await peer.SendData(0, "abc"u8.ToArray());
        await peer.Send(new SuperDropMessage.FileEnd(offer.Id, 2, new string('0', 64)));
        var error = await peer.ExpectAsync<SuperDropMessage.Error>();
        Assert.Equal("checksum", error.Code);
        Assert.Equal(2, error.Index);
        await AssertNothingLeftAsync(b);
        Assert.Equal(SuperDropIncomingState.Failed, q.State);
    }

    [Fact]
    public async Task AWrongSizeOrAWrongIdOrAnOutOfOrderFileCloseTheLine()
    {
        await using var rig = new EngineRig();
        var b = await rig.NodeAsync("B");
        // a file that ends short
        {
            var (peer, offer) = await OfferAsync(b, [File("a.txt", 5)]);
            await using var _ = peer;
            b.Engine.Answer((await b.NextQuestionAsync()).TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Test);
            await peer.ExpectAsync<SuperDropMessage.Accept>();
            await peer.Send(new SuperDropMessage.File(offer.Id, 0));
            await peer.SendData(0, "abc"u8.ToArray());
            await peer.Send(new SuperDropMessage.FileEnd(offer.Id, 0, Convert.ToHexStringLower(SHA256.HashData("abc"u8))));
            Assert.Equal("size", (await peer.ExpectAsync<SuperDropMessage.Error>()).Code);
        }
        // a message with another transfer's id
        {
            var (peer, offer) = await OfferAsync(b, [File("a.txt", 5)], listToo: true);
            await using var _ = peer;
            b.Engine.Answer((await b.NextQuestionAsync(1)).TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Test);
            await peer.ExpectAsync<SuperDropMessage.Accept>();
            await peer.Send(new SuperDropMessage.File("ffffffffffffffffffffffffffffffff", 0));
            Assert.True(await peer.ClosedAsync());
        }
        // data out of order (an offset that is not the bytes so far)
        {
            var (peer, offer) = await OfferAsync(b, [File("a.txt", 9)]);
            await using var _ = peer;
            b.Engine.Answer((await b.NextQuestionAsync(2)).TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Test);
            await peer.ExpectAsync<SuperDropMessage.Accept>();
            await peer.Send(new SuperDropMessage.File(offer.Id, 0));
            await peer.SendData(4, "abc"u8.ToArray());
            Assert.True(await peer.ClosedAsync());
        }
        // a file that is not the next one
        {
            var (peer, offer) = await OfferAsync(b, [File("a.txt", 1), File("b.txt", 1)]);
            await using var _ = peer;
            b.Engine.Answer((await b.NextQuestionAsync(3)).TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Test);
            await peer.ExpectAsync<SuperDropMessage.Accept>();
            await peer.Send(new SuperDropMessage.File(offer.Id, 1));
            Assert.True(await peer.ClosedAsync());
        }
        await AssertNothingLeftAsync(b);
    }

    [Fact]
    public async Task ASilentPeerIsClosedAfterTheHelloTimeoutAndAnAnswerlessOfferStays()
    {
        await using var rig = new EngineRig();
        var b = await rig.NodeAsync("B", timings: new SuperDropEngineTimings { Hello = TimeSpan.FromMilliseconds(700) });
        await using (var silent = await RawPeer.ConnectAsync(b))
        {
            Assert.True(await silent.ClosedAsync(10), "a line that says nothing is closed");
        }
        await using (var hello = await RawPeer.ConnectAsync(b))
        {
            await hello.SendHello();
            Assert.True(await hello.ClosedAsync(10), "a line that never offers is closed");
        }
        Assert.Empty(b.Questions);
    }

    [Fact]
    public async Task DuplicateMembersAndUnknownTypesAndBadFramesCloseTheLineWithoutAnAnswer()
    {
        await using var rig = new EngineRig();
        var b = await rig.NodeAsync("B");
        foreach (var json in new[]
        {
            "{\"t\":\"hello\",\"t\":\"hello\",\"v\":[1],\"name\":\"x\",\"os\":\"windows\"}",
            "{\"t\":\"hello\",\"v\":[1],\"name\":\"x\",\"name\":\"y\",\"os\":\"windows\"}",
            "{\"t\":\"nonsense\"}",
            "[1,2]",
            "not json",
        })
        {
            await using var peer = await RawPeer.ConnectAsync(b);
            await peer.SendJson(json);
            var first = await peer.ReadAsync(10);
            Assert.True(first is null or SuperDropMessage.Hello, "at most its own hello, no error message");
            if (first is not null) Assert.True(await peer.ClosedAsync());
        }
        // a duplicate member inside the offer
        {
            await using var peer = await RawPeer.ConnectAsync(b);
            await peer.SendHello();
            await peer.ExpectAsync<SuperDropMessage.Hello>();
            await peer.SendJson("{\"t\":\"offer\",\"id\":\"0123456789abcdef0123456789abcdef\",\"id\":\"0123456789abcdef0123456789abcdef\",\"count\":1,\"folders\":0,\"size\":1,\"top\":1,\"items\":[{\"name\":\"a\"}]}");
            Assert.True(await peer.ClosedAsync());
        }
        // a frame with a length over every limit, and an unknown frame type
        foreach (var raw in new[] { new byte[] { 0x7F, 0xFF, 0xFF, 0xFF, 1 }, new byte[] { 0, 0, 0, 2, 9, 1 } })
        {
            await using var peer = await RawPeer.ConnectAsync(b);
            await peer.Line.WriteAsync(raw);
            Assert.True(await peer.ClosedAsync());
        }
        Assert.Empty(b.Questions);
        await AssertNothingLeftAsync(b);
    }

    [Fact]
    public async Task AFifthLineIsClosedAtOnceWithoutAMessage()
    {
        await using var rig = new EngineRig();
        var b = await rig.NodeAsync("B");
        var held = new List<RawPeer>();
        try
        {
            for (var i = 0; i < SuperDropEngine.MaxIncomingLines; i++)
            {
                var peer = await RawPeer.ConnectAsync(b);
                held.Add(peer);
                await peer.SendHello();
                await peer.ExpectAsync<SuperDropMessage.Hello>();
            }
            await using var fifth = await RawPeer.ConnectAsync(b);
            try { await fifth.SendHello(); } catch (SuperDropTlsException) { }
            SuperDropMessage? got = null;
            try { got = await fifth.ReadAsync(5); } catch (SuperDropTlsException) { }
            Assert.Null(got); // closed: not even a hello of its own
            // one of the four goes: a new one is let in again
            held[0].Line.Abort();
            await EngineRig.WaitAsync(() => b.Engine.IncomingLineCount < SuperDropEngine.MaxIncomingLines, "the engine noticed the line is gone");
            await using var again = await RawPeer.ConnectAsync(b);
            await again.SendHello();
            await again.ExpectAsync<SuperDropMessage.Hello>();
        }
        finally { foreach (var p in held) await p.DisposeAsync(); }
    }

    [Fact]
    public async Task OnlyOneOfferPerLineAndAListThatDisagreesWithTheOfferCloseTheLine()
    {
        await using var rig = new EngineRig();
        var b = await rig.NodeAsync("B");
        // a second offer on the same line
        {
            var (peer, offer) = await OfferAsync(b, [File("a.txt", 1)]);
            await using var _ = peer;
            await peer.Send(offer);
            Assert.True(await peer.ClosedAsync());
        }
        // an offer that says 2 files over a list of one
        {
            await using var peer = await RawPeer.ConnectAsync(b);
            await peer.SendHello();
            await peer.ExpectAsync<SuperDropMessage.Hello>();
            var (offer, parts) = RawPeer.Offer([File("a.txt", 1)], "11111111111111111111111111111111", declaredSize: 99);
            await peer.Send(offer);
            foreach (var part in parts) await peer.Send(part);
            Assert.True(await peer.ClosedAsync());
        }
        await AssertNothingLeftAsync(b);
    }
}

[Collection("SuperDropEngine")]
public class SuperDropEngineWorkersTests
{
    [Fact]
    public async Task ABadHashAmongManySmallFilesIsBlamedOnTheRightOneAndNothingStays()
    {
        await using var rig = new EngineRig();
        var b = await rig.NodeAsync("B");
        await using var peer = await RawPeer.ConnectAsync(b);
        await peer.SendHello();
        await peer.ExpectAsync<SuperDropMessage.Hello>();
        const int count = 400, bad = 301;
        var entries = Enumerable.Range(0, count).Select(i => new SuperDropEntry($"f{i:D4}.txt", SuperDropEntryKind.File, 10 + i % 90)).ToList();
        var (offer, parts) = RawPeer.Offer(entries);
        await peer.Send(offer);
        foreach (var part in parts) await peer.Send(part);
        var q = await b.NextQuestionAsync();
        b.Engine.Answer(q.TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Test);
        await peer.ExpectAsync<SuperDropMessage.Accept>();
        for (var i = 0; i < count; i++)
        {
            var data = Enumerable.Range(0, (int)entries[i].Size).Select(n => (byte)(n + i)).ToArray();
            await peer.Send(new SuperDropMessage.File(offer.Id, i));
            await peer.SendData(0, data);
            var hash = Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(data));
            await peer.Send(new SuperDropMessage.FileEnd(offer.Id, i, i == bad ? new string('0', 64) : hash));
        }
        var error = await peer.ExpectAsync<SuperDropMessage.Error>();
        Assert.Equal("checksum", error.Code);
        Assert.Equal(bad, error.Index);
        await EngineRig.WaitAsync(() => q.IsFinished, "ends", 20);
        await EngineRig.WaitAsync(() => EngineRig.Left(b.Inbox.Path).Count == 0, "nothing stays: " + string.Join(",", EngineRig.Left(b.Inbox.Path).Take(5)), 20);
    }

    [Fact]
    public async Task ACancelWhileWorkersAreStillFinishingFilesRemovesEverything()
    {
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A");
        var b = await rig.NodeAsync("B");
        var fx = rig.Folder();
        for (var i = 0; i < 1500; i++) fx.File($"d/f{i:D4}.txt", new string('x', 1000 + i % 500));
        var sent = a.Send(b, fx.At("d"));
        var q = await b.NextQuestionAsync();
        b.Engine.Answer(q.TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Test);
        await EngineRig.WaitAsync(() => q.FilesDone > 200, "workers are busy", 60);
        b.Engine.Cancel(q.TransferId);
        await EngineRig.WaitAsync(() => q.IsFinished && sent.IsFinished, "both end", 30);
        await Task.Delay(500);
        Assert.Empty(EngineRig.Left(b.Inbox.Path));
    }
}
