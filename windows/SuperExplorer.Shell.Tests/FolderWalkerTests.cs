using System.Diagnostics;
using SuperExplorer.Core;

namespace SuperExplorer.Shell.Tests;

public class FolderWalkerTests
{
    [Fact]
    public void CountsLogicalBytesItemsAndAllocation()
    {
        using var temp = new TempFolder();
        temp.Folder("A");
        temp.Folder("A/B");
        temp.File("A/one.bin", new string('x', 3000));
        temp.File("A/B/two.bin", new string('y', 1000));
        temp.File("A/B/empty.txt", "");

        var totals = FolderWalker.Measure(Path.Combine(temp.Path, "A"), null, null);

        Assert.NotNull(totals);
        Assert.Equal(4000, totals!.Value.LogicalBytes);
        Assert.True(totals.Value.AllocatedBytes >= 4000, "allocated = whole clusters");
        Assert.True(totals.Value.Items >= 4);
        Assert.Equal(0, totals.Value.UnreadableFolders);
    }

    [Fact]
    public void AHardLinkIsCountedOnce()
    {
        using var temp = new TempFolder();
        temp.File("orig.bin", new string('x', 5000));
        var link = Path.Combine(temp.Path, "link.bin");
        if (!MakeHardLink(link, Path.Combine(temp.Path, "orig.bin"))) return; // no hard links on this volume

        var totals = FolderWalker.Measure(temp.Path, null, null);

        Assert.Equal(5000, totals!.Value.LogicalBytes);
    }

    [Fact]
    public void AJunctionIsNotFollowed()
    {
        using var temp = new TempFolder();
        temp.Folder("real");
        temp.File("real/a.bin", new string('x', 2000));
        var junction = Path.Combine(temp.Path, "jump");
        if (!MakeJunction(junction, Path.Combine(temp.Path, "real"))) return;

        var totals = FolderWalker.Measure(temp.Path, null, null);

        Assert.Equal(2000, totals!.Value.LogicalBytes);
    }

    [Fact]
    public void ACancelAnswersNull()
    {
        using var temp = new TempFolder();
        for (var i = 0; i < 50; i++) temp.File($"f{i}.bin", "x");

        Assert.Null(FolderWalker.Measure(temp.Path, () => true, null));
    }

    [Fact]
    public void AMissingFolderIsUnreadable()
    {
        var totals = FolderWalker.Measure(Path.Combine(Path.GetTempPath(), "se-no-such-" + Guid.NewGuid().ToString("N")), null, null);

        Assert.True(totals is { UnreadableFolders: > 0 } or null);
    }

    private static bool MakeHardLink(string link, string target) => Run("cmd", $"/c mklink /H \"{link}\" \"{target}\"") && File.Exists(link);

    private static bool MakeJunction(string link, string target) => Run("cmd", $"/c mklink /J \"{link}\" \"{target}\"") && Directory.Exists(link);

    private static bool Run(string exe, string args)
    {
        var info = new ProcessStartInfo(exe, args) { CreateNoWindow = true, UseShellExecute = false, RedirectStandardOutput = true, RedirectStandardError = true };
        using var process = Process.Start(info)!;
        process.WaitForExit();
        return process.ExitCode == 0;
    }
}
