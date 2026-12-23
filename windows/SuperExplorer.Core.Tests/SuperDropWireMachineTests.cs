using System.Security.Cryptography;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Core.Tests;

/// <summary>The receiver and the sender machine (§9.3, §13, §15), ported from the Mac's NB2, NB4, NB6 and NB8 machine tests.</summary>
public class SuperDropWireMachineTests
{
    private const string Id = "0123456789abcdef0123456789abcdef";
    private static readonly string Sha = Convert.ToHexStringLower(SHA256.HashData([]));
    private static readonly string Token = "ab" + new string('0', 30);

    private static SuperDropMessage.Hello PeerHello(bool resume = false, int lines = 1, params int[] versions) =>
        new(versions.Length == 0 ? [1] : versions, "Maya", "mac") { CanResume = resume, Lines = lines };

    private static readonly SuperDropHelloCapabilities Full = new() { Resume = true, Lines = 4 };

    private static List<SuperDropEntry> Tree() =>
    [
        new("Photos", SuperDropEntryKind.Folder), new("Photos/a.jpg", SuperDropEntryKind.File, 10), new("Photos/b.jpg", SuperDropEntryKind.File, 20), new("notes.txt", SuperDropEntryKind.File, 5),
    ];

    private static SuperDropMessage.Offer OfferOf(List<SuperDropEntry> entries) => SuperDropWireListTests.OfferFor(entries) with { Id = Id };

    private static SuperDropMessage.ListPart Part(List<SuperDropEntry> entries, int part = 0, bool last = true) => new(Id, part, entries, last);

    private static SuperDropReceiveMachine Receiver(SuperDropHelloCapabilities? caps = null, long? free = 1L << 40, long? max = null)
    {
        var m = new SuperDropReceiveMachine("OFFICE-PC", "windows", free, max, SuperDropNameRules.Windows, 0, caps);
        m.Handle(SuperDropReceiveEvent.Start);
        m.Handle(SuperDropReceiveEvent.Received(PeerHello(caps?.Resume == true, caps?.Lines ?? 1)));
        return m;
    }

    private static IReadOnlyList<SuperDropAction> Do(SuperDropReceiveMachine m, SuperDropMessage msg, int lane = 0) => m.Handle(SuperDropReceiveEvent.Received(msg), lane);

    private static SuperDropReceiveMachine Accepted(SuperDropHelloCapabilities? caps = null, List<SuperDropEntry>? entries = null)
    {
        entries ??= Tree();
        var m = Receiver(caps);
        Do(m, OfferOf(entries));
        Do(m, Part(entries));
        m.Handle(SuperDropReceiveEvent.UserAccepted);
        Assert.Equal(SuperDropReceivePhase.Receiving, m.Phase);
        return m;
    }

    private static void SendFile(SuperDropReceiveMachine m, int index, long size, int lane = 0)
    {
        Do(m, new SuperDropMessage.File(Id, index), lane);
        if (size > 0) m.Handle(SuperDropReceiveEvent.DataReceived(0, (int)size), lane);
        var actions = Do(m, new SuperDropMessage.FileEnd(Id, index, Sha), lane);
        Assert.Contains(actions, a => a is SuperDropAction.CheckFile c && c.Index == index);
        m.Handle(SuperDropReceiveEvent.FileChecked(true), lane);
    }

    // MARK: no file byte before accept

    [Fact]
    public void ADataFrameOrAFileBeforeTheYesIsAViolation()
    {
        foreach (var before in new[] { "hello-only", "asking", "yes-but-no-list" })
        {
            var m = Receiver();
            var entries = Tree();
            if (before != "hello-only") Do(m, OfferOf(entries));
            if (before == "yes-but-no-list") m.Handle(SuperDropReceiveEvent.UserAccepted);
            var data = m.Handle(SuperDropReceiveEvent.DataReceived(0, 5));
            Assert.Equal(SuperDropWireOutcomeKind.Failed, m.Outcome!.Kind);
            Assert.DoesNotContain(data, a => a is SuperDropAction.OpenFile);
            var m2 = Receiver();
            Do(m2, OfferOf(entries));
            Do(m2, Part(entries));
            var acts = Do(m2, new SuperDropMessage.File(Id, 1));
            Assert.Equal(SuperDropFailureKind.ProtocolViolation, m2.Outcome!.Failure);
            Assert.DoesNotContain(acts, a => a is SuperDropAction.OpenFile or SuperDropAction.BeginWriting);
        }
    }

    [Fact]
    public void NoAcceptIsSentUntilTheLastPartAndThePersonSaidYes()
    {
        var entries = Tree();
        var m = Receiver();
        Do(m, OfferOf(entries));
        var yes = m.Handle(SuperDropReceiveEvent.UserAccepted);
        Assert.Empty(yes);
        Assert.True(m.IsAcceptPending);
        var half1 = new SuperDropMessage.ListPart(Id, 0, entries.Take(2).ToList(), false);
        var half2 = new SuperDropMessage.ListPart(Id, 1, entries.Skip(2).ToList(), true);
        Assert.DoesNotContain(Do(m, half1), a => a is SuperDropAction.Send { Message: SuperDropMessage.Accept });
        var last = Do(m, half2).ToList();
        Assert.Contains(last, a => a is SuperDropAction.Send { Message: SuperDropMessage.Accept });
        Assert.Contains(last, a => a is SuperDropAction.BeginWriting);
    }

    [Fact]
    public void TheYesAfterTheLastPartAcceptsAtOnce()
    {
        var entries = Tree();
        var m = Receiver();
        Do(m, OfferOf(entries));
        Do(m, Part(entries));
        var actions = m.Handle(SuperDropReceiveEvent.UserAccepted);
        Assert.IsType<SuperDropMessage.Accept>(((SuperDropAction.Send)actions[0]).Message);
    }

    [Fact]
    public void AWholeTransferEndsSavedAndEachStepIsInOrder()
    {
        var m = Accepted();
        SendFile(m, 1, 10);
        SendFile(m, 2, 20);
        SendFile(m, 3, 5);
        var done = Do(m, new SuperDropMessage.Done(Id));
        Assert.IsType<SuperDropAction.Verify>(Assert.Single(done));
        var end = m.Handle(SuperDropReceiveEvent.Verified(true));
        Assert.Contains(end, a => a is SuperDropAction.Send { Message: SuperDropMessage.Saved });
        Assert.Equal(SuperDropWireOutcome.Done, m.Outcome);
        Assert.Equal(3, m.FilesDone);
        Assert.Equal(35, m.BytesReceived);
    }

    [Fact]
    public void FilesMustComeInListOrderWithoutSkipping()
    {
        var m = Accepted();
        Do(m, new SuperDropMessage.File(Id, 2));
        Assert.Equal(SuperDropFailureKind.ProtocolViolation, m.Outcome!.Failure);
    }

