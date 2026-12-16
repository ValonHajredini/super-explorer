using System.Diagnostics;
using System.Runtime.InteropServices;
using SuperExplorer.Core;

namespace SuperExplorer.Shell.Tests;

/// <summary>Run after the others: copying 8 MB files beside them upsets their timing.</summary>
[CollectionDefinition(nameof(TransferEngineTests), DisableParallelization = true)]
public sealed class TransferEngineCollection;

/// <summary>Progress and Cancel of the engine, on real files in a throwaway folder.</summary>
[Collection(nameof(TransferEngineTests))]
public sealed class TransferEngineTests : IDisposable
{
    private const int Size = 8 << 20;
    private readonly TempFolder temp = new();

    public void Dispose() => temp.Dispose();

    private FileOperations Operations() => new() { RecycleFolder = temp.At("Bin"), NoProgressWindow = true };

    private string Big(string relative)
    {
        var path = temp.File(relative, "");
        var bytes = new byte[Size];
        new Random(relative.Length).NextBytes(bytes);
        File.WriteAllBytes(path, bytes);
        return path;
    }

    /// <summary>Cancels on the copying thread, part-way through the file of that name.</summary>
    private static TransferTracker CancelInside(string name)
    {
        TransferTracker tracker = null!;
        long first = -1;
        tracker = new TransferTracker
        {
            Reported = now =>
            {
                if (now.CurrentName != name || now.BytesDone == 0) return;
                if (first < 0) first = now.BytesDone;
                else if (now.BytesDone > first) tracker.Cancel();
            },
        };
        return tracker;
    }

    [Fact]
    public async Task ReportsBytesAndTheFileBeingWritten()
    {
        var names = new HashSet<string>();
        var tracker = new TransferTracker { Reported = s => names.Add(s.CurrentName) };
        var sources = new[] { Big("a.bin"), Big("bb.bin") };

        var outcome = await Operations().PasteAsync(sources, temp.Folder("Dest"), move: false, tracker);

        Assert.Equal(2, outcome.Transferred.Done.Count);
        var end = tracker.Snapshot;
        Assert.Equal((2L * Size, 2L * Size), (end.BytesDone, end.BytesTotal!.Value));
        Assert.Contains("a.bin", names);
        Assert.Contains("bb.bin", names);
    }

    [Fact]
    public async Task CancelLeavesNoHalfWrittenFileAndKeepsTheFinishedOnes()
    {
        var sources = new[] { Big("a.bin"), Big("bb.bin"), Big("ccc.bin") };
        var tracker = CancelInside("bb.bin");

        var outcome = await Operations().PasteAsync(sources, temp.Folder("Dest"), move: false, tracker);

        Assert.True(outcome.Transferred.Cancelled);
        Assert.Empty(outcome.Transferred.Failures);
        Assert.Equal([sources[0]], outcome.Transferred.Done.Select(i => i.From!));
        Assert.Equal(["a.bin"], Directory.GetFileSystemEntries(temp.At("Dest")).Select(Path.GetFileName));
        Assert.Equal(Size, new FileInfo(temp.At(@"Dest\a.bin")).Length);
        Assert.All(sources, s => Assert.Equal(Size, new FileInfo(s).Length));
    }

