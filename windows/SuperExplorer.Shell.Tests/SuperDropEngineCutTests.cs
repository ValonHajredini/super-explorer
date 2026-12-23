using System.Security.Cryptography;
using System.Text.Json;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;
using Xunit.Abstractions;

namespace SuperExplorer.Shell.Tests;

/// <summary>
/// The line is cut, or the receiving process is killed, at many points of a transfer of one big file and many small ones. Right after the cut the record on disk is read and held against the files: nothing it calls
/// finished may be missing or wrong, and the half-written file must hold at least what the record says. Then the transfer goes on, every hash comes out right, and no more is sent than the record lacked.
/// </summary>
[Collection("SuperDropEngine")]
public class SuperDropEngineCutTests(ITestOutputHelper output)
{
    private static readonly SuperDropEngineCapabilities Caps = new() { Resume = true, Pair = false };
    private const long Throttle = 12L << 20;

    private static string Sha(string path) { using var s = File.OpenRead(path); return Convert.ToHexString(SHA256.HashData(s)); }

    /// <summary>One 6 MiB file, 80 small ones (1 KB to 200 KB, a few past the size a worker keeps in memory) and a few of exactly nothing.</summary>
    private static long MakeTree(TempFolder fx, int seed)
    {
        var random = new Random(seed);
        long total = 0;
        void Make(string name, int size)
        {
            var path = fx.At("data/" + name);
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            var bytes = new byte[size];
            random.NextBytes(bytes);
            File.WriteAllBytes(path, bytes);
            total += size;
        }
        Make("big.bin", 6 << 20);
        for (var i = 0; i < 80; i++) Make($"small/{i / 20}/f{i:D3}.bin", i % 40 == 7 ? 300_000 : i % 13 == 5 ? 0 : random.Next(1_000, 200_000));
        return total;
    }

    private sealed record Rec(int Next, long At, List<SuperDropEntry> Entries, string Holder);

    private static Rec ReadRecord(EngineNode b)
    {
        var holder = Directory.EnumerateDirectories(b.Inbox.Path, ".se-*").Single();
        using var progress = JsonDocument.Parse(File.ReadAllBytes(Path.Combine(holder, ".resume.json")));
        using var list = JsonDocument.Parse(File.ReadAllBytes(Path.Combine(holder, ".list.json")));
        var entries = new List<SuperDropEntry>();
        foreach (var part in list.RootElement.GetProperty("parts").EnumerateArray())
            if (SuperDropMessages.Decode(System.Text.Encoding.UTF8.GetBytes(part.GetString()!)).Message is SuperDropMessage.ListPart lp) entries.AddRange(lp.Entries);
        return new Rec(progress.RootElement.GetProperty("next").GetInt32(), progress.RootElement.GetProperty("at").GetInt64(), entries, holder);
    }

    /// <summary>What the record says is on the disk is on the disk; returns the bytes it counts as safe.</summary>
    private static long CheckRecord(Rec rec, TempFolder fx, string label)
    {
        long safe = 0;
        for (var i = 0; i < rec.Next; i++)
        {
            var e = rec.Entries[i];
            if (e.Kind != SuperDropEntryKind.File) continue;
            var path = Path.Combine(rec.Holder, e.Path.Replace('/', '\\'));
            Assert.True(File.Exists(path), $"{label}: record names {e.Path} finished but it is not there");
            Assert.True(new FileInfo(path).Length == e.Size, $"{label}: record names {e.Path} finished but it holds {new FileInfo(path).Length} of {e.Size}");
            Assert.True(Sha(path) == Sha(fx.At(e.Path)), $"{label}: record names {e.Path} finished but its bytes are wrong");
            safe += e.Size;
        }
        if (rec.Next < rec.Entries.Count && rec.At > 0)
        {
            var e = rec.Entries[rec.Next];
            var path = Path.Combine(rec.Holder, e.Path.Replace('/', '\\'));
            Assert.True(File.Exists(path), $"{label}: record has {rec.At} bytes of {e.Path} but the file is not there");
            using var held = File.OpenRead(path);
            Assert.True(held.Length >= rec.At, $"{label}: record has {rec.At} bytes of {e.Path} but only {held.Length} are on disk");
            var a = new byte[rec.At]; held.ReadExactly(a);
            var b = new byte[rec.At]; using (var source = File.OpenRead(fx.At(e.Path))) source.ReadExactly(b);
            Assert.True(a.AsSpan().SequenceEqual(b), $"{label}: the part of {e.Path} the record vouches for is wrong");
            safe += rec.At;
        }
        return safe;
    }