    [Fact]
    public void DataOutOfOrderOrPastTheEndOrOutsideAFileIsAViolation()
    {
        var m = Accepted();
        m.Handle(SuperDropReceiveEvent.DataReceived(0, 1));
        Assert.Equal(SuperDropWireOutcomeKind.Failed, m.Outcome!.Kind);
        var m2 = Accepted();
        Do(m2, new SuperDropMessage.File(Id, 1));
        m2.Handle(SuperDropReceiveEvent.DataReceived(5, 1));
        Assert.Equal(SuperDropWireOutcomeKind.Failed, m2.Outcome!.Kind);
        var m3 = Accepted();
        Do(m3, new SuperDropMessage.File(Id, 1));
        m3.Handle(SuperDropReceiveEvent.DataReceived(0, 11));
        Assert.Equal(SuperDropWireOutcomeKind.Failed, m3.Outcome!.Kind);
        var m4 = Accepted();
        Do(m4, new SuperDropMessage.File(Id, 1));
        m4.Handle(SuperDropReceiveEvent.DataReceived(ulong.MaxValue, 1));
        Assert.Equal(SuperDropWireOutcomeKind.Failed, m4.Outcome!.Kind);
    }

    [Fact]
    public void AFileEndBeforeTheSizeIsWholeIsAnErrorAndAWrongHashIsAChecksumError()
    {
        var m = Accepted();
        Do(m, new SuperDropMessage.File(Id, 1));
        m.Handle(SuperDropReceiveEvent.DataReceived(0, 4));
        var a = Do(m, new SuperDropMessage.FileEnd(Id, 1, Sha));
        Assert.Contains(a, x => x is SuperDropAction.Send { Message: SuperDropMessage.Error { Code: "size", Index: 1 } });
        Assert.Equal(SuperDropFailureKind.Checksum, m.Outcome!.Failure);
        var m2 = Accepted();
        Do(m2, new SuperDropMessage.File(Id, 1));
        m2.Handle(SuperDropReceiveEvent.DataReceived(0, 10));
        Do(m2, new SuperDropMessage.FileEnd(Id, 1, Sha));
        var b = m2.Handle(SuperDropReceiveEvent.FileChecked(false));
        Assert.Contains(b, x => x is SuperDropAction.Send { Message: SuperDropMessage.Error { Code: "checksum" } });
    }

    [Fact]
    public void ADoneBeforeTheLastFileIsAViolation()
    {
        var m = Accepted();
        SendFile(m, 1, 10);
        Do(m, new SuperDropMessage.Done(Id));
        Assert.Equal(SuperDropFailureKind.ProtocolViolation, m.Outcome!.Failure);
    }

    [Fact]
    public void AMessageWithAnotherIdOrASecondOfferOrAListBeforeTheOfferCloses()
    {
        var entries = Tree();
        var m = Receiver();
        Do(m, Part(entries));
        Assert.Equal(SuperDropWireOutcomeKind.Failed, m.Outcome!.Kind);
        var m2 = Receiver();
        Do(m2, OfferOf(entries));
        Do(m2, OfferOf(entries));
        Assert.Equal(SuperDropWireOutcomeKind.Failed, m2.Outcome!.Kind);
        var m3 = Accepted();
        Do(m3, new SuperDropMessage.File(new string('f', 32), 1));
        Assert.Equal(SuperDropWireOutcomeKind.Failed, m3.Outcome!.Kind);
        var m4 = Receiver();
        Do(m4, OfferOf(entries));
        Do(m4, new SuperDropMessage.ListPart(Id, 1, entries, true));
        Assert.Equal(SuperDropWireOutcomeKind.Failed, m4.Outcome!.Kind);
    }

    [Fact]
    public void AListThatIsNotWhatTheOfferSaidIsRefusedWhenItIsComplete()
    {
        var entries = Tree();
        var m = Receiver();
        Do(m, OfferOf(entries) with { Size = 999 });
        Do(m, Part(entries));
        Assert.Equal(SuperDropWireOutcomeKind.Failed, m.Outcome!.Kind);
    }

    [Fact]
    public void AHostileListIsRefusedBeforeAnythingIsWritten()
    {
        var entries = new List<SuperDropEntry> { new("../evil.txt", SuperDropEntryKind.File, 1) };
        var m = Receiver();
        Do(m, OfferOf(entries));
        var actions = Do(m, Part(entries));
        Assert.Equal(SuperDropFailureKind.ProtocolViolation, m.Outcome!.Failure);
        Assert.DoesNotContain(actions, a => a is SuperDropAction.BeginWriting);
    }

    // MARK: questions

    [Fact]
    public void NotEnoughRoomDeclinesWithSpaceAndTooBigAFileDeclinesWithSizeFirst()
    {
        var entries = new List<SuperDropEntry> { new("big.bin", SuperDropEntryKind.File, 5_000_000_000) };
        var m = Receiver(free: 1_000_000_000);
        var a = Do(m, OfferOf(entries) with { Largest = 5_000_000_000 });
        Assert.Contains(a, x => x is SuperDropAction.Ask { HasRoom: false });
        Assert.Contains(a, x => x is SuperDropAction.Send { Message: SuperDropMessage.Decline { Reason: SuperDropDeclineReason.Space } });
        Assert.Equal(SuperDropWireOutcomeKind.NoSpace, m.Outcome!.Kind);
        var m2 = Receiver(max: (1L << 32) - 1);
        var b = Do(m2, OfferOf(entries) with { Largest = 5_000_000_000 });
        Assert.Contains(b, x => x is SuperDropAction.Send { Message: SuperDropMessage.Decline { Reason: SuperDropDeclineReason.Size, Max: (1L << 32) - 1 } });
        Assert.Equal(SuperDropWireOutcome.TooLarge((1L << 32) - 1), m2.Outcome);
        var m3 = Receiver(max: 1000);
        Do(m3, OfferOf(entries));
        var c = Do(m3, Part(entries));
        Assert.Contains(c, x => x is SuperDropAction.Send { Message: SuperDropMessage.Decline { Reason: SuperDropDeclineReason.Size } });
    }

