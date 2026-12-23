using System.Security.Cryptography;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;
using Xunit.Abstractions;

namespace SuperExplorer.Shell.Tests;

/// <summary>§13 through the engine: a line cut in the middle goes on from the last safe byte, on a cut line and after each side was quit and started again.</summary>
[Collection("SuperDropEngine")]
public class SuperDropEngineResumeTests(ITestOutputHelper output)
{
    private static readonly SuperDropEngineCapabilities Caps = new() { Resume = true, Pair = false };
    private static SuperDropEngineTimings Quick() => new() { RetryDelay = _ => TimeSpan.FromMilliseconds(300) };

    private static string RandomFile(TempFolder fx, string name, long bytes)
    {
        var path = fx.At(name);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        using var f = new FileStream(path, FileMode.Create);
        var chunk = new byte[1 << 20];
        new Random(name.GetHashCode()).NextBytes(chunk);
        for (long left = bytes; left > 0; left -= chunk.Length) f.Write(chunk, 0, (int)Math.Min(chunk.Length, left));
        return path;
    }

    private static string Sha(string path) { using var s = File.OpenRead(path); return Convert.ToHexString(SHA256.HashData(s)); }

    private static async Task<(EngineNode A, EngineNode B, LineProxy Proxy)> PairOfNodesAsync(EngineRig rig, long throttle = 8 << 20)
    {
        var a = await rig.NodeAsync("A", caps: Caps, timings: Quick());
        var b = await rig.NodeAsync("B", caps: Caps, timings: Quick());
        return (a, b, rig.Proxy(a, b, throttle));
    }

    [Fact]
    public async Task ACutLineInTheMiddleOfABigFileGoesOnFromTheLastSafeByteWithTheHashRight()
    {
        await using var rig = new EngineRig();
        var (a, b, proxy) = await PairOfNodesAsync(rig);
        var fx = rig.Folder();
        var file = RandomFile(fx, "big.bin", 48L << 20);
        var sent = a.Send(b, file);
        var q = await b.NextQuestionAsync();
        b.Engine.Answer(q.TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Test);
        var shown = new List<long>();
        sent.Changed += _ => { lock (shown) shown.Add(sent.Bytes); };
        await EngineRig.WaitAsync(() => q.Bytes > 12L << 20, "a good part arrived", 60);
        proxy.Cut();
        await EngineRig.WaitAsync(() => q.State == SuperDropIncomingState.Paused && sent.State == SuperDropOutgoingState.Paused, "both pause", 20);
        Assert.Equal("Paused — waiting for A", q.Sentence);
        Assert.Equal("Paused — waiting for B", sent.Sentence);
        Assert.False(q.IsFinished);
        Assert.False(sent.IsFinished);
        var before = proxy.Up;
        var heldBytes = q.Bytes;
        // the working folder is still there, with the file's part and the record
        var holder = Directory.EnumerateDirectories(b.Inbox.Path, ".se-*").Single();
        Assert.True(File.Exists(Path.Combine(holder, ".list.json")));
        Assert.True(File.Exists(Path.Combine(holder, ".resume.json")));
        proxy.Restore();
        a.Engine.PeerAppeared(b.Id);
        await EngineRig.WaitAsync(() => sent.State == SuperDropOutgoingState.Sent && q.State == SuperDropIncomingState.Saved, "it goes on and ends", 90);
        Assert.Equal(Sha(file), Sha(Path.Combine(b.Inbox.Path, "big.bin")));
        Assert.Single(b.Questions); // the person is not asked again
        Assert.Empty(Directory.EnumerateDirectories(b.Inbox.Path, ".se-*"));
        // not from the start again: after the cut only about what was missing went over (plus the hellos)
        var after = proxy.Up - before;
        output.WriteLine($"held {heldBytes >> 20} MiB, resent {after >> 20} MiB of 48");
        Assert.True(after < (48L << 20) - (heldBytes / 2), "more than what was missing was sent again");
        // the bar never went back over the pause
        lock (shown) for (var i = 1; i < shown.Count; i++) Assert.True(shown[i] >= shown[i - 1] - 1, $"the bar went back: {shown[i - 1]} -> {shown[i]}");
    }

