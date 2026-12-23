using System.Diagnostics;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;
using Xunit.Abstractions;

namespace SuperExplorer.Shell.Tests;

/// <summary>Times (rule book §15.7): many small files against one big one, over real TLS and real files. Set SE_BENCH=1; the numbers are printed.</summary>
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

    [Fact]
    public async Task ManySmallFilesAgainstOneBigFile()
    {
        if (!On) return;
        await using var rig = new EngineRig();
        var a = await rig.NodeAsync("A");
        var b = await rig.NodeAsync("B");
        var fx = rig.Folder();
        // one file of 1 GiB (sparse zeros are fine: the bytes still travel)
        var big = fx.At("big.bin");
        using (var f = new FileStream(big, FileMode.Create)) { var chunk = new byte[1 << 20]; new Random(1).NextBytes(chunk); for (var i = 0; i < 1024; i++) f.Write(chunk); }
        var bigTime = await RunAsync(rig, a, b, big);
        output.WriteLine($"1 GiB, one file: {bigTime.TotalSeconds:F2} s ({1024 / bigTime.TotalSeconds:F0} MB/s)");
        // 10,000 files of 2 KiB
        var small = fx.Folder("small");
        var content = new byte[2048];
        new Random(2).NextBytes(content);
        for (var i = 0; i < 10_000; i++) File.WriteAllBytes(Path.Combine(small, $"f{i:D5}.bin"), content);
        var smallTime = await RunAsync(rig, a, b, small);
        output.WriteLine($"10,000 x 2 KiB: {smallTime.TotalSeconds:F2} s ({10_000 / smallTime.TotalSeconds:F0} files/s)");
        // 10,000 files of 100 KiB (1 GiB in all)
        var mid = fx.Folder("mid");
        var content100 = new byte[100 * 1024];
        new Random(3).NextBytes(content100);
        for (var i = 0; i < 10_000; i++) File.WriteAllBytes(Path.Combine(mid, $"f{i:D5}.bin"), content100);
        var midTime = await RunAsync(rig, a, b, mid);
        output.WriteLine($"10,000 x 100 KiB: {midTime.TotalSeconds:F2} s = {midTime / bigTime:F2}x the one big file");
    }
}