    [Fact]
    public void DeclineBusyLimitedAndTimeoutsEndTheQuestion()
    {
        var entries = Tree();
        var m = Receiver();
        Do(m, OfferOf(entries));
        var a = m.Handle(SuperDropReceiveEvent.UserDeclined);
        Assert.Contains(a, x => x is SuperDropAction.Send { Message: SuperDropMessage.Decline { Reason: null } });
        Assert.Equal(SuperDropWireOutcome.Declined, m.Outcome);
        var m2 = Receiver();
        Do(m2, OfferOf(entries));
        var b = m2.Handle(SuperDropReceiveEvent.Limited(540));
        Assert.Contains(b, x => x is SuperDropAction.Send { Message: SuperDropMessage.Decline { Reason: SuperDropDeclineReason.Busy, Wait: 540 } });
        var m3 = Receiver();
        Do(m3, OfferOf(entries));
        m3.Handle(SuperDropReceiveEvent.Busy);
        Assert.Equal(SuperDropWireOutcome.Busy, m3.Outcome);
        var m4 = Receiver();
        Do(m4, OfferOf(entries));
        m4.Handle(SuperDropReceiveEvent.AnswerTimeout);
        Assert.Equal(SuperDropWireOutcome.NoAnswer, m4.Outcome);
        var m5 = Receiver();
        Do(m5, OfferOf(entries));
        m5.Handle(SuperDropReceiveEvent.ConnectionClosed);
        Assert.Equal(SuperDropWireOutcome.SenderGaveUp, m5.Outcome);
    }

    [Fact]
    public void AnAnswerTimeoutAfterTheAcceptDoesNothing()
    {
        var m = Accepted();
        Assert.Empty(m.Handle(SuperDropReceiveEvent.AnswerTimeout));
        Assert.Equal(SuperDropReceivePhase.Receiving, m.Phase);
    }

    [Fact]
    public void ANoVersionInCommonIsAnErrorAndTheHelloTimeoutEnds()
    {
        var m = new SuperDropReceiveMachine("PC", "windows", null);
        var a = m.Handle(SuperDropReceiveEvent.Received(PeerHello(false, 1, 7)));
        Assert.Contains(a, x => x is SuperDropAction.Send { Message: SuperDropMessage.Error { Code: "version" } });
        Assert.Equal(SuperDropFailureKind.Version, m.Outcome!.Failure);
        var m2 = new SuperDropReceiveMachine("PC", "windows", null);
        m2.Handle(SuperDropReceiveEvent.HelloTimeout);
        Assert.Equal(SuperDropFailureKind.TimedOut, m2.Outcome!.Failure);
    }

    [Fact]
    public void CancelByThePersonOrThePeerAndTheErrorOfThePeer()
    {
        var m = Accepted();
        var a = m.Handle(SuperDropReceiveEvent.UserCancelled);
        Assert.Contains(a, x => x is SuperDropAction.Send { Message: SuperDropMessage.Cancel { Reason: SuperDropCancelReason.Person } });
        var m2 = Accepted();
        Do(m2, new SuperDropMessage.Cancel(Id));
        Assert.Equal(SuperDropWireOutcome.CancelledByPeer, m2.Outcome);
        var m3 = Accepted();
        Do(m3, new SuperDropMessage.Error("disk"));
        Assert.Equal("disk", m3.Outcome!.PeerCode);
    }

    [Fact]
    public void ADiskFailureTellsTheSenderWhichFile()
    {
        var m = Accepted();
        Do(m, new SuperDropMessage.File(Id, 1));
        var a = m.Handle(SuperDropReceiveEvent.DiskFailed);
        Assert.Contains(a, x => x is SuperDropAction.Send { Message: SuperDropMessage.Error { Code: "disk", Index: 1 } });
    }

    [Fact]
    public void ASenderThatGoesSilentIsEndedWithInternalAfterTheAccept()
    {
        var m = Accepted();
        var a = m.Handle(SuperDropReceiveEvent.IdleTimeout);
        Assert.Contains(a, x => x is SuperDropAction.Send { Message: SuperDropMessage.Error { Code: "internal" } });
        Assert.Equal(SuperDropFailureKind.TimedOut, m.Outcome!.Failure);
        var m2 = Receiver();
        Do(m2, OfferOf(Tree()));
        m2.Handle(SuperDropReceiveEvent.UserAccepted);
        m2.Handle(SuperDropReceiveEvent.IdleTimeout);
        Assert.Equal(SuperDropFailureKind.TimedOut, m2.Outcome!.Failure);
    }

    [Fact]
    public void ABrokenLineWithoutResumeIsLostAndWithResumeAPause()
    {
        var m = Accepted();
        m.Handle(SuperDropReceiveEvent.ConnectionClosed);
        Assert.Equal(SuperDropFailureKind.ConnectionLost, m.Outcome!.Failure);
        var m2 = Accepted(Full);
        Assert.True(m2.ResumeAgreed);
        m2.Handle(SuperDropReceiveEvent.ConnectionClosed);
        Assert.Equal(SuperDropWireOutcome.Paused, m2.Outcome);
    }

    // MARK: capabilities are earned

    [Fact]
    public void TheHelloSaysOnlyWhatIsEarnedAndNothingByDefault()
    {
        var m = new SuperDropReceiveMachine("PC", "windows", null);
        var hello = (SuperDropMessage.Hello)((SuperDropAction.Send)m.Handle(SuperDropReceiveEvent.Start)[0]).Message;
        Assert.False(hello.CanResume);
        Assert.False(hello.CanPair);
        Assert.Equal(1, hello.Lines);
        Assert.Equal("{\"t\":\"hello\",\"v\":[1],\"name\":\"PC\",\"os\":\"windows\"}", SuperDropMessages.EncodeText(hello));
        var full = new SuperDropReceiveMachine("PC", "windows", null, capabilities: Full);
        var said = (SuperDropMessage.Hello)((SuperDropAction.Send)full.Handle(SuperDropReceiveEvent.Start)[0]).Message;
        Assert.Contains("\"resume\":1", SuperDropMessages.EncodeText(said));
        Assert.Contains("\"lines\":4", SuperDropMessages.EncodeText(said));
        var linesOnly = SuperDropHelloCapabilities.None with { Lines = 4 };
        Assert.DoesNotContain("lines", SuperDropMessages.EncodeText(linesOnly.Hello("PC", "windows")));
    }

    [Fact]
    public void WithoutResumeAgreedNoTokenIsHandedOutAndPingsDoNothing()
    {
        var m = Receiver(SuperDropHelloCapabilities.None);
        var entries = Tree();
        Do(m, OfferOf(entries));
        Do(m, Part(entries));
        var yes = m.Handle(SuperDropReceiveEvent.UserAccepted);
        Assert.Null(((SuperDropMessage.Accept)((SuperDropAction.Send)yes[0]).Message).Token);
        Assert.Empty(Do(m, new SuperDropMessage.Ping()));
        Assert.Equal(1, m.AgreedLines);
    }

    [Fact]
    public void WithResumeAgreedAnUnansweredQuestionStaysOpenWhilePingsComeAndEndsWithItsDeadLine()
    {
        var entries = Tree();
        var m = Receiver(Full);
        Do(m, OfferOf(entries));
        Do(m, Part(entries));
        for (var i = 0; i < 12; i++) Assert.Empty(Do(m, new SuperDropMessage.Ping()));
        Assert.Equal(SuperDropReceivePhase.Asking, m.Phase);
        Assert.Null(m.Outcome);
        m.Handle(SuperDropReceiveEvent.IdleTimeout);
        Assert.Equal(SuperDropWireOutcome.SenderGaveUp, m.Outcome);
    }