    private static void AssertAllHashes(TempFolder fx, EngineNode b)
    {
        foreach (var file in Directory.EnumerateFiles(fx.At("data"), "*", SearchOption.AllDirectories))
            Assert.Equal(Sha(file), Sha(Path.Combine(b.Inbox.Path, "data", Path.GetRelativePath(fx.At("data"), file))));
        Assert.Equal(Directory.EnumerateFiles(fx.At("data"), "*", SearchOption.AllDirectories).Count(), Directory.EnumerateFiles(Path.Combine(b.Inbox.Path, "data"), "*", SearchOption.AllDirectories).Count());
    }

    [Fact]
    public async Task TwentyFourCutsAtRandomPointsKeepTheRecordTrueAndResendOnlyWhatItLacked()
    {
        for (var seed = 1; seed <= 24; seed++)
        {
            await using var rig = new EngineRig();
            var a = await rig.NodeAsync("A", caps: Caps, timings: new SuperDropEngineTimings { RetryDelay = _ => TimeSpan.FromMilliseconds(300) });
            var b = await rig.NodeAsync("B", caps: Caps, timings: new SuperDropEngineTimings { RetryDelay = _ => TimeSpan.FromMilliseconds(300) });
            var proxy = rig.Proxy(a, b, Throttle);
            var fx = rig.Folder();
            var total = MakeTree(fx, seed);
            var sent = a.Send(b, fx.At("data"));
            var q = await b.NextQuestionAsync();
            b.Engine.Answer(q.TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Test);
            var target = (long)(total * (0.05 + 0.9 * new Random(seed * 7919).NextDouble()));
            await EngineRig.WaitAsync(() => q.Bytes >= target, $"seed {seed}: {target >> 10} KiB arrived", 60);
            proxy.Cut();
            await EngineRig.WaitAsync(() => q.State == SuperDropIncomingState.Paused && sent.State == SuperDropOutgoingState.Paused, $"seed {seed}: both pause", 30);
            var received = q.Bytes;
            var rec = ReadRecord(b);
            var safe = CheckRecord(rec, fx, $"seed {seed}");
            Assert.True(safe <= received, $"seed {seed}: the record counts {safe} but only {received} arrived");
            Assert.True(safe >= received - 300_000, $"seed {seed}: the record counts {safe} of {received}: more than one small file in memory was lost");
            var before = proxy.Up;
            proxy.Restore();
            a.Engine.PeerAppeared(b.Id);
            await EngineRig.WaitAsync(() => sent.IsFinished && q.IsFinished, $"seed {seed}: ends", 90);
            Assert.True(SuperDropOutgoingState.Sent == sent.State, $"state {sent.State}: {sent.Sentence} / {sent.Outcome?.Kind} {sent.Outcome?.Failure} {sent.Outcome?.PeerCode} B-log: {string.Join(" | ", b.Engine.LogLines.TakeLast(8))}");
            Assert.Equal(SuperDropIncomingState.Saved, q.State);
            AssertAllHashes(fx, b);
            var resent = proxy.Up - before;
            Assert.True(resent <= total - safe + (1536 << 10), $"seed {seed}: {resent} sent again, the record lacked {total - safe}");
            Assert.Single(b.Questions);
            Assert.Empty(Directory.EnumerateDirectories(b.Inbox.Path, ".se-*"));
        }
        output.WriteLine("24 seeds: records true, hashes right, resend bounded by what the record lacked");
    }

