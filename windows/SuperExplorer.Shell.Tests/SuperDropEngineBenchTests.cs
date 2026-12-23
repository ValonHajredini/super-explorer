using System.Diagnostics;
using System.Security.Cryptography;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;
using Xunit.Abstractions;

namespace SuperExplorer.Shell.Tests;

/// <summary>Times (rule book §15.7): many small files against one big one, over real TLS and real files. Set SE_BENCH=1; the numbers are printed.</summary>
[Collection("SuperDropEngine")]
public class SuperDropEngineBenchTests(ITestOutputHelper output)
{
    private static bool On => Environment.GetEnvironmentVariable("SE_BENCH") == "1";

    private async Task<TimeSpan> RunAsync(EngineRig rig, EngineNode a, EngineNode b, string path)
    {
        var skip = b.Questions.Count;
        var watch = Stopwatch.StartNew();
        var sent = a.Send(b, path);
        var q = await b.NextQuestionAsync(skip, 120);
        b.Engine.Answer(q.TransferId, SuperDropAnswer.Accept, SuperDropAnswerRoute.Test);
        await EngineRig.WaitAsync(() => sent.IsFinished && q.IsFinished, "bench transfer", 600);
        watch.Stop();
        Assert.Equal(SuperDropOutgoingState.Sent, sent.State);
        return watch.Elapsed;
    }


    private static string Only => Environment.GetEnvironmentVariable("SE_BENCH_ONLY") ?? "";

    /// <summary>The floor of this PC: the same file operations the receiver does, with no network and no engine.</summary>
    [Fact]
    public void DiskFloor()
    {
        if (!On || (Only != "" && Only != "floor")) return;
        using var tmp = new TempFolder();
        var chunk = new byte[1 << 20]; new Random(1).NextBytes(chunk);
        Time("1 GiB, one file, 1 MiB writes, no flush", () => { using var f = new FileStream(Path.Combine(tmp.Path, "a.bin"), FileMode.CreateNew, FileAccess.Write, FileShare.Read, 1 << 16); for (var i = 0; i < 1024; i++) f.Write(chunk); });
        Time("1 GiB, one file, 1 MiB writes, flush(true) at end", () => { using var f = new FileStream(Path.Combine(tmp.Path, "b.bin"), FileMode.CreateNew, FileAccess.Write, FileShare.Read, 1 << 16); for (var i = 0; i < 1024; i++) f.Write(chunk); f.Flush(true); });
        foreach (var (size, count) in new[] { (2048, 10_000), (100 * 1024, 10_000) })
        {
            var data = chunk.AsMemory(0, size).ToArray();
            foreach (var mode in new[] { "plain", "flush(true)", "plain + zone stream", "plain + attrs/dates" })
            {
                var dir = Path.Combine(tmp.Path, $"{size}-{mode.GetHashCode():x}"); Directory.CreateDirectory(dir);
                Time($"{count} x {size} B, {mode}", () =>
                {
                    for (var i = 0; i < count; i++)
                    {
                        var path = Path.Combine(dir, $"f{i:D5}.bin");
                        using (var f = new FileStream(path, FileMode.CreateNew, FileAccess.ReadWrite, FileShare.Read, 1 << 16)) { f.Write(data); if (mode == "flush(true)") f.Flush(true); }
                        if (mode == "plain + zone stream") SuperDropStreams.Write(path, SuperDropStreams.Zone, [(byte)'['] );
                        if (mode == "plain + attrs/dates") { File.SetLastWriteTimeUtc(path, DateTime.UtcNow.AddDays(-1)); File.SetCreationTimeUtc(path, DateTime.UtcNow.AddDays(-2)); File.SetAttributes(path, File.GetAttributes(path) | FileAttributes.Hidden); }
                    }
                });
            }
        }
    }


    [Fact]
    public void DiskFloorParallel()
    {
        if (!On || (Only != "" && Only != "floor2")) return;
        using var tmp = new TempFolder();
        var chunk = new byte[1 << 20]; new Random(1).NextBytes(chunk);
        foreach (var (size, count) in new[] { (2048, 10_000) })
            foreach (var par in new[] { 1, 2, 3, 4, 8 })
            {
                var dir = Path.Combine(tmp.Path, $"{size}-{par}"); Directory.CreateDirectory(dir);
                Time($"{count} x {size} B, {par} writers in parallel, plain", () =>
                    Parallel.For(0, count, new ParallelOptions { MaxDegreeOfParallelism = par }, i =>
                    {
                        using var f = new FileStream(Path.Combine(dir, $"f{i:D5}.bin"), FileMode.CreateNew, FileAccess.ReadWrite, FileShare.Read, 1 << 16);
                        f.Write(chunk, 0, size);
                        f.Dispose();
                        SuperDropStreams.Write(Path.Combine(dir, $"f{i:D5}.bin"), SuperDropStreams.Zone, [(byte)91]);
                    }));
            }
    }