    [Fact]
    public void WithoutResumeASilentQuestionWaitsForTheAnswerClockAlone()
    {
        var m = Receiver();
        Do(m, OfferOf(Tree()));
        Assert.Empty(m.Handle(SuperDropReceiveEvent.IdleTimeout));
        Assert.Equal(SuperDropReceivePhase.Asking, m.Phase);
    }

    [Fact]
    public void LinesAreAgreedFromBothHellosAndTheTokenIsRandomFromTheHandedInSource()
    {
        var m = new SuperDropReceiveMachine("PC", "windows", null, capabilities: new SuperDropHelloCapabilities { Resume = true, Lines = 3 }, random: new FixedRandom(0xAB));
        m.Handle(SuperDropReceiveEvent.Start);
        m.Handle(SuperDropReceiveEvent.Received(PeerHello(true, 4)));
        Assert.Equal(3, m.AgreedLines);
        var entries = Tree();
        Do(m, OfferOf(entries));
        Do(m, Part(entries));
        var yes = m.Handle(SuperDropReceiveEvent.UserAccepted);
        Assert.Equal(new string('a', 1) + "b" + string.Concat(Enumerable.Repeat("ab", 15)), ((SuperDropMessage.Accept)((SuperDropAction.Send)yes[0]).Message).Token);
    }

    private sealed class FixedRandom(byte value) : ISuperDropRandom
    {
        public void Fill(Span<byte> bytes) => bytes.Fill(value);
    }

    // MARK: the sender

    private static SuperDropSendMachine Sender(SuperDropHelloCapabilities? caps = null, bool peerResumes = false, int peerLines = 1, List<SuperDropEntry>? entries = null,
        SuperDropSendShape? shape = null, bool unanswered = false)
    {
        var m = new SuperDropSendMachine(OfferOf(entries ?? Tree()), "Maya", "windows", shape, unanswered, caps);
        m.Handle(SuperDropSendEvent.Start);
        m.Handle(SuperDropSendEvent.Received(PeerHello(peerResumes, peerLines)));
        return m;
    }

    [Fact]
    public void TheSenderSendsOfferAndListThenWaitsAndOnlyAnAcceptBeginsSending()
    {
        var m = new SuperDropSendMachine(OfferOf(Tree()), "Maya", "windows");
        Assert.IsType<SuperDropMessage.Hello>(((SuperDropAction.Send)m.Handle(SuperDropSendEvent.Start)[0]).Message);
        var a = m.Handle(SuperDropSendEvent.Received(PeerHello()));
        Assert.IsType<SuperDropMessage.Offer>(((SuperDropAction.Send)a[0]).Message);
        Assert.IsType<SuperDropAction.SendList>(a[1]);
        Assert.Empty(m.Handle(SuperDropSendEvent.AllSent));
        m.Handle(SuperDropSendEvent.ListSent);
        var b = m.Handle(SuperDropSendEvent.Received(new SuperDropMessage.Accept(Id)));
        Assert.IsType<SuperDropAction.BeginSending>(Assert.Single(b));
        var c = m.Handle(SuperDropSendEvent.AllSent);
        Assert.IsType<SuperDropMessage.Done>(((SuperDropAction.Send)c[0]).Message);
        m.Handle(SuperDropSendEvent.Received(new SuperDropMessage.Saved(Id)));
        Assert.Equal(SuperDropWireOutcome.Done, m.Outcome);
    }

    [Fact]
    public void NoFileByteIsEverAllowedBeforeAnAccept()
    {
        var messages = new SuperDropMessage[]
        {
            new SuperDropMessage.File(Id, 1), new SuperDropMessage.FileEnd(Id, 1, Sha), new SuperDropMessage.Done(Id), new SuperDropMessage.Saved(Id), new SuperDropMessage.Have(Id, 0, 0),
            new SuperDropMessage.Go(Id, []), new SuperDropMessage.Ping(), new SuperDropMessage.Decline(Id), new SuperDropMessage.Cancel(Id), new SuperDropMessage.Error("busy"),
        };
        foreach (var message in messages)
        {
            var m = new SuperDropSendMachine(OfferOf(Tree()), "Maya", "windows");
            m.Handle(SuperDropSendEvent.Start);
            Assert.DoesNotContain(m.Handle(SuperDropSendEvent.Received(message)), a => a is SuperDropAction.BeginSending);
            var m2 = new SuperDropSendMachine(OfferOf(Tree()), "Maya", "windows");
            m2.Handle(SuperDropSendEvent.Start);
            m2.Handle(SuperDropSendEvent.Received(PeerHello()));
            m2.Handle(SuperDropSendEvent.ListSent);
            Assert.DoesNotContain(m2.Handle(SuperDropSendEvent.Received(message)), a => a is SuperDropAction.BeginSending);
        }
    }

    [Fact]
    public void AnAcceptBeforeTheLastPartWasSentClosesTheLine()
    {
        var m = new SuperDropSendMachine(OfferOf(Tree()), "Maya", "windows");
        m.Handle(SuperDropSendEvent.Start);
        m.Handle(SuperDropSendEvent.Received(PeerHello()));
        var a = m.Handle(SuperDropSendEvent.Received(new SuperDropMessage.Accept(Id)));
        Assert.DoesNotContain(a, x => x is SuperDropAction.BeginSending);
        Assert.Equal(SuperDropFailureKind.ProtocolViolation, m.Outcome!.Failure);
    }

    [Fact]
    public void EveryDeclineReasonHasItsOutcome()
    {
        void Case(SuperDropMessage message, SuperDropWireOutcome expected)
        {
            var m = Sender();
            m.Handle(SuperDropSendEvent.Received(message));
            Assert.Equal(expected, m.Outcome);
        }
        Case(new SuperDropMessage.Decline(Id), SuperDropWireOutcome.Declined);
        Case(new SuperDropMessage.Decline(Id, SuperDropDeclineReason.Space), SuperDropWireOutcome.NoSpace);
        Case(new SuperDropMessage.Decline(Id, SuperDropDeclineReason.Size, 4294967295), SuperDropWireOutcome.TooLarge(4294967295));
        Case(new SuperDropMessage.Decline(Id, SuperDropDeclineReason.Busy), SuperDropWireOutcome.Busy);
        Case(new SuperDropMessage.Decline(Id, SuperDropDeclineReason.Busy, null, 540), SuperDropWireOutcome.Limited(540));
        Case(new SuperDropMessage.Cancel(Id), SuperDropWireOutcome.CancelledByPeer);
        Case(new SuperDropMessage.Error("space"), SuperDropWireOutcome.NoSpace);
        Case(new SuperDropMessage.Error("version"), SuperDropWireOutcome.Fail(SuperDropFailureKind.Version));
        Case(new SuperDropMessage.Error("zzz"), SuperDropWireOutcome.Fail(SuperDropFailureKind.PeerError, "zzz"));
        Case(new SuperDropMessage.Done(Id), SuperDropWireOutcome.FailedProtocol);
    }

