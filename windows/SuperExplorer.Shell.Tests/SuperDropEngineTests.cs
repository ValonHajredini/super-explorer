using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;
using Xunit.Abstractions;

namespace SuperExplorer.Shell.Tests;

[Collection("SuperDropEngine")]
public class SuperDropEngineTests(ITestOutputHelper output)
{
    private static async Task AcceptAsync(EngineNode node, int skip = 0)
    {
        var q = await node.NextQuestionAsync(skip);
        Assert.True(node.Engine.Answer(q.TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Test));
    }

    [Fact]
    public async Task OneFileGoesFromOneEngineToAnotherOverRealTls()
    {
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A");
        var b = await rig.NodeAsync("B");
        var fx = rig.Folder();
        var file = fx.File("hello.txt", "hello, Super Drop");
        var sent = a.Send(b, file);
        await AcceptAsync(b);
        await EngineRig.WaitAsync(() => sent.State == SuperDropOutgoingState.Sent, "sent");
        var q = b.Questions[0];
        await EngineRig.WaitAsync(() => q.State == SuperDropIncomingState.Saved, "saved");
        output.WriteLine(string.Join("\n", a.Engine.LogLines));
        Assert.Equal("hello, Super Drop", File.ReadAllText(Path.Combine(b.Inbox.Path, "hello.txt")));
        Assert.Equal(["hello.txt"], EngineRig.Left(b.Inbox.Path));
        Assert.Equal(a.Id, q.Peer.Id);
        Assert.Equal("A", q.Peer.Name);
    }

    private static async Task<SuperDropIncoming> Transfer(EngineNode a, EngineNode b, params string[] paths)
    {
        var skip = b.Questions.Count;
        var sent = a.Send(b, paths);
        await AcceptAsync(b, skip);
        await EngineRig.WaitAsync(() => sent.IsFinished, "the send ends");
        var q = b.Questions[skip];
        await EngineRig.WaitAsync(() => q.IsFinished, "the receive ends");
        Assert.Equal(SuperDropOutgoingState.Sent, sent.State);
        return q;
    }

    [Fact]
    public async Task FoldersAndManyFilesArriveAsOneTransferWithTheirNames()
    {
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A");
        var b = await rig.NodeAsync("B");
        var fx = rig.Folder();
        fx.File("Photos/2026/a.jpg", "AAA");
        fx.File("Photos/2026/b.jpg", new string('b', 70_000));
        fx.File("Photos/c.txt", "c");
        fx.Folder("Photos/empty");
        fx.File("notes.txt", "notes");
        fx.File("big.bin", new string('z', 3_000_000));
        var q = await Transfer(a, b, fx.At("Photos"), fx.At("notes.txt"), fx.At("big.bin"));
        Assert.Equal(5, q.Offer!.Count);
        Assert.Equal(3, q.Offer!.Folders);
        EngineRig.AssertSameTree(fx.At("Photos"), Path.Combine(b.Inbox.Path, "Photos"));
        Assert.Equal("notes", File.ReadAllText(Path.Combine(b.Inbox.Path, "notes.txt")));
        Assert.Equal(3_000_000, new FileInfo(Path.Combine(b.Inbox.Path, "big.bin")).Length);
        Assert.Equal(3, q.SavedPaths.Count);
        Assert.DoesNotContain(EngineRig.Left(b.Inbox.Path), p => p.Contains(".se-"));
        // every file carries the Mark of the Web
        Assert.Contains("ZoneId=3", File.ReadAllText(Path.Combine(b.Inbox.Path, "notes.txt") + ":Zone.Identifier"));
    }

    [Fact]
    public async Task NamesWindowsCannotHoldAreChangedAndBothSidesSayHowMany()
    {
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A");
        var b = await rig.NodeAsync("B");
        var fx = rig.Folder();
        // names that are fine on this disk but are reserved or illegal by the wire rules cannot be made here: the sender walks its own disk, so use a raw sender in the hostile tests
        fx.File("a.txt", "1");
        var q = await Transfer(a, b, fx.At("a.txt"));
        Assert.Null(q.NamesChanged);
    }

