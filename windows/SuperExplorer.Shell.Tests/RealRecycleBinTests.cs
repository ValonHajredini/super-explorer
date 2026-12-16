using SuperExplorer.Core;

namespace SuperExplorer.Shell.Tests;

/// <summary>
/// Hand check, off by default: sends one throwaway file of ours to the REAL Recycle Bin and puts it back with the shell's own
/// restore. Run with <c>SE_REAL_RECYCLE_BIN=1</c>. It touches nothing but the file it makes.
/// </summary>
public sealed class RealRecycleBinTests : IDisposable
{
    private readonly TempFolder temp = new();
    public void Dispose() => temp.Dispose();

    [Fact]
    public async Task ARealDeleteIsPutBackFromTheRealBin()
    {
        if (System.Environment.GetEnvironmentVariable("SE_REAL_RECYCLE_BIN") != "1") return;
        var file = temp.File("se-undo-real-bin-check.txt", "real");
        var disk = new UndoDisk(null, temp.At("Home"));
        var operations = new FileOperations { NoProgressWindow = true, Protected = [] };
        var result = await operations.RecycleAsync([file]);
        Assert.Empty(result.Failures);
        Console.WriteLine("bin path: " + result.Done[0].To);
        var step = UndoCapture.Capture(new JournalEntry(1, JournalOp.Recycle, result.Done, DateTime.UtcNow, false), disk)!;
        var undo = UndoEngine.Apply(step, UndoDirection.Undo, disk);
        Assert.Empty(undo.Failures);
        Assert.Equal("real", File.ReadAllText(file));
    }
}