    [Fact]
    public void ABusyErrorCarriesItsWaitFromTheSession()
    {
        var m = Sender();
        m.BusyWait = 90;
        m.Handle(SuperDropSendEvent.Received(new SuperDropMessage.Error("busy")));
        Assert.Equal(SuperDropWireOutcome.Limited(90), m.Outcome);
    }

    [Fact]
    public void TheSenderEndsNoAnswerOnTheClosedLineAndPausesWhenTheRecordIsHeld()
    {
        var m = Sender();
        m.Handle(SuperDropSendEvent.ConnectionClosed);
        Assert.Equal(SuperDropWireOutcome.NoAnswer, m.Outcome);
        var m2 = Sender(Full, true);
        m2.HoldsRecord = true;
        m2.Handle(SuperDropSendEvent.ConnectionClosed);
        Assert.Equal(SuperDropWireOutcome.Paused, m2.Outcome);
        var m3 = Sender();
        m3.Handle(SuperDropSendEvent.AnswerTimeout);
        Assert.Equal(SuperDropWireOutcome.NoAnswer, m3.Outcome);
    }

    [Fact]
    public void TheSenderSideOfTheDeadLineClockIsAPauseWithResumeAndACancelWithout()
    {
        var m = Sender();
        m.Handle(SuperDropSendEvent.ListSent);
        m.Handle(SuperDropSendEvent.Received(new SuperDropMessage.Accept(Id)));
        var a = m.Handle(SuperDropSendEvent.IdleTimeout);
        Assert.Contains(a, x => x is SuperDropAction.Send { Message: SuperDropMessage.Cancel });
        Assert.Equal(SuperDropFailureKind.TimedOut, m.Outcome!.Failure);
        var m2 = Sender(Full, true);
        m2.Handle(SuperDropSendEvent.ListSent);
        m2.Handle(SuperDropSendEvent.Received(new SuperDropMessage.Accept(Id)));
        m2.Handle(SuperDropSendEvent.IdleTimeout);
        Assert.Equal(SuperDropWireOutcome.Paused, m2.Outcome);
    }

    [Fact]
    public void TheSenderCancelsAndTellsTheReceiverExceptBeforeTheHello()
    {
        var m = Sender();
        Assert.Contains(m.Handle(SuperDropSendEvent.UserCancelled), x => x is SuperDropAction.Send { Message: SuperDropMessage.Cancel { Reason: SuperDropCancelReason.Person } });
        var m2 = new SuperDropSendMachine(OfferOf(Tree()), "Maya", "windows");
        Assert.DoesNotContain(m2.Handle(SuperDropSendEvent.UserCancelled), x => x is SuperDropAction.Send);
        Assert.Equal(SuperDropWireOutcome.CancelledByUser, m2.Outcome);
    }

    [Fact]
    public void WrongComputerAndDiskAndMalformed()
    {
        var m = Sender();
        m.Handle(SuperDropSendEvent.WrongComputer);
        Assert.Equal(SuperDropFailureKind.WrongComputer, m.Outcome!.Failure);
        var m2 = Sender();
        m2.Handle(SuperDropSendEvent.ListSent);
        m2.Handle(SuperDropSendEvent.Received(new SuperDropMessage.Accept(Id)));
        Assert.Contains(m2.Handle(SuperDropSendEvent.DiskFailed), x => x is SuperDropAction.Send { Message: SuperDropMessage.Cancel { Reason: SuperDropCancelReason.Disk } });
        var m3 = Sender();
        m3.Handle(SuperDropSendEvent.Malformed);
        Assert.Equal(SuperDropFailureKind.ProtocolViolation, m3.Outcome!.Failure);
    }

    [Fact]
    public void TheSavedReportOfNamesIsKept()
    {
        var m = Sender();
        m.Handle(SuperDropSendEvent.ListSent);
        m.Handle(SuperDropSendEvent.Received(new SuperDropMessage.Accept(Id)));
        m.Handle(SuperDropSendEvent.AllSent);
        m.Handle(SuperDropSendEvent.Received(new SuperDropMessage.Saved(Id, new SuperDropNamesReport(2, [new SuperDropNameChange("a:b", "a_b")]))));
        Assert.Equal(2, m.PeerNames!.Count);
    }

    // MARK: one machine against the other

    private static void Pump(SuperDropSendMachine s, SuperDropReceiveMachine r, List<SuperDropEntry> entries)
    {
        var toR = new Queue<SuperDropMessage>();
        var toS = new Queue<SuperDropMessage>();
        void Run(IReadOnlyList<SuperDropAction> actions, bool fromSender)
        {
            foreach (var a in actions)
            {
                switch (a)
                {
                    case SuperDropAction.Send send: (fromSender ? toR : toS).Enqueue(send.Message); break;
                    case SuperDropAction.SendList:
                        foreach (var p in SuperDropMessages.SplitList(Id, entries)) toR.Enqueue(p);
                        Run(s.Handle(SuperDropSendEvent.ListSent), true);
                        break;
                    case SuperDropAction.Ask: Run(r.Handle(SuperDropReceiveEvent.UserAccepted), false); break;
                    case SuperDropAction.BeginSending when fromSender:
                        for (var i = 0; i < entries.Count; i++)
                        {
                            if (entries[i].Kind != SuperDropEntryKind.File) continue;
                            Run(r.Handle(SuperDropReceiveEvent.Received(new SuperDropMessage.File(Id, i))), false);
                            if (entries[i].Size > 0) Run(r.Handle(SuperDropReceiveEvent.DataReceived(0, (int)entries[i].Size)), false);
                            Run(r.Handle(SuperDropReceiveEvent.Received(new SuperDropMessage.FileEnd(Id, i, Sha))), false);
                        }
                        Run(s.Handle(SuperDropSendEvent.AllSent), true);
                        break;
                    case SuperDropAction.CheckFile: Run(r.Handle(SuperDropReceiveEvent.FileChecked(true)), false); break;
                    case SuperDropAction.Verify: Run(r.Handle(SuperDropReceiveEvent.Verified(true)), false); break;
                }
            }
        }
        Run(s.Handle(SuperDropSendEvent.Start), true);
        Run(r.Handle(SuperDropReceiveEvent.Start), false);
        for (var guard = 0; guard < 200 && (toR.Count > 0 || toS.Count > 0); guard++)
        {
            while (toR.Count > 0) Run(r.Handle(SuperDropReceiveEvent.Received(toR.Dequeue())), false);
            while (toS.Count > 0) Run(s.Handle(SuperDropSendEvent.Received(toS.Dequeue())), true);
        }
    }

