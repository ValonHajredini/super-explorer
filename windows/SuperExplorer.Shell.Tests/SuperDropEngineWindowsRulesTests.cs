using System.Security.Cryptography;
using System.Text;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;

namespace SuperExplorer.Shell.Tests;

/// <summary>What a Windows receiver does with what a Mac sends (§11, §12.9, §10): names, the Mark of the Web, dates, flags, and the stream that keeps the rest.</summary>
[Collection("SuperDropEngine")]
public class SuperDropEngineWindowsRulesTests
{
    private static SuperDropEntry File(string path, long size, SuperDropMacData? mac = null) => new(path, SuperDropEntryKind.File, size, null, mac);

    private static async Task SendAllAsync(RawPeer peer, SuperDropMessage.Offer offer, IReadOnlyList<(int Index, byte[] Data)> files)
    {
        foreach (var (index, data) in files)
        {
            await peer.Send(new SuperDropMessage.File(offer.Id, index));
            if (data.Length > 0) await peer.SendData(0, data);
            await peer.Send(new SuperDropMessage.FileEnd(offer.Id, index, Convert.ToHexStringLower(SHA256.HashData(data))));
        }
        await peer.Send(new SuperDropMessage.Done(offer.Id));
    }

    [Fact]
    public async Task NamesAreWrittenByWindowsRulesAndBothSidesAreToldWhichChanged()
    {
        await using var rig = new EngineRig();
        var b = await rig.NodeAsync("B");
        await using var peer = await RawPeer.ConnectAsync(b);
        await peer.SendHello("Mac", "mac");
        await peer.ExpectAsync<SuperDropMessage.Hello>();
        var entries = new[] { File("CON.txt", 1), File("a?b.txt", 1), File("Dup.txt", 1), File("dup.txt", 1), File("fine.txt", 1) };
        var (offer, parts) = RawPeer.Offer(entries);
        await peer.Send(offer);
        foreach (var part in parts) await peer.Send(part);
        var q = await b.NextQuestionAsync();
        await EngineRig.WaitAsync(() => q.NamesChanged is not null, "the card knows names will change");
        Assert.Equal(3, q.NamesChanged!.Count); // CON.txt, a?b.txt and the second Dup
        b.Engine.Answer(q.TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Test);
        await peer.ExpectAsync<SuperDropMessage.Accept>();
        await SendAllAsync(peer, offer, Enumerable.Range(0, 5).Select(i => (i, new[] { (byte)('0' + i) })).ToList());
        var saved = await peer.ExpectAsync<SuperDropMessage.Saved>();
        Assert.Equal(3, saved.Names!.Count);
        Assert.Contains(saved.Names.Changes, c => c.From == "CON.txt" && c.To == "CON_.txt");
        Assert.Contains(saved.Names.Changes, c => c.From == "a?b.txt" && c.To == "a_b.txt");
        Assert.Equal(new[] { "a_b.txt", "CON_.txt", "Dup.txt", "dup 2.txt", "fine.txt" }.Order().ToList(), EngineRig.Left(b.Inbox.Path).Order().ToList());
        Assert.Equal(5, q.SavedPaths.Count);
    }

    [Fact]
    public async Task DatesFlagsAndMacDataAreKeptTheWayWindowsKeepsThem()
    {
        await using var rig = new EngineRig();
        var b = await rig.NodeAsync("B");
        await using var peer = await RawPeer.ConnectAsync(b);
        await peer.SendHello("Mac", "mac");
        await peer.ExpectAsync<SuperDropMessage.Hello>();
        var modified = new DateTimeOffset(2021, 3, 4, 5, 6, 7, TimeSpan.Zero).ToUnixTimeMilliseconds();
        var created = new DateTimeOffset(2020, 1, 2, 3, 4, 5, TimeSpan.Zero).ToUnixTimeMilliseconds();
        var mac = new SuperDropMacData
        {
            Created = created, Modified = modified, Mode = 0x1ED, Flags = SuperDropMacData.Hidden | SuperDropMacData.Locked,
            Small = new Dictionary<string, byte[]> { ["com.apple.metadata:_kMDItemUserTags"] = [1, 2, 3] },
        };
        var (offer, parts) = RawPeer.Offer([File("m.txt", 3, mac), File("plain.txt", 2)]);
        await peer.Send(offer);
        foreach (var part in parts) await peer.Send(part);
        var q = await b.NextQuestionAsync();
        b.Engine.Answer(q.TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Test);
        await peer.ExpectAsync<SuperDropMessage.Accept>();
        await SendAllAsync(peer, offer, new List<(int, byte[])> { (0, "abc"u8.ToArray()), (1, "hi"u8.ToArray()) });
        await peer.ExpectAsync<SuperDropMessage.Saved>();
        var path = Path.Combine(b.Inbox.Path, "m.txt");
        var info = new FileInfo(path);
        Assert.Equal(modified, new DateTimeOffset(info.LastWriteTimeUtc, TimeSpan.Zero).ToUnixTimeMilliseconds());
        Assert.True(info.Attributes.HasFlag(FileAttributes.Hidden));
        Assert.True(info.Attributes.HasFlag(FileAttributes.ReadOnly));
        Assert.Contains("ZoneId=3", System.IO.File.ReadAllText(path + ":Zone.Identifier"));
        var stream = SuperDropMacStream.Decode(Encoding.UTF8.GetBytes(System.IO.File.ReadAllText(path + ":superdrop.mac")))!;
        Assert.Equal(0x1ED, stream.Mac.Mode);
        Assert.Equal(new byte[] { 1, 2, 3 }, stream.Values["com.apple.metadata:_kMDItemUserTags"]);
        Assert.False(System.IO.File.Exists(Path.Combine(b.Inbox.Path, "plain.txt:superdrop.mac")), "a plain file gets no stream");
        // the stream goes back as it came when this computer sends the file on (§12.9)
        var c = await rig.NodeAsync("C");
        var sent = b.Send(c, path);
        var qc = await c.NextQuestionAsync();
        c.Engine.Answer(qc.TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Test);
        await EngineRig.WaitAsync(() => sent.IsFinished && qc.IsFinished, "forwarded");
        Assert.Equal(SuperDropOutgoingState.Sent, sent.State);
        var back = SuperDropMacStream.Decode(Encoding.UTF8.GetBytes(System.IO.File.ReadAllText(Path.Combine(c.Inbox.Path, "m.txt") + ":superdrop.mac")))!;
        Assert.Equal(0x1ED, back.Mac.Mode);
        Assert.Equal(new byte[] { 1, 2, 3 }, back.Values["com.apple.metadata:_kMDItemUserTags"]);
        var attributes = new FileInfo(Path.Combine(c.Inbox.Path, "m.txt")).Attributes; // hidden and read-only travel as the file's own state, not in the stream
        Assert.True(attributes.HasFlag(FileAttributes.Hidden) && attributes.HasFlag(FileAttributes.ReadOnly));
    }