    private static async Task<(SuperDropOutgoing Sent, SuperDropIncoming Q)> StartAndAcceptAsync(EngineNode a, EngineNode b, params string[] paths)
    {
        var skip = b.Questions.Count;
        var sent = a.Send(b, paths);
        var q = await b.NextQuestionAsync(skip);
        b.Engine.Answer(q.TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Test);
        return (sent, q);
    }

    private static async Task CutAndPauseAsync(LineProxy proxy, SuperDropOutgoing sent, SuperDropIncoming q)
    {
        proxy.Cut();
        await EngineRig.WaitAsync(() => q.State == SuperDropIncomingState.Paused && sent.State == SuperDropOutgoingState.Paused, "both pause", 20);
    }

    private static async Task GoOnAsync(EngineNode a, EngineNode b, LineProxy proxy, SuperDropOutgoing sent, SuperDropIncoming q)
    {
        proxy.Restore();
        a.Engine.PeerAppeared(b.Id);
        await EngineRig.WaitAsync(() => sent.IsFinished && q.IsFinished, "it goes on and ends", 90);
    }

    [Fact]
    public async Task ACutLineInTheMiddleOfManyFilesKeepsTheFinishedOnesAndEndsWithTheSameTree()
    {
        await using var rig = new EngineRig();
        var (a, b, proxy) = await PairOfNodesAsync(rig, 10 << 20);
        var fx = rig.Folder();
        for (var i = 0; i < 160; i++) RandomFile(fx, $"set/part{i / 40}/f{i:D3}.bin", 256 * 1024 + i * 7);
        var (sent, q) = await StartAndAcceptAsync(a, b, fx.At("set"));
        await EngineRig.WaitAsync(() => q.FilesDone >= 60, "sixty files are in", 60);
        await CutAndPauseAsync(proxy, sent, q);
        var done = q.FilesDone;
        Assert.True(done >= 40, "what was finished is kept");
        await GoOnAsync(a, b, proxy, sent, q);
        Assert.Equal(SuperDropOutgoingState.Sent, sent.State);
        Assert.Equal(SuperDropIncomingState.Saved, q.State);
        EngineRig.AssertSameTree(fx.At("set"), Path.Combine(b.Inbox.Path, "set"));
        foreach (var file in Directory.EnumerateFiles(fx.At("set"), "*", SearchOption.AllDirectories))
            Assert.Equal(Sha(file), Sha(Path.Combine(b.Inbox.Path, "set", Path.GetRelativePath(fx.At("set"), file))));
        Assert.Single(b.Questions);
    }

    [Fact]
    public async Task BothSidesQuitAndStartedAgainContinueByThemselves()
    {
        await using var rig = new EngineRig();
        var (a, b, proxy) = await PairOfNodesAsync(rig);
        var fx = rig.Folder();
        var file = RandomFile(fx, "big.bin", 40L << 20);
        var (sent, q) = await StartAndAcceptAsync(a, b, file);
        await EngineRig.WaitAsync(() => q.Bytes > 10L << 20, "a good part arrived", 60);
        // a junk working folder nobody holds is swept at the start; the paused one is kept
        var junk = Path.Combine(b.Inbox.Path, ".se-junk00000001");
        new SuperDropStagingLedger(b.User.Path).Register(junk);
        Directory.CreateDirectory(junk);
        await Task.WhenAll(a.RestartAsync(), b.RestartAsync());
        Assert.False(Directory.Exists(junk), "a folder with no record is removed");
        var sent2 = a.Engine.Outgoing.Single(o => !o.IsFinished);
        var q2 = b.Engine.Incoming.Single(i => !i.IsFinished);
        Assert.Equal(SuperDropOutgoingState.Paused, sent2.State);
        Assert.Equal(SuperDropIncomingState.Paused, q2.State);
        Assert.Equal("Paused — waiting for A", q2.Sentence);
        await EngineRig.WaitAsync(() => sent2.IsFinished && q2.IsFinished, "it goes on by itself and ends", 120);
        Assert.Equal(SuperDropOutgoingState.Sent, sent2.State);
        Assert.Equal(SuperDropIncomingState.Saved, q2.State);
        Assert.Equal(Sha(file), Sha(Path.Combine(b.Inbox.Path, "big.bin")));
        Assert.Single(b.Questions);
        Assert.Empty(Directory.GetFiles(Path.Combine(a.User.Path, "superdrop", "outgoing"), "*.json"));
        Assert.Empty(Directory.EnumerateDirectories(b.Inbox.Path, ".se-*"));
    }