    [Fact]
    public void ASenderAndAReceiverFinishAWholeTransferTogether()
    {
        var entries = Tree();
        var s = new SuperDropSendMachine(OfferOf(entries), "Maya", "windows");
        var r = new SuperDropReceiveMachine("OFFICE-PC", "windows", 1L << 40);
        Pump(s, r, entries);
        Assert.Equal(SuperDropWireOutcome.Done, r.Outcome);
        Assert.Equal(SuperDropWireOutcome.Done, s.Outcome);
        Assert.Equal(35, r.BytesReceived);
    }

    [Fact]
    public void TheSameWithManyListPartsAndNamesChangedAndReported()
    {
        var entries = new List<SuperDropEntry> { new("Re: a?.txt", SuperDropEntryKind.File, 3) };
        entries.AddRange(Enumerable.Range(0, 5000).Select(i => new SuperDropEntry("n" + i + ".txt", SuperDropEntryKind.File, 0)));
        var s = new SuperDropSendMachine(OfferOf(entries), "Maya", "mac");
        var r = new SuperDropReceiveMachine("OFFICE-PC", "windows", 1L << 40);
        Pump(s, r, entries);
        Assert.Equal(SuperDropWireOutcome.Done, s.Outcome);
        Assert.Equal(1, s.PeerNames!.Count);
        Assert.Equal("Re_ a_.txt", s.PeerNames.Changes[0].To);
    }

    // MARK: resume

    private static SuperDropSendShape ShapeOf(List<SuperDropEntry> e) => new(e.Select(x => x.Kind == SuperDropEntryKind.File).ToList(), e.Select(x => x.Size).ToList());

    [Fact]
    public void AResumeBeginsWithResumeAndOnlyAHaveThatMakesSenseGoesOn()
    {
        var entries = Tree();
        var m = new SuperDropSendMachine(OfferOf(entries), "Maya", "windows", ShapeOf(entries), capabilities: Full);
        m.Handle(SuperDropSendEvent.Start);
        var a = m.Handle(SuperDropSendEvent.Received(PeerHello(true)));
        Assert.IsType<SuperDropMessage.Resume>(((SuperDropAction.Send)a[0]).Message);
        Assert.DoesNotContain(a, x => x is SuperDropAction.Send { Message: SuperDropMessage.Offer });
        var b = m.Handle(SuperDropSendEvent.Received(new SuperDropMessage.Have(Id, 2, 5)));
        Assert.Equal(new SuperDropAction.CheckChanges(2, 5), Assert.Single(b));
        var c = m.Handle(SuperDropSendEvent.ChangesChecked([]));
        Assert.IsType<SuperDropAction.BeginSending>(Assert.Single(c));
        Assert.Equal((2, 5L), (m.Next, m.At));
    }

    [Theory]
    [InlineData(-1, 0)]
    [InlineData(5, 0)]
    [InlineData(0, 0)]
    [InlineData(1, 11)]
    [InlineData(4, 1)]
    public void AHaveThatMakesNoSensePausesAndNeverResendsEverything(int next, long at)
    {
        var entries = Tree();
        var m = new SuperDropSendMachine(OfferOf(entries), "Maya", "windows", ShapeOf(entries), capabilities: Full);
        m.Handle(SuperDropSendEvent.Start);
        m.Handle(SuperDropSendEvent.Received(PeerHello(true)));
        var a = m.Handle(SuperDropSendEvent.Received(new SuperDropMessage.Have(Id, next, at)));
        Assert.DoesNotContain(a, x => x is SuperDropAction.BeginSending or SuperDropAction.CheckChanges);
        Assert.Equal(SuperDropWireOutcome.Paused, m.Outcome);
    }

    [Fact]
    public void AChangedFileIsAnnouncedAndTheGoDecidesWhatIsSent()
    {
        var entries = Tree();
        var m = new SuperDropSendMachine(OfferOf(entries), "Maya", "windows", ShapeOf(entries), capabilities: Full);
        m.Handle(SuperDropSendEvent.Start);
        m.Handle(SuperDropSendEvent.Received(PeerHello(true)));
        m.Handle(SuperDropSendEvent.Received(new SuperDropMessage.Have(Id, 1, 0)));
        var change = m.Handle(SuperDropSendEvent.ChangesChecked([new SuperDropSizeChange(2, 99)]));
        Assert.Equal([new SuperDropSizeChange(2, 99)], ((SuperDropMessage.Change)((SuperDropAction.Send)change[0]).Message).Files);
        var go = m.Handle(SuperDropSendEvent.Received(new SuperDropMessage.Go(Id, [new SuperDropSkip(2, SuperDropDeclineReason.Space)], Token)));
        Assert.IsType<SuperDropAction.BeginSending>(Assert.Single(go));
        Assert.Single(m.Skipped);
        Assert.Equal(Token, m.LineToken);
    }

    [Fact]
    public void ResumeAnswersAreEachTheirOwnOutcome()
    {
        var entries = Tree();
        SuperDropSendMachine Resuming(bool unanswered = false)
        {
            var m = new SuperDropSendMachine(OfferOf(entries), "Maya", "windows", ShapeOf(entries), unanswered, Full);
            m.Handle(SuperDropSendEvent.Start);
            m.Handle(SuperDropSendEvent.Received(PeerHello(true)));
            return m;
        }
        var unknown = Resuming();
        unknown.Handle(SuperDropSendEvent.Received(new SuperDropMessage.Error("unknown")));
        Assert.Equal(SuperDropWireOutcome.PeerForgot, unknown.Outcome);
        var unanswered = Resuming(true);
        unanswered.Handle(SuperDropSendEvent.Received(new SuperDropMessage.Error("unknown")));
        Assert.Equal(SuperDropWireOutcome.NoAnswer, unanswered.Outcome);
        var later = Resuming();
        later.Handle(SuperDropSendEvent.Received(new SuperDropMessage.Error("later")));
        Assert.Equal(SuperDropWireOutcome.Paused, later.Outcome);
        var saved = Resuming();
        saved.Handle(SuperDropSendEvent.Received(new SuperDropMessage.Saved(Id)));
        Assert.Equal(SuperDropWireOutcome.Done, saved.Outcome);
        var wrong = Resuming();
        wrong.Handle(SuperDropSendEvent.WrongComputer);
        Assert.Equal(SuperDropWireOutcome.Paused, wrong.Outcome);
        var closed = new SuperDropSendMachine(OfferOf(entries), "Maya", "windows", ShapeOf(entries), capabilities: Full);
        closed.Handle(SuperDropSendEvent.ConnectionClosed);
        Assert.Equal(SuperDropWireOutcome.Paused, closed.Outcome);
        var noResume = new SuperDropSendMachine(OfferOf(entries), "Maya", "windows", ShapeOf(entries), capabilities: Full);
        noResume.Handle(SuperDropSendEvent.Start);
        noResume.Handle(SuperDropSendEvent.Received(PeerHello(false)));
        Assert.Equal(SuperDropWireOutcome.PeerForgot, noResume.Outcome);
    }

