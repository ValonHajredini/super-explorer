using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;

namespace SuperExplorer.Shell.Tests;

[Collection("SuperDropEngine")]
public class SuperDropEngineGuardTests
{
    [Fact]
    public async Task ACallbackThatThrowsNeverEndsTheProcessOrLeavesATransferHanging()
    {
        await using var rig = new EngineRig();
        var good = await rig.NodeAsync("Good");
        var bad = await rig.NodeAsync("Bad", throwing: true);
        var fx = rig.Folder();
        fx.File("d/a.txt", "hello");
        // handlers of the app that throw too
        bad.Engine.QuestionAsked += _ => throw new InvalidOperationException("handler");
        bad.Engine.ListChanged += () => throw new InvalidOperationException("handler");
        bad.Engine.PeerSeen += _ => throw new InvalidOperationException("handler");
        good.Engine.ListChanged += () => throw new InvalidOperationException("handler");
        // 1. the throwing computer sends: Endpoints throws -> an ending with a sentence, not a hang
        var sent = bad.Send(good, fx.At("d"));
        sent.Changed += _ => throw new InvalidOperationException("handler");
        await EngineRig.WaitAsync(() => sent.IsFinished, "a send with a throwing Endpoints ends", 30);
        Assert.NotEqual(SuperDropOutgoingState.Sent, sent.State);
        Assert.False(string.IsNullOrWhiteSpace(sent.Sentence));
        // 2. the throwing computer receives: Name, ReceiveFolder, KnownPeer and Clock throw, a handler throws; the line still ends well or with a sentence
        rig.Point(bad.Id, bad.Engine.Port);
        var toBad = good.Send(bad, fx.At("d"));
        await EngineRig.WaitAsync(() => toBad.IsFinished || bad.Engine.Incoming.Any(i => i.State == SuperDropIncomingState.Asking), "the question arrives or the send ends", 30);
        var q = bad.Engine.Incoming.FirstOrDefault(i => !i.IsFinished);
        if (q is not null) bad.Engine.Answer(q.TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Test);
        await EngineRig.WaitAsync(() => toBad.IsFinished, "the send ends", 30);
        Assert.False(string.IsNullOrWhiteSpace(toBad.Sentence));
        foreach (var i in bad.Engine.Incoming) Assert.True(i.IsFinished || i.State is SuperDropIncomingState.Receiving or SuperDropIncomingState.Asking, "an incoming transfer is in a known state");
        // the process is alive and both engines still work: a plain pair sends a file
        var a = await rig.NodeAsync("A");
        var sent2 = a.Send(good, fx.At("d"));
        var q2 = await good.NextQuestionAsync();
        good.Engine.Answer(q2.TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Test);
        await EngineRig.WaitAsync(() => sent2.IsFinished, "a plain send still works", 30);
        Assert.Equal(SuperDropOutgoingState.Sent, sent2.State);
    }

    [Fact]
    public async Task TheHelpersEngineAnswersLaterToAResumeItDoesNotHoldAndTheAppsAnswersUnknown()
    {
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A");
        var helper = await rig.NodeAsync("Helper", later: true);
        var app = await rig.NodeAsync("App");
        foreach (var (node, expected) in new[] { (helper, "later"), (app, "unknown") })
        {
            await using var right = await RawPeer.ConnectAsync(node, a.Identity);
            await right.SendHello(resume: true);
            await right.ExpectAsync<SuperDropMessage.Hello>();
            await right.Send(new SuperDropMessage.Resume("ffffffffffffffffffffffffffffffff"));
            Assert.Equal(expected, (await right.ExpectAsync<SuperDropMessage.Error>()).Code);
        }
    }
}

[Collection("SuperDropEngine")]
public class SuperDropEngineOsTokenTests
{
    [Theory]
    [InlineData("mac", "mac")]
    [InlineData("win", "windows")]
    [InlineData("windows", "windows")]
    [InlineData("linux", "computer")]
    [InlineData(null, "computer")]
    public void BothWindowsTokensAreReadAndTheHelloSendsWin(string? token, string expected)
    {
        Assert.Equal(expected, SuperDropPeerOs.Canonical(token));
        Assert.Equal("win", new SuperDropEngineOptions { Identity = SuperDropIdentity.Generate(), Name = () => "x", Endpoints = _ => [], Admitter = null!, Trust = null!, ReceiveFolder = () => "", UserDataFolder = "" }.Os);
    }
}