    [Fact]
    public async Task AFileThatChangedWhileTheLineWasDownGoesAgainFromTheStartWithItsNewSize()
    {
        await using var rig = new EngineRig();
        var (a, b, proxy) = await PairOfNodesAsync(rig);
        var fx = rig.Folder();
        var grow = RandomFile(fx, "grow.bin", 32L << 20);
        var (sent, q) = await StartAndAcceptAsync(a, b, grow);
        await EngineRig.WaitAsync(() => q.Bytes > 8L << 20, "part arrived", 60);
        await CutAndPauseAsync(proxy, sent, q);
        // it grows (the size changed: a `change` and a `go`)
        using (var f = new FileStream(grow, FileMode.Append)) f.Write(new byte[3 << 20].Select((_, i) => (byte)(i * 31)).ToArray());
        await GoOnAsync(a, b, proxy, sent, q);
        Assert.Equal(SuperDropOutgoingState.Sent, sent.State);
        Assert.Equal(new FileInfo(grow).Length, new FileInfo(Path.Combine(b.Inbox.Path, "grow.bin")).Length);
        Assert.Equal(Sha(grow), Sha(Path.Combine(b.Inbox.Path, "grow.bin")));
    }

    [Fact]
    public async Task AFileRewrittenWithTheSameSizeIsSentAgainFromTheStart()
    {
        await using var rig = new EngineRig();
        var (a, b, proxy) = await PairOfNodesAsync(rig);
        var fx = rig.Folder();
        var file = RandomFile(fx, "same.bin", 32L << 20);
        var (sent, q) = await StartAndAcceptAsync(a, b, file);
        await EngineRig.WaitAsync(() => q.Bytes > 8L << 20, "part arrived", 60);
        await CutAndPauseAsync(proxy, sent, q);
        var other = new byte[32 << 20];
        new Random(77).NextBytes(other);
        File.WriteAllBytes(file, other);
        await GoOnAsync(a, b, proxy, sent, q);
        Assert.Equal(SuperDropOutgoingState.Sent, sent.State);
        Assert.Equal(Sha(file), Sha(Path.Combine(b.Inbox.Path, "same.bin"))); // not a mix of the old part and the new rest
    }

    [Fact]
    public async Task OnlyTheSameComputerCanResumeAndAnythingElseWritesNothing()
    {
        await using var rig = new EngineRig();
        var (a, b, proxy) = await PairOfNodesAsync(rig);
        var fx = rig.Folder();
        var file = RandomFile(fx, "big.bin", 40L << 20);
        var (sent, q) = await StartAndAcceptAsync(a, b, file);
        await EngineRig.WaitAsync(() => q.Bytes > 8L << 20, "part arrived", 60);
        await CutAndPauseAsync(proxy, sent, q);
        var holder = Directory.EnumerateDirectories(b.Inbox.Path, ".se-*").Single();
        var record = File.ReadAllBytes(Path.Combine(holder, ".resume.json"));
        var partial = Directory.GetFiles(holder, "big.bin").Select(f => new FileInfo(f).Length).Single();
        // another computer asks with the right id
        await using (var stranger = await RawPeer.ConnectAsync(b))
        {
            await stranger.SendHello(resume: true);
            await stranger.ExpectAsync<SuperDropMessage.Hello>();
            await stranger.Send(new SuperDropMessage.Resume(q.TransferId));
            Assert.Equal("unknown", (await stranger.ExpectAsync<SuperDropMessage.Error>()).Code);
        }
        // the right computer asks for an id nobody holds: the same words, no detail
        await using (var right = await RawPeer.ConnectAsync(b, a.Identity))
        {
            await right.SendHello(resume: true);
            await right.ExpectAsync<SuperDropMessage.Hello>();
            await right.Send(new SuperDropMessage.Resume("ffffffffffffffffffffffffffffffff"));
            Assert.Equal("unknown", (await right.ExpectAsync<SuperDropMessage.Error>()).Code);
        }
        // a peer that did not say resume:1 gets nothing either
        await using (var plain = await RawPeer.ConnectAsync(b, a.Identity))
        {
            await plain.SendHello(resume: false);
            await plain.ExpectAsync<SuperDropMessage.Hello>();
            await plain.Send(new SuperDropMessage.Resume(q.TransferId));
            Assert.Equal("unknown", (await plain.ExpectAsync<SuperDropMessage.Error>()).Code);
        }
        await Task.Delay(300);
        Assert.Equal(record, File.ReadAllBytes(Path.Combine(holder, ".resume.json")));
        Assert.Equal(partial, new FileInfo(Directory.GetFiles(holder, "big.bin").Single()).Length);
        Assert.Equal(SuperDropIncomingState.Paused, q.State);
        // the real one goes on, and when it is over a late resume is answered saved
        await GoOnAsync(a, b, proxy, sent, q);
        Assert.Equal(Sha(file), Sha(Path.Combine(b.Inbox.Path, "big.bin")));
        await using var late = await RawPeer.ConnectAsync(b, a.Identity);
        await late.SendHello(resume: true);
        await late.ExpectAsync<SuperDropMessage.Hello>();
        await late.Send(new SuperDropMessage.Resume(q.TransferId));
        await late.ExpectAsync<SuperDropMessage.Saved>();
    }