    [Fact]
    public async Task ALinkArrivesAsAnEmptyFileWithTheTargetInTheStream()
    {
        await using var rig = new EngineRig();
        var b = await rig.NodeAsync("B");
        await using var peer = await RawPeer.ConnectAsync(b);
        await peer.SendHello("Mac", "mac");
        await peer.ExpectAsync<SuperDropMessage.Hello>();
        var entries = new SuperDropEntry[]
        {
            new("D", SuperDropEntryKind.Folder), new("D/real.txt", SuperDropEntryKind.File, 1), new("D/link", SuperDropEntryKind.Link, 0, "real.txt"),
        };
        var (offer, parts) = RawPeer.Offer(entries);
        await peer.Send(offer);
        foreach (var part in parts) await peer.Send(part);
        var q = await b.NextQuestionAsync();
        b.Engine.Answer(q.TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Test);
        await peer.ExpectAsync<SuperDropMessage.Accept>();
        await SendAllAsync(peer, offer, new List<(int, byte[])> { (1, "x"u8.ToArray()) });
        await peer.ExpectAsync<SuperDropMessage.Saved>();
        var link = Path.Combine(b.Inbox.Path, "D", "link");
        Assert.Equal(0, new FileInfo(link).Length);
        Assert.False(new FileInfo(link).Attributes.HasFlag(FileAttributes.ReparsePoint));
        Assert.Equal("real.txt", SuperDropMacStream.Decode(Encoding.UTF8.GetBytes(System.IO.File.ReadAllText(link + ":superdrop.mac")))!.Link);
    }

    [Fact]
    public async Task OneQuestionAtATimePerSenderUntilItIsAccepted()
    {
        await using var rig = new EngineRig();
        var b = await rig.NodeAsync("B");
        using var identity = SuperDropIdentity.Generate();
        await using var first = await RawPeer.ConnectAsync(b, identity);
        await first.SendHello();
        await first.ExpectAsync<SuperDropMessage.Hello>();
        var (offer, parts) = RawPeer.Offer([File("a.txt", 1)], "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa");
        await first.Send(offer);
        foreach (var part in parts) await first.Send(part);
        var q1 = await b.NextQuestionAsync();
        // the same computer asks again on another line: busy, and no second card
        await using var second = await RawPeer.ConnectAsync(b, identity);
        await second.SendHello();
        await second.ExpectAsync<SuperDropMessage.Hello>();
        var (offer2, parts2) = RawPeer.Offer([File("b.txt", 1)], "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb");
        await second.Send(offer2);
        foreach (var part in parts2) await second.Send(part);
        var decline = await second.ExpectAsync<SuperDropMessage.Decline>();
        Assert.Equal(SuperDropDeclineReason.Busy, decline.Reason);
        Assert.Null(decline.Wait);
        Assert.Single(b.Questions);
        // once the first is accepted, the second may be asked and received side by side
        b.Engine.Answer(q1.TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Test);
        await first.ExpectAsync<SuperDropMessage.Accept>();
        await using var third = await RawPeer.ConnectAsync(b, identity);
        await third.SendHello();
        await third.ExpectAsync<SuperDropMessage.Hello>();
        var (offer3, parts3) = RawPeer.Offer([File("c.txt", 1)], "cccccccccccccccccccccccccccccccc");
        await third.Send(offer3);
        foreach (var part in parts3) await third.Send(part);
        var q3 = await b.NextQuestionAsync(1);
        Assert.Equal(SuperDropIncomingState.Asking, q3.State);
    }
}