    [Fact]
    public void HashFloor()
    {
        if (!On || Only != "hash") return;
        var chunk = new byte[1 << 20]; new Random(1).NextBytes(chunk);
        for (var round = 0; round < 3; round++)
        {
            var w = Stopwatch.StartNew(); using (var h = System.Security.Cryptography.IncrementalHash.CreateHash(System.Security.Cryptography.HashAlgorithmName.SHA256)) for (var i = 0; i < 1024; i++) h.AppendData(chunk); output.WriteLine($"floor: SHA-256 incremental 1 GiB: {w.Elapsed.TotalSeconds:F2} s");
            w.Restart(); for (var i = 0; i < 1024; i++) System.Security.Cryptography.SHA256.HashData(chunk); output.WriteLine($"floor: SHA256.HashData 1024 x 1 MiB: {w.Elapsed.TotalSeconds:F2} s");
            w.Restart(); var t = new Task[4]; for (var k = 0; k < 4; k++) t[k] = Task.Run(() => { for (var i = 0; i < 256; i++) System.Security.Cryptography.SHA256.HashData(chunk); }); Task.WaitAll(t); output.WriteLine($"floor: SHA256 4 threads x 256 MiB: {w.Elapsed.TotalSeconds:F2} s");
            w.Restart(); using (var a = System.Security.Cryptography.Aes.Create()) { a.Key = new byte[32]; var buf = new byte[1 << 20]; for (var i = 0; i < 1024; i++) a.EncryptCbc(chunk, new byte[16], PaddingMode.None); } output.WriteLine($"floor: AES-CBC 1 GiB: {w.Elapsed.TotalSeconds:F2} s");
        }
    }
    private void Time(string what, Action work)
    {
        var w = Stopwatch.StartNew(); work(); w.Stop();
        output.WriteLine($"floor: {what}: {w.Elapsed.TotalSeconds:F2} s");
    }
    [Fact]
    public async Task ManySmallFilesAgainstOneBigFile()
    {
        if (!On || Only is "floor" or "floor2" or "hash") return;
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A");
        var b = await rig.NodeAsync("B");
        var fx = rig.Folder();
        // one file of 1 GiB (sparse zeros are fine: the bytes still travel)
        var big = fx.At("big.bin");
        using (var f = new FileStream(big, FileMode.Create)) { var chunk = new byte[1 << 20]; new Random(1).NextBytes(chunk); for (var i = 0; i < 1024; i++) f.Write(chunk); }
        var bigTime = Only is "" or "big" ? await RunAsync(rig, a, b, big) : TimeSpan.FromSeconds(1);
        output.WriteLine($"1 GiB, one file: {bigTime.TotalSeconds:F2} s ({1024 / bigTime.TotalSeconds:F0} MB/s)");
        // 10,000 files of 2 KiB
        var small = fx.Folder("small");
        var content = new byte[2048];
        new Random(2).NextBytes(content);
        for (var i = 0; i < 10_000; i++) File.WriteAllBytes(Path.Combine(small, $"f{i:D5}.bin"), content);
        var smallTime = Only is "" or "small" ? await RunAsync(rig, a, b, small) : TimeSpan.Zero;
        output.WriteLine($"10,000 x 2 KiB: {smallTime.TotalSeconds:F2} s ({10_000 / smallTime.TotalSeconds:F0} files/s)");
        // 10,000 files of 100 KiB (1 GiB in all)
        var mid = fx.Folder("mid");
        var content100 = new byte[100 * 1024];
        new Random(3).NextBytes(content100);
        for (var i = 0; i < 10_000; i++) File.WriteAllBytes(Path.Combine(mid, $"f{i:D5}.bin"), content100);
        var midTime = Only is "" or "mid" ? await RunAsync(rig, a, b, mid) : TimeSpan.Zero;
        output.WriteLine($"10,000 x 100 KiB: {midTime.TotalSeconds:F2} s = {midTime / bigTime:F2}x the one big file");
    }
}