    [Fact]
    public async Task AfterTwentyFourHoursBothSayNoContactAndTryAgainAndRemoveWork()
    {
        await using var rig = new EngineRig();
        var timings = new SuperDropEngineTimings { RetryDelay = _ => TimeSpan.FromMilliseconds(300), ContactLimit = TimeSpan.FromSeconds(2) };
        var a = await rig.NodeAsync("A", caps: Caps, timings: timings);
        var b = await rig.NodeAsync("B", caps: Caps, timings: timings);
        var proxy = rig.Proxy(a, b, 8 << 20);
        var fx = rig.Folder();
        var file = RandomFile(fx, "big.bin", 40L << 20);
        var (sent, q) = await StartAndAcceptAsync(a, b, file);
        await EngineRig.WaitAsync(() => q.Bytes > 8L << 20, "part arrived", 60);
        await CutAndPauseAsync(proxy, sent, q);
        await EngineRig.WaitAsync(() => q.State == SuperDropIncomingState.NoContact && sent.State == SuperDropOutgoingState.NoContact, "no contact", 20);
        Assert.Equal("No contact with A for 24 hours", q.Sentence);
        Assert.Equal("No contact with B for 24 hours", sent.Sentence);
        var attempts = sent.Attempts;
        await Task.Delay(800);
        Assert.Equal(attempts, sent.Attempts); // it stopped waiting
        // Try again: wait another 24 hours, the sender looks again at once
        proxy.Restore();
        a.Engine.TryAgain(sent.TransferId);
        b.Engine.TryAgain(q.TransferId);
        await EngineRig.WaitAsync(() => sent.IsFinished && q.IsFinished, "it goes on", 90);
        Assert.Equal(Sha(file), Sha(Path.Combine(b.Inbox.Path, "big.bin")));
        // and Remove on a second one
        var file2 = RandomFile(fx, "second.bin", 40L << 20);
        proxy.Restore();
        var (sent2, q2) = await StartAndAcceptAsync(a, b, file2);
        await EngineRig.WaitAsync(() => q2.Bytes > 8L << 20, "part arrived", 60);
        await CutAndPauseAsync(proxy, sent2, q2);
        await EngineRig.WaitAsync(() => q2.State == SuperDropIncomingState.NoContact && sent2.State == SuperDropOutgoingState.NoContact, "no contact again", 20);
        b.Engine.Remove(q2.TransferId);
        a.Engine.Remove(sent2.TransferId);
        Assert.True(q2.IsFinished && sent2.IsFinished);
        Assert.Empty(Directory.EnumerateDirectories(b.Inbox.Path, ".se-*"));
        Assert.Empty(Directory.GetFiles(Path.Combine(a.User.Path, "superdrop", "outgoing"), "*.json"));
        proxy.Restore();
        await using var late = await RawPeer.ConnectAsync(b, a.Identity);
        await late.SendHello(resume: true);
        await late.ExpectAsync<SuperDropMessage.Hello>();
        await late.Send(new SuperDropMessage.Resume(q2.TransferId));
        Assert.Equal("unknown", (await late.ExpectAsync<SuperDropMessage.Error>()).Code);
    }

