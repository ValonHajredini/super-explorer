using System.Net;
using System.Net.Sockets;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;

namespace SuperExplorer.Shell.Tests;

/// <summary>§19.4–§19.6 through the engine: a typed address, every sentence, and two computers that cannot talk.</summary>
[Collection("SuperDropEngine")]
public class SuperDropEngineConnectTests
{
    [Fact]
    public async Task ATypedAddressFindsTheComputerFromItsKeyAndHelloAndAsksNothing()
    {
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A");
        var b = await rig.NodeAsync("B Desk");
        var result = await a.Engine.ConnectAsync($"127.0.0.1:{b.Port}");
        Assert.Null(result.Sentence);
        Assert.Equal(b.Id, result.Found!.Id);
        Assert.Equal("B Desk", result.Found.Name);
        Assert.Equal("windows", result.Found.Os);
        Assert.Equal(b.Port, result.Endpoint!.Port);
        Assert.Null(result.Incompatible);
        await Task.Delay(300);
        Assert.Empty(b.Engine.Incoming);
        Assert.Empty(b.Questions);
        Assert.Empty(b.Engine.Pairings);
        // a retry that expects an ID: the right one finds it, another closes at once and adds nothing
        Assert.Equal(b.Id, (await a.Engine.ConnectAsync($"127.0.0.1:{b.Port}", expecting: b.Id)).Found!.Id);
        var wrong = await a.Engine.ConnectAsync($"127.0.0.1:{b.Port}", expecting: a.Id);
        Assert.Null(wrong.Found);
        Assert.Equal($"The secure connection to 127.0.0.1:{b.Port} failed.", wrong.Sentence);
        // the computer itself is not a second computer
        var self = await a.Engine.ConnectAsync($"127.0.0.1:{a.Port}");
        Assert.Null(self.Found);
        Assert.Equal("A is already on the map.", self.Sentence);
    }

    [Fact]
    public async Task EverySentenceOfWhatCanGoWrong()
    {
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A", timings: new SuperDropEngineTimings { Hello = TimeSpan.FromSeconds(2) });
        foreach (var bad in new[] { "", "http://x", "a b", "1.2.3.4:0", "1.2.3.4:65536", "::1", "x/y", "user@host" })
            Assert.Equal("That isn’t an address.", (await a.Engine.ConnectAsync(bad)).Sentence);
        // nothing listens
        int dead;
        using (var l = new TcpListener(IPAddress.Loopback, 0)) { l.Start(); dead = ((IPEndPoint)l.LocalEndpoint).Port; }
        Assert.Equal($"Nothing answered at 127.0.0.1:{dead}.", (await a.Engine.ConnectAsync($"127.0.0.1:{dead}")).Sentence);
        // something answers with bytes that are not TLS
        using var junk = new TcpListener(IPAddress.Loopback, 0);
        junk.Start();
        var junkPort = ((IPEndPoint)junk.LocalEndpoint).Port;
        _ = Task.Run(async () => { using var c = await junk.AcceptTcpClientAsync(); await c.GetStream().WriteAsync("HTTP/1.1 400 Bad Request\r\n\r\n"u8.ToArray()); await Task.Delay(500); });
        Assert.Equal($"The secure connection to 127.0.0.1:{junkPort} failed.", (await a.Engine.ConnectAsync($"127.0.0.1:{junkPort}")).Sentence);
        // a good TLS line that says something other than a hello
        using var identity = SuperDropIdentity.Generate();
        await using var listener = new SuperDropTlsListener(identity, new SuperDropTlsListenerOptions { LoopbackOnly = true });
        listener.Start();
        _ = Task.Run(async () =>
        {
            var line = await listener.Accepted.ReadAsync();
            await line.WriteFrameAsync(SuperDropRawFrame.Control, "{\"t\":\"nonsense\"}"u8.ToArray());
            await Task.Delay(500);
            line.Abort();
        });
        Assert.Equal($"127.0.0.1:{listener.Port} answered, but it isn’t Super Drop.", (await a.Engine.ConnectAsync($"127.0.0.1:{listener.Port}")).Sentence);
    }