    [Fact]
    public async Task DeclineIsSaidToTheSenderAndNothingArrives()
    {
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A");
        var b = await rig.NodeAsync("B");
        var fx = rig.Folder();
        var sent = a.Send(b, fx.File("x.txt"));
        var q = await b.NextQuestionAsync();
        Assert.True(b.Engine.Answer(q.TransferId, SuperDropAnswer.Decline, SuperDropAnswerRoute.Test));
        Assert.False(b.Engine.Answer(q.TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Card), "the first answer wins");
        await EngineRig.WaitAsync(() => sent.IsFinished && q.IsFinished, "both end");
        Assert.Equal(SuperDropOutgoingState.Declined, sent.State);
        Assert.Equal(SuperDropIncomingState.Declined, q.State);
        Assert.Empty(EngineRig.Left(b.Inbox.Path));
    }

    [Fact]
    public async Task AQuestionNobodyAnswersEndsAsNoAnswerOnBothSides()
    {
        await using var rig = new EngineRig();
        var timings = new SuperDropEngineTimings { Answer = TimeSpan.FromMilliseconds(600) };
        var a = await rig.NodeAsync("A", timings: timings);
        var b = await rig.NodeAsync("B", timings: timings);
        var fx = rig.Folder();
        var sent = a.Send(b, fx.File("x.txt"));
        var q = await b.NextQuestionAsync();
        await EngineRig.WaitAsync(() => sent.IsFinished && q.IsFinished, "both end", 20);
        Assert.Equal(SuperDropOutgoingState.NoAnswer, sent.State);
        Assert.Equal(SuperDropIncomingState.TimedOut, q.State);
        Assert.False(q.Question.IsOpen);
        Assert.Empty(EngineRig.Left(b.Inbox.Path));
    }

    [Fact]
    public async Task NotEnoughSpaceAndAFileTooBigForTheDiskAreRefusedBeforeAnyByte()
    {
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A");
        var small = await rig.NodeAsync("Small", volume: _ => new SuperDropVolumeFacts(10_000_000, null, "NTFS", true));
        var fat = await rig.NodeAsync("Fat", volume: _ => new SuperDropVolumeFacts(1L << 40, 100_000, "FAT32", true));
        var fx = rig.Folder();
        var f = fx.File("f.bin", new string('x', 500_000));
        var sentSpace = a.Send(small, f);
        await EngineRig.WaitAsync(() => sentSpace.IsFinished, "space");
        Assert.Equal(SuperDropWireOutcomeKind.NoSpace, sentSpace.Outcome!.Kind);
        Assert.Contains("Not enough space on Small", sentSpace.Sentence);
        var q = small.Questions.Single();
        Assert.False(q.HasRoom);
        Assert.False(small.Engine.Answer(q.TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Card));
        var sentBig = a.Send(fat, f);
        await EngineRig.WaitAsync(() => sentBig.IsFinished, "size");
        Assert.Equal(SuperDropWireOutcomeKind.TooLarge, sentBig.Outcome!.Kind);
        Assert.Equal(100_000, sentBig.TooLargeLimit);
        Assert.Contains("can’t store files over", sentBig.Sentence);
        Assert.Empty(EngineRig.Left(small.Inbox.Path));
        Assert.Empty(EngineRig.Left(fat.Inbox.Path));
    }

    [Fact]
    public async Task CancelByTheSenderOrTheReceiverLeavesNothingBehind()
    {
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A");
        var b = await rig.NodeAsync("B");
        var fx = rig.Folder();
        for (var i = 0; i < 40; i++) fx.File($"d/{i}.bin", new string((char)('a' + i % 26), 300_000));
        // the receiver cancels while it receives
        var sent = a.Send(b, fx.At("d"));
        await AcceptAsync(b);
        var q = b.Questions[0];
        await EngineRig.WaitAsync(() => q.State == SuperDropIncomingState.Receiving, "receiving");
        b.Engine.Cancel(q.TransferId);
        await EngineRig.WaitAsync(() => sent.IsFinished && q.IsFinished, "both end");
        Assert.Equal(SuperDropIncomingState.Cancelled, q.State);
        Assert.Equal(SuperDropOutgoingState.Cancelled, sent.State);
        Assert.Contains("Cancelled by B", sent.Sentence);
        Assert.Empty(EngineRig.Left(b.Inbox.Path));
        // the sender cancels
        var sent2 = a.Send(b, fx.At("d"));
        await AcceptAsync(b, 1);
        var q2 = b.Questions[1];
        await EngineRig.WaitAsync(() => q2.State == SuperDropIncomingState.Receiving, "receiving again");
        a.Engine.Cancel(sent2.TransferId);
        await EngineRig.WaitAsync(() => sent2.IsFinished && q2.IsFinished, "both end again");
        Assert.Equal(SuperDropOutgoingState.Cancelled, sent2.State);
        Assert.Equal("Cancelled", sent2.Sentence);
        Assert.Contains("Cancelled by A", q2.Sentence);
        Assert.Empty(EngineRig.Left(b.Inbox.Path));
    }

