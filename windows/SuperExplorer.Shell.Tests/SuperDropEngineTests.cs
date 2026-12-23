using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;
using Xunit.Abstractions;

namespace SuperExplorer.Shell.Tests;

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
}