    [Fact]
    public async Task ALineThatGoesSilentIsDeadAfterFifteenSecondsOfNothingAndPausesTheTransfer()
    {
        await using var rig = new EngineRig();
        // the real numbers would make this test 15 s long: the same rule with the clock turned down (ping 0.4 s, dead after 2 s)
        var timings = new SuperDropEngineTimings { RetryDelay = _ => TimeSpan.FromMilliseconds(300), Ping = TimeSpan.FromMilliseconds(400), Dead = TimeSpan.FromSeconds(2) };
        var a = await rig.NodeAsync("A", caps: Caps, timings: timings);
        var b = await rig.NodeAsync("B", caps: Caps, timings: timings);
        var proxy = rig.Proxy(a, b, 8 << 20);
        var fx = rig.Folder();
        var file = RandomFile(fx, "big.bin", 40L << 20);
        var (sent, q) = await StartAndAcceptAsync(a, b, file);
        await EngineRig.WaitAsync(() => q.Bytes > 6L << 20, "part arrived", 60);
        proxy.Stalled = true; // nothing is cut; nothing comes either
        await EngineRig.WaitAsync(() => q.State == SuperDropIncomingState.Paused && sent.State == SuperDropOutgoingState.Paused, "both call the line dead", 20);
        proxy.Stalled = false;
        proxy.Cut();
        await GoOnAsync(a, b, proxy, sent, q);
        Assert.Equal(Sha(file), Sha(Path.Combine(b.Inbox.Path, "big.bin")));
    }

    [Fact]
    public async Task AQuestionNobodyAnswersStaysOpenForThirtySecondsOnAPingedLineAndThenGoesOn()
    {
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A", caps: Caps);
        var b = await rig.NodeAsync("B", caps: Caps);
        var fx = rig.Folder();
        var sent = a.Send(b, fx.File("x.txt", "later"));
        var q = await b.NextQuestionAsync();
        await Task.Delay(TimeSpan.FromSeconds(31));
        Assert.Equal(SuperDropIncomingState.Asking, q.State);
        Assert.True(q.Question.IsOpen);
        Assert.False(sent.IsFinished);
        Assert.Equal(SuperDropOutgoingState.Waiting, sent.State);
        b.Engine.Answer(q.TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Card);
        await EngineRig.WaitAsync(() => sent.IsFinished && q.IsFinished, "it ends", 20);
        Assert.Equal(SuperDropOutgoingState.Sent, sent.State);
        Assert.Equal("later", File.ReadAllText(Path.Combine(b.Inbox.Path, "x.txt")));
    }

    [Fact]
    public async Task ALineThatBreaksBeforeTheAnswerIsSeenIsAPauseAndTheAnswerThenIsNoAnswer()
    {
        await using var rig = new EngineRig();
        var (a, b, proxy) = await PairOfNodesAsync(rig);
        var fx = rig.Folder();
        var sent = a.Send(b, fx.File("x.txt", "never asked twice"));
        var q = await b.NextQuestionAsync();
        proxy.Cut();
        await EngineRig.WaitAsync(() => sent.State == SuperDropOutgoingState.Paused, "the sender pauses", 20);
        await EngineRig.WaitAsync(() => q.IsFinished, "the question died with its line", 20);
        proxy.Restore();
        a.Engine.PeerAppeared(b.Id);
        await EngineRig.WaitAsync(() => sent.IsFinished, "the resume is answered unknown", 30);
        Assert.Equal(SuperDropOutgoingState.NoAnswer, sent.State);
        Assert.Equal("No answer", sent.Sentence);
        Assert.Empty(EngineRig.Left(b.Inbox.Path));
    }