    [Fact]
    public async Task ABlockedHiddenOrTiredComputerDoesNotTakeTheConnectionAndLearnsNothingOfTheCaller()
    {
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A");
        var b = await rig.NodeAsync("B");
        var text = $"127.0.0.1:{b.Port}";
        var taken = $"The computer at {text} didn’t take the connection.";
        b.Trust.Update(book => book.Block(a.Id, "A", DateTimeOffset.UtcNow));
        var blocked = await a.Engine.ConnectAsync(text);
        Assert.Null(blocked.Found);
        Assert.Equal(taken, blocked.Sentence);
        b.Trust.Update(book => book.Unblock(a.Id));
        b.Mode = SuperDropVisibility.Nobody;
        Assert.Equal(taken, (await a.Engine.ConnectAsync(text)).Sentence);
        b.Mode = SuperDropVisibility.Everyone;
        Assert.Null((await a.Engine.ConnectAsync(text)).Sentence);
        Assert.Empty(b.Questions);
    }

    [Fact]
    public async Task ComputersWithNoProtocolInCommonSayWhoNeedsTheUpdateAndNothingIsAsked()
    {
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A", protocols: [2], appVersion: "1.0.0");
        var older = await rig.NodeAsync("Old", protocols: [1], appVersion: "0.9.12");
        var newer = await rig.NodeAsync("New", protocols: [3, 4], appVersion: "2.0.0");
        var seen = new List<(string Name, SuperDropIncompatibility Why)>();
        a.Engine.PeerIncompatible += (peer, why) => { lock (seen) seen.Add((peer.Name, why)); };
        var overOlder = await a.Engine.ConnectAsync($"127.0.0.1:{older.Port}");
        Assert.NotNull(overOlder.Found);
        Assert.Equal($"The computer at 127.0.0.1:{older.Port} uses a version of Super Drop that this one can’t talk to.", overOlder.Sentence);
        Assert.Equal(SuperDropCompatibilityKind.PeerNeedsUpdate, overOlder.Incompatible!.Verdict.Kind);
        Assert.Equal("Old has Super Explorer 0.9.12, which can’t work with this one. It needs an update.", overOlder.Incompatible.Reason("Old"));
        var overNewer = await a.Engine.ConnectAsync($"127.0.0.1:{newer.Port}");
        Assert.Equal(SuperDropCompatibilityKind.ThisNeedsUpdate, overNewer.Incompatible!.Verdict.Kind);
        Assert.Equal("Newer version", overNewer.Incompatible.Subtitle);
        // an attempt to send: the sender fails with the version sentence, the receiver shows no question and marks the sender the same way
        var fx = rig.Folder();
        var sent = a.Send(newer, fx.File("x.txt"));
        await EngineRig.WaitAsync(() => sent.IsFinished, "ends");
        Assert.Equal(SuperDropOutgoingState.Failed, sent.State);
        Assert.Equal(SuperDropFailureKind.Version, sent.Outcome!.Failure);
        Assert.Empty(newer.Questions);
        await EngineRig.WaitAsync(() => seen.Count > 0 && seen.Any(s => s.Name == "New"), "this computer marks the other one");
        Assert.Equal(SuperDropCompatibilityKind.ThisNeedsUpdate, seen.First(s => s.Name == "New").Why.Verdict.Kind);
        var theirSeen = new List<string>();
        newer.Engine.PeerIncompatible += (peer, _) => theirSeen.Add(peer.Name);
        var again = a.Send(newer, fx.File("y.txt"));
        await EngineRig.WaitAsync(() => again.IsFinished && theirSeen.Count > 0, "the other side marks this one", 15);
        Assert.Contains("A", theirSeen);
        Assert.Empty(newer.Questions);
        Assert.Empty(EngineRig.Left(newer.Inbox.Path));
    }
}