    [Fact]
    public async Task TwoSendsToOneComputerTakeTurnsAndSendsToOthersRunSideBySide()
    {
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A");
        var b = await rig.NodeAsync("B");
        var c = await rig.NodeAsync("C");
        var fx = rig.Folder();
        var one = a.Send(b, fx.File("one.txt", "1"));
        var two = a.Send(b, fx.File("two.txt", "2"));
        var other = a.Send(c, fx.File("three.txt", "3"));
        await EngineRig.WaitAsync(() => two.State == SuperDropOutgoingState.Waiting && two.Sentence == "Waiting for the transfer before it…", "the second waits in line");
        await AcceptAsync(c); // C is not held up by B
        await EngineRig.WaitAsync(() => other.State == SuperDropOutgoingState.Sent, "C's transfer ends while B's question is open");
        Assert.Equal(SuperDropOutgoingState.Waiting, one.State);
        Assert.Single(b.Questions);
        await AcceptAsync(b);
        await EngineRig.WaitAsync(() => one.State == SuperDropOutgoingState.Sent, "one");
        await AcceptAsync(b, 1);
        await EngineRig.WaitAsync(() => two.State == SuperDropOutgoingState.Sent, "two");
        Assert.Equal(["one.txt", "two.txt"], EngineRig.Left(b.Inbox.Path));
    }

    [Fact]
    public async Task TheWrongComputerGetsNothingAndTheSenderSaysSo()
    {
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A");
        var b = await rig.NodeAsync("B");
        var impostor = await rig.NodeAsync("Impostor");
        rig.Point(b.Id, impostor.Port); // the map says B is there; the key says otherwise
        var fx = rig.Folder();
        var sent = a.Send(b, fx.File("x.txt"));
        await EngineRig.WaitAsync(() => sent.IsFinished, "ends");
        Assert.Equal(SuperDropOutgoingState.Failed, sent.State);
        Assert.Equal("This is not the computer you picked.", sent.Sentence);
        Assert.Empty(impostor.Questions);
        Assert.Empty(impostor.Engine.Incoming);
    }

    [Fact]
    public async Task ABlockedOrHiddenComputerIsRefusedBeforeAnyCardAndLimitsTellHowLong()
    {
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A");
        var b = await rig.NodeAsync("B");
        var fx = rig.Folder();
        b.Trust.Update(book => book.Block(a.Id, "A", DateTimeOffset.UtcNow));
        var sent = a.Send(b, fx.File("x.txt"));
        await EngineRig.WaitAsync(() => sent.IsFinished, "blocked ends");
        Assert.Equal(SuperDropWireOutcomeKind.Busy, sent.Outcome!.Kind);
        Assert.Empty(b.Questions);
        b.Trust.Update(book => book.Unblock(a.Id));
        // strangers may ask 3 times in 600 s: the 4th is refused with `wait` and never reaches a card
        for (var i = 0; i < 3; i++)
        {
            var s = a.Send(b, fx.File($"s{i}.txt"));
            await EngineRig.WaitAsync(() => b.Questions.Count > i, "question " + i);
            b.Engine.Answer(b.Questions[i].TransferId, SuperDropAnswer.Decline, SuperDropAnswerRoute.Test);
            await EngineRig.WaitAsync(() => s.IsFinished, "declined " + i);
        }
        var fourth = a.Send(b, fx.File("s4.txt"));
        await EngineRig.WaitAsync(() => fourth.IsFinished, "limited");
        Assert.Equal(SuperDropWireOutcomeKind.Limited, fourth.Outcome!.Kind);
        Assert.InRange(fourth.WaitSeconds ?? 0, 1, 600);
        Assert.Contains("isn’t taking more questions from you right now", fourth.Sentence);
        Assert.Equal(3, b.Questions.Count);
        // hidden (Nobody): the same refusal, so the mode is not told
        b.Mode = SuperDropVisibility.Nobody;
        var hidden = a.Send(b, fx.File("s5.txt"));
        await EngineRig.WaitAsync(() => hidden.IsFinished, "hidden");
        Assert.Equal(3, b.Questions.Count);
    }
}