    [Fact]
    public async Task MoreBytesOnDiskThanTheRecordSaysAreCutOffAndTheHashStillComesOutRight()
    {
        await using var rig = new EngineRig();
        var (a, b, proxy) = await PairOfNodesAsync(rig);
        var fx = rig.Folder();
        var file = RandomFile(fx, "big.bin", 32L << 20);
        var (sent, q) = await StartAndAcceptAsync(a, b, file);
        await EngineRig.WaitAsync(() => q.Bytes > 26L << 20, "part arrived", 60);
        await CutAndPauseAsync(proxy, sent, q);
        // a crash may leave more in the partial file than the record says (§13.5 rule 3): junk is appended after the record
        var holder = Directory.EnumerateDirectories(b.Inbox.Path, ".se-*").Single();
        using (var f = new FileStream(Directory.GetFiles(holder, "big.bin").Single(), FileMode.Append)) f.Write(new byte[8 << 20].Select(_ => (byte)0xEE).ToArray());
        await GoOnAsync(a, b, proxy, sent, q);
        Assert.Equal(SuperDropOutgoingState.Sent, sent.State);
        Assert.Equal(Sha(file), Sha(Path.Combine(b.Inbox.Path, "big.bin")));
    }

    [Fact]
    public async Task ADamagedRecordMeansTheTransferCannotGoOnAndTheSenderIsToldItIsGone()
    {
        await using var rig = new EngineRig();
        var (a, b, proxy) = await PairOfNodesAsync(rig);
        var fx = rig.Folder();
        var file = RandomFile(fx, "big.bin", 32L << 20);
        var (sent, q) = await StartAndAcceptAsync(a, b, file);
        await EngineRig.WaitAsync(() => q.Bytes > 8L << 20, "part arrived", 60);
        await CutAndPauseAsync(proxy, sent, q); // the line stays down: a sender that comes back would write a good record over the damaged one
        await a.Engine.PauseAllAsync();
        await b.Engine.PauseAllAsync();
        var holder = Directory.EnumerateDirectories(b.Inbox.Path, ".se-*").Single();
        File.WriteAllText(Path.Combine(holder, ".resume.json"), "{ not json");
        await b.RestartAsync();
        await a.RestartAsync();
        Assert.Empty(Directory.EnumerateDirectories(b.Inbox.Path, ".se-*"));
        proxy.Restore();
        var sent2 = a.Engine.Outgoing.Single(o => !o.IsFinished || o.TransferId == sent.TransferId);
        await EngineRig.WaitAsync(() => sent2.IsFinished, "the sender is told", 30);
        Assert.Equal("B no longer has this transfer", sent2.Sentence);
        Assert.Empty(Directory.GetFiles(Path.Combine(a.User.Path, "superdrop", "outgoing"), "*.json"));
    }

    [Fact]
    public async Task TriggersNeverMakeAnAttemptMoreOftenThanEveryFiveSeconds()
    {
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A", caps: Caps); // the real schedule: 5, 10, 20, 40, then 60 s
        var b = await rig.NodeAsync("B", caps: Caps);
        var proxy = rig.Proxy(a, b, 8 << 20);
        var fx = rig.Folder();
        var file = RandomFile(fx, "big.bin", 32L << 20);
        var (sent, q) = await StartAndAcceptAsync(a, b, file);
        await EngineRig.WaitAsync(() => q.Bytes > 6L << 20, "part arrived", 60);
        await CutAndPauseAsync(proxy, sent, q); // the proxy stays down: every attempt fails
        a.Engine.PeerAppeared(b.Id);
        await EngineRig.WaitAsync(() => sent.Attempts >= 1, "the first trigger acts at once", 5);
        var attempts = sent.Attempts;
        for (var i = 0; i < 10; i++) { a.Engine.PeerAppeared(b.Id); a.Engine.NetworkChanged(); a.Engine.Woke(); await Task.Delay(150); }
        Assert.InRange(sent.Attempts - attempts, 0, 0);
        await EngineRig.WaitAsync(() => sent.Attempts > attempts, "after the five seconds the next one comes", 10);
        Assert.InRange(sent.Attempts - attempts, 1, 1);
        proxy.Restore();
        a.Engine.PeerAppeared(b.Id);
        await EngineRig.WaitAsync(() => sent.IsFinished && q.IsFinished, "it goes on", 90);
        Assert.Equal(Sha(file), Sha(Path.Combine(b.Inbox.Path, "big.bin")));
    }
}