    /// <summary>
    /// §13.5 with the flush on its own task: the flush is made slow (1 s), the line goes on receiving meanwhile, and the record on disk is read every 10 ms. It must never name more of the partial file than a
    /// flush has finished making durable (the offset noted when that flush STARTED), however far the file has come by the time the record is written.
    /// </summary>
    [Fact]
    public async Task TheRecordNeverNamesMoreThanWasFlushedWhileTheLineGoesOn()
    {
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A", caps: Caps);
        var b = await rig.NodeAsync("B", caps: Caps);
        var proxy = rig.Proxy(a, b, 8L << 20);
        var fx = rig.Folder();
        var bytes = new byte[40 << 20];
        new Random(5).NextBytes(bytes);
        File.WriteAllBytes(fx.At("big.bin"), bytes);
        long flushedUpTo = 0, started = 0, receivedWhileFlushing = 0;
        EngineNode? receiver = b;
        SuperDropIncoming? card = null;
        SuperDropFileSink.FlushStarted = upTo => { Interlocked.Increment(ref started); var seen = card?.Bytes ?? 0; Thread.Sleep(1000); Interlocked.Add(ref receivedWhileFlushing, Math.Max(0, (card?.Bytes ?? 0) - seen)); };
        SuperDropFileSink.FlushDone = upTo => Interlocked.Exchange(ref flushedUpTo, Math.Max(Interlocked.Read(ref flushedUpTo), upTo));
        try
        {
            var sent = a.Send(b, fx.At("big.bin"));
            card = await b.NextQuestionAsync();
            b.Engine.Answer(card.TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Test);
            long highest = 0;
            var violations = new List<string>();
            while (!(sent.IsFinished && card.IsFinished))
            {
                try
                {
                    var holder = Directory.EnumerateDirectories(receiver.Inbox.Path, ".se-*").FirstOrDefault();
                    if (holder is not null)
                    {
                        var before = Interlocked.Read(ref flushedUpTo);
                        using var progress = JsonDocument.Parse(File.ReadAllBytes(Path.Combine(holder, ".resume.json")));
                        var at = progress.RootElement.GetProperty("at").GetInt64();
                        var next = progress.RootElement.GetProperty("next").GetInt32();
                        highest = Math.Max(highest, at);
                        // read the flushed mark AFTER the record: a record written after a flush finished may name up to that flush's offset
                        if (next == 0 && at > Interlocked.Read(ref flushedUpTo)) violations.Add($"record names {at} but only {Interlocked.Read(ref flushedUpTo)} was flushed (before: {before})");
                    }
                }
                catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { }
                await Task.Delay(10);
            }
            Assert.Empty(violations);
            Assert.True(Interlocked.Read(ref started) >= 1, "a record fell due, so a flush was asked for");
            Assert.True(highest > 0, "a record that names part of the file was written");
            Assert.True(Interlocked.Read(ref receivedWhileFlushing) > 0, "the line went on receiving while the flush was under way");
            Assert.Equal(SuperDropIncomingState.Saved, card.State);
        }
        finally { SuperDropFileSink.FlushStarted = null; SuperDropFileSink.FlushDone = null; proxy.Restore(); }
    }

    [Fact]
    public async Task TheReceivingProcessKilledInTheMiddleContinuesFromWhatItsRecordSaid()
    {
        for (var seed = 101; seed <= 108; seed++)
        {
            await using var rig = new EngineRig();
            var timings = new SuperDropEngineTimings { RetryDelay = _ => TimeSpan.FromMilliseconds(300) };
            var a = await rig.NodeAsync("A", caps: Caps, timings: timings);
            var b = await rig.NodeAsync("B", caps: Caps, timings: timings);
            var proxy = rig.Proxy(a, b, Throttle);
            var fx = rig.Folder();
            var total = MakeTree(fx, seed);
            var sent = a.Send(b, fx.At("data"));
            var q = await b.NextQuestionAsync();
            b.Engine.Answer(q.TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Test);
            var target = (long)(total * (0.1 + 0.8 * new Random(seed * 31).NextDouble()));
            await EngineRig.WaitAsync(() => q.Bytes >= target, $"seed {seed}: part arrived", 60);
            var received = q.Bytes;
            await b.CrashAndRestartAsync(); // no record written, nothing removed, no goodbye
            var rec = ReadRecord(b);
            var safe = CheckRecord(rec, fx, $"seed {seed} after the kill");
            Assert.True(safe <= received + 300_000, $"seed {seed}: the record counts {safe}, more than the {received} that arrived");
            var before = proxy.Up;
            var q2 = b.Engine.Incoming.Single(i => !i.IsFinished);
            Assert.Equal(SuperDropIncomingState.Paused, q2.State);
            a.Engine.PeerAppeared(b.Id);
            await EngineRig.WaitAsync(() => sent.IsFinished && q2.IsFinished, $"seed {seed}: ends", 90);
            Assert.True(SuperDropOutgoingState.Sent == sent.State, $"state {sent.State}: {sent.Sentence} / {sent.Outcome?.Kind} {sent.Outcome?.Failure} {sent.Outcome?.PeerCode} B-log: {string.Join(" | ", b.Engine.LogLines.TakeLast(8))}");
            AssertAllHashes(fx, b);
            var resent = proxy.Up - before;
            Assert.True(resent <= total - safe + (1536 << 10), $"seed {seed}: {resent} sent again, the record lacked {total - safe}");
            Assert.Single(b.Questions);
        }
    }
}