    [Fact]
    public void ARestoredReceiverAnswersHaveAndContinuesAtTheByteItHolds()
    {
        var entries = Tree();
        var list = new SuperDropList(OfferOf(entries), SuperDropNameRules.Windows);
        Assert.Null(list.Add(0, entries, true));
        var m = new SuperDropReceiveMachine("OFFICE-PC", "windows", 1L << 40, capabilities: Full);
        var have = m.Restore(OfferOf(entries), list, 2, 8, 1, 18, new HashSet<int>(), 35, PeerHello(true));
        Assert.Equal(new SuperDropMessage.Have(Id, 2, 8), ((SuperDropAction.Send)have[0]).Message);
        Assert.True(m.ResumeAgreed);
        var open = Do(m, new SuperDropMessage.File(Id, 2, 8));
        Assert.Equal(new SuperDropAction.OpenFile(2, 8), open[0]);
        m.Handle(SuperDropReceiveEvent.DataReceived(8, 12));
        Do(m, new SuperDropMessage.FileEnd(Id, 2, Sha));
        m.Handle(SuperDropReceiveEvent.FileChecked(true));
        SendFile(m, 3, 5);
        Do(m, new SuperDropMessage.Done(Id));
        Assert.Equal(SuperDropReceivePhase.Verifying, m.Phase);
    }

    [Fact]
    public void ARestoredReceiverRefusesAnyOtherStartPausesAndNeverRemovesWhatItHolds()
    {
        var entries = Tree();
        var list = new SuperDropList(OfferOf(entries), SuperDropNameRules.Windows);
        list.Add(0, entries, true);
        foreach (var (index, at) in new[] { (3, 0L), (2, 5L), (1, 0L) })
        {
            var m = new SuperDropReceiveMachine("PC", "windows", null, capabilities: Full);
            m.Restore(OfferOf(entries), list, 2, 8, 1, 18, new HashSet<int>(), 35, PeerHello(true));
            var a = Do(m, new SuperDropMessage.File(Id, index, at));
            Assert.Equal(SuperDropWireOutcome.Paused, m.Outcome);
            Assert.Contains(a, x => x is SuperDropAction.Send { Message: SuperDropMessage.Error { Code: "protocol" } });
        }
    }

    [Fact]
    public void ChangeIsHeardOnlyRightAfterTheRestoreAndOnlyForFilesNotWholeYet()
    {
        var entries = Tree();
        SuperDropReceiveMachine Fresh(out SuperDropList list, long free = 100_000_000)
        {
            list = new SuperDropList(OfferOf(entries), SuperDropNameRules.Windows);
            list.Add(0, entries, true);
            var m = new SuperDropReceiveMachine("PC", "windows", free, capabilities: Full);
            m.Restore(OfferOf(entries), list, 2, 8, 1, 18, new HashSet<int>(), 35, PeerHello(true));
            return m;
        }
        var m = Fresh(out var l);
        var go = Do(m, new SuperDropMessage.Change(Id, [new SuperDropSizeChange(2, 30)]));
        Assert.Contains(go, x => x is SuperDropAction.Send { Message: SuperDropMessage.Go });
        Assert.Equal(30, l.SizeOf(2));
        Assert.Equal(45, m.ExpectedBytes);
        var older = Fresh(out _);
        Do(older, new SuperDropMessage.Change(Id, [new SuperDropSizeChange(1, 30)]));
        Assert.Equal(SuperDropWireOutcome.Paused, older.Outcome);
        var twice = Fresh(out _);
        Do(twice, new SuperDropMessage.Change(Id, [new SuperDropSizeChange(2, 30)]));
        Do(twice, new SuperDropMessage.Change(Id, [new SuperDropSizeChange(3, 30)]));
        Assert.Equal(SuperDropWireOutcome.Paused, twice.Outcome);
        var bigger = Fresh(out _, 100);
        var refused = Do(bigger, new SuperDropMessage.Change(Id, [new SuperDropSizeChange(2, 1_000_000)]));
        var goMsg = (SuperDropMessage.Go)((SuperDropAction.Send)refused[^1]).Message;
        Assert.Equal(SuperDropDeclineReason.Space, Assert.Single(goMsg.Skip).Reason);
        Assert.Contains(refused, x => x is SuperDropAction.RemoveFile { Index: 2 });
        Assert.Contains(2, bigger.Skipped);
    }

    // MARK: lines

    [Fact]
    public void OnSeveralLinesFilesMayBeginInAnyOrderButNeverTwiceAndAGivenBackFileStartsOver()
    {
        var entries = Enumerable.Range(0, 6).Select(i => new SuperDropEntry("f" + i, SuperDropEntryKind.File, 10)).ToList();
        var m = Accepted(Full, entries);
        m.LaneJoined();
        Assert.Contains(Do(m, new SuperDropMessage.File(Id, 0), 0), x => x is SuperDropAction.OpenFile { Index: 0 });
        Assert.Contains(Do(m, new SuperDropMessage.File(Id, 3), 1), x => x is SuperDropAction.OpenFile { Index: 3 });
        m.Abandon(1);
        Assert.Contains(Do(m, new SuperDropMessage.File(Id, 3), 2), x => x is SuperDropAction.OpenFile { Index: 3 });
        m.Handle(SuperDropReceiveEvent.DataReceived(0, 10), 2);
        Do(m, new SuperDropMessage.FileEnd(Id, 3, Sha), 2);
        m.Handle(SuperDropReceiveEvent.FileChecked(true), 2);
        Assert.Equal(1, m.FilesDone);
        Assert.Empty(Do(m, new SuperDropMessage.File(Id, 3), 1));
        Assert.True(m.IsStale(1));
        Assert.Empty(Do(m, new SuperDropMessage.FileEnd(Id, 3, Sha), 1));
        Assert.Null(m.Outcome);
    }

    [Fact]
    public void AFileOpenOnAnotherLineThatIsStillThereIsGivenToTheNewOneAndTheOldOneDropped()
    {
        var entries = Enumerable.Range(0, 3).Select(i => new SuperDropEntry("f" + i, SuperDropEntryKind.File, 10)).ToList();
        var m = Accepted(Full, entries);
        m.LaneJoined();
        Do(m, new SuperDropMessage.File(Id, 1), 1);
        m.Handle(SuperDropReceiveEvent.DataReceived(0, 4), 1);
        var a = Do(m, new SuperDropMessage.File(Id, 1), 2);
        Assert.Equal(new SuperDropAction.DropOpenFile(1), a[0]);
        Assert.Equal(new SuperDropAction.OpenFile(1, 0), a[1]);
        Assert.Equal(0, m.BytesReceived);
        Assert.True(m.IsStale(1));
    }