    [Fact]
    public async Task CancelInsideAFolderKeepsTheFilesItFinishedAndNoPartialOne()
    {
        Big(@"Folder\a.bin");
        Big(@"Folder\bb.bin");
        var tracker = CancelInside("bb.bin");

        var outcome = await Operations().PasteAsync([temp.At("Folder")], temp.Folder("Dest"), move: false, tracker);

        Assert.True(outcome.Transferred.Cancelled);
        // the folder is there with what was finished, and is recorded so that it can be taken back
        Assert.Equal([temp.At(@"Dest\Folder")], outcome.Transferred.Done.Select(i => i.To!));
        foreach (var file in Directory.GetFiles(temp.At("Dest"), "*", SearchOption.AllDirectories))
            Assert.Equal(File.ReadAllBytes(temp.At(@"Folder\" + Path.GetFileName(file))), File.ReadAllBytes(file));
        Assert.True(File.Exists(temp.At(@"Dest\Folder\a.bin")));
        Assert.False(File.Exists(temp.At(@"Dest\Folder\bb.bin")));
    }

    [Fact]
    public async Task ACancelledDuplicateAndOneCancelledBeforeItBeganWriteNothingHalf()
    {
        var source = Big("bb.bin");
        var result = await Operations().DuplicateAsync([source], CancelInside("bb.bin"));
        Assert.True(result.Cancelled);
        Assert.Empty(result.Done);
        Assert.Equal(["bb.bin"], Directory.GetFiles(temp.Path).Select(Path.GetFileName));

        var cancelled = new TransferTracker();
        cancelled.Cancel();
        var outcome = await Operations().PasteAsync([source], temp.Folder("Dest"), move: true, cancelled);
        Assert.True(outcome.Transferred.Cancelled);
        Assert.Empty(outcome.Transferred.Done);
        Assert.Empty(Directory.GetFileSystemEntries(temp.At("Dest")));
        Assert.True(File.Exists(source));
    }

    /// <summary>
    /// Our progress replaces Windows' window, never its Replace or Skip question; Cancel takes the question down. The dialog is
    /// this test process's own, and is on screen for a moment.
    /// </summary>
    [Fact]
    public async Task AClashStillAsksAndCancelClosesTheQuestionLeavingTheFileAlone()
    {
        var source = temp.File("a.txt", "new");
        temp.File(@"Dest\a.txt", "old");
        var tracker = new TransferTracker();
        var paste = Operations().PasteAsync([source], temp.At("Dest"), move: false, tracker);

        await TheQuestion(paste);
        tracker.Cancel();
        var outcome = await paste.WaitAsync(TimeSpan.FromSeconds(15));

        Assert.True(outcome.Transferred.Cancelled);
        Assert.Equal("old", File.ReadAllText(temp.At(@"Dest\a.txt")));
        Assert.Equal("new", File.ReadAllText(source));
    }

    [Fact]
    public async Task CancelAlsoClosesTheQuestionAboutMergingAFolder()
    {
        temp.File(@"Folder\a.txt", "new");
        temp.File(@"Dest\Folder\a.txt", "old");
        var tracker = new TransferTracker();
        var paste = Operations().PasteAsync([temp.At("Folder")], temp.At("Dest"), move: false, tracker);

        await TheQuestion(paste);
        tracker.Cancel();
        var outcome = await paste.WaitAsync(TimeSpan.FromSeconds(15));

        Assert.True(outcome.Transferred.Cancelled);
        Assert.Equal("old", File.ReadAllText(temp.At(@"Dest\Folder\a.txt")));
    }

    private static async Task TheQuestion(Task paste)
    {
        var clock = Stopwatch.StartNew();
        while (!OwnDialogIsUp())
        {
            Assert.False(paste.IsCompleted, "it ended without asking");
            Assert.True(clock.Elapsed < TimeSpan.FromSeconds(15), "no question appeared");
            await Task.Delay(20);
        }
    }

    private delegate bool Visit(nint window, nint unused);

    [DllImport("user32.dll")] private static extern bool EnumWindows(Visit visit, nint unused);
    [DllImport("user32.dll")] private static extern int GetWindowThreadProcessId(nint window, out int process);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(nint window);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassName(nint window, char[] name, int length);

    /// <summary>Only looks, and only at windows of this very process.</summary>
    private static bool OwnDialogIsUp()
    {
        var up = false;
        EnumWindows((window, _) =>
        {
            var name = new char[16];
            GetWindowThreadProcessId(window, out var process);
            if (process == Environment.ProcessId && IsWindowVisible(window)
                && new string(name, 0, GetClassName(window, name, name.Length)) == "#32770") up = true;
            return !up;
        }, 0);
        return up;
    }
}