    [Fact]
    public void DoneOnOneLineWaitsForTheLastFilesOfTheOthers()
    {
        var entries = Enumerable.Range(0, 2).Select(i => new SuperDropEntry("f" + i, SuperDropEntryKind.File, 10)).ToList();
        var m = Accepted(Full, entries);
        m.LaneJoined();
        Do(m, new SuperDropMessage.File(Id, 0), 0);
        Do(m, new SuperDropMessage.File(Id, 1), 1);
        m.Handle(SuperDropReceiveEvent.DataReceived(0, 10), 0);
        Do(m, new SuperDropMessage.FileEnd(Id, 0, Sha), 0);
        m.Handle(SuperDropReceiveEvent.FileChecked(true), 0);
        Assert.Empty(Do(m, new SuperDropMessage.Done(Id), 0));
        Assert.Null(m.Outcome);
        m.Handle(SuperDropReceiveEvent.DataReceived(0, 10), 1);
        Do(m, new SuperDropMessage.FileEnd(Id, 1, Sha), 1);
        var last = m.Handle(SuperDropReceiveEvent.FileChecked(true), 1);
        Assert.Contains(last, x => x is SuperDropAction.Verify);
    }

    [Fact]
    public void LinesAreAgreedFromBothHellosAndTheReceiversToken()
    {
        var m = Sender(Full, true, 1);
        m.Handle(SuperDropSendEvent.ListSent);
        m.Handle(SuperDropSendEvent.Received(new SuperDropMessage.Accept(Id, Token)));
        Assert.Equal(1, m.AgreedLines);
        var m2 = Sender(Full, true, 4);
        m2.Handle(SuperDropSendEvent.ListSent);
        m2.Handle(SuperDropSendEvent.Received(new SuperDropMessage.Accept(Id, Token)));
        Assert.Equal(4, m2.AgreedLines);
        var m3 = Sender(SuperDropHelloCapabilities.None, true, 4);
        m3.Handle(SuperDropSendEvent.ListSent);
        m3.Handle(SuperDropSendEvent.Received(new SuperDropMessage.Accept(Id, Token)));
        Assert.Equal(1, m3.AgreedLines);
    }

    // MARK: fuzz

    [Fact]
    public void NoSequenceOfEventsEverThrowsOrReceivesBytesBeforeTheAccept()
    {
        var random = new Random(99);
        var entries = Tree();
        var pool = new List<Func<SuperDropReceiveEvent>>
        {
            () => SuperDropReceiveEvent.Received(PeerHello(random.Next(2) == 0, random.Next(1, 5))),
            () => SuperDropReceiveEvent.Received(OfferOf(entries)), () => SuperDropReceiveEvent.Received(Part(entries)),
            () => SuperDropReceiveEvent.Received(new SuperDropMessage.File(Id, random.Next(0, 5), random.Next(2) * 3)),
            () => SuperDropReceiveEvent.Received(new SuperDropMessage.FileEnd(Id, random.Next(0, 5), Sha)),
            () => SuperDropReceiveEvent.Received(new SuperDropMessage.Done(Id)), () => SuperDropReceiveEvent.Received(new SuperDropMessage.Ping()),
            () => SuperDropReceiveEvent.Received(new SuperDropMessage.Change(Id, [new SuperDropSizeChange(random.Next(0, 5), random.Next(0, 50))])),
            () => SuperDropReceiveEvent.Received(new SuperDropMessage.Cancel(Id)), () => SuperDropReceiveEvent.Received(new SuperDropMessage.Error("x")),
            () => SuperDropReceiveEvent.Received(new SuperDropMessage.Accept(Id)), () => SuperDropReceiveEvent.Received(new SuperDropMessage.Resume(Id)),
            () => SuperDropReceiveEvent.DataReceived((ulong)random.Next(0, 30), random.Next(0, 30)), () => SuperDropReceiveEvent.Malformed,
            () => SuperDropReceiveEvent.UserAccepted, () => SuperDropReceiveEvent.UserDeclined, () => SuperDropReceiveEvent.UserCancelled, () => SuperDropReceiveEvent.Busy,
            () => SuperDropReceiveEvent.AnswerTimeout, () => SuperDropReceiveEvent.IdleTimeout, () => SuperDropReceiveEvent.HelloTimeout,
            () => SuperDropReceiveEvent.FileChecked(random.Next(5) != 0), () => SuperDropReceiveEvent.Verified(true), () => SuperDropReceiveEvent.DiskFailed, () => SuperDropReceiveEvent.ConnectionClosed,
        };
        for (var round = 0; round < 4000; round++)
        {
            var m = new SuperDropReceiveMachine("PC", "windows", 1L << 40, null, null, 0, random.Next(2) == 0 ? Full : null);
            var accepted = false;
            for (var step = 0; step < 25 && m.Phase != SuperDropReceivePhase.Finished; step++)
            {
                var actions = m.Handle(pool[random.Next(pool.Count)](), random.Next(0, 3));
                if (actions.Any(a => a is SuperDropAction.Send { Message: SuperDropMessage.Accept })) accepted = true;
                if (actions.Any(a => a is SuperDropAction.OpenFile or SuperDropAction.BeginWriting or SuperDropAction.CheckFile or SuperDropAction.Verify))
                    Assert.True(accepted, "bytes were taken before the accept was sent");
                Assert.True(m.BytesReceived >= 0);
            }
        }
    }

    [Fact]
    public void NoSequenceOfMessagesMakesTheSenderBeginBeforeAnAccept()
    {
        var random = new Random(5);
        var entries = Tree();
        var pool = new List<Func<SuperDropMessage>>
        {
            () => PeerHello(random.Next(2) == 0), () => new SuperDropMessage.Have(Id, random.Next(0, 5), random.Next(0, 12)), () => new SuperDropMessage.Go(Id, []),
            () => new SuperDropMessage.File(Id, 1), () => new SuperDropMessage.Done(Id), () => new SuperDropMessage.Saved(Id), () => new SuperDropMessage.Ping(),
            () => new SuperDropMessage.Decline(Id), () => new SuperDropMessage.Cancel(Id), () => new SuperDropMessage.Error("later"), () => new SuperDropMessage.Join(Id, Id),
        };
        for (var round = 0; round < 3000; round++)
        {
            var m = new SuperDropSendMachine(OfferOf(entries), "Maya", "windows", null, false, random.Next(2) == 0 ? Full : null);
            m.Handle(SuperDropSendEvent.Start);
            for (var step = 0; step < 12 && m.Phase != SuperDropSendPhase.Finished; step++)
                Assert.DoesNotContain(m.Handle(SuperDropSendEvent.Received(pool[random.Next(pool.Count)]())), a => a is SuperDropAction.BeginSending);
        }
    }
}
