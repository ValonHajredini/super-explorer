using System.Runtime.InteropServices;
using SuperExplorer.Core;

namespace SuperExplorer.Shell.Tests;

/// <summary>
/// The file operations on real files, all inside a throwaway folder. Nothing here reaches the real Recycle Bin (every instance has
/// a stand-in folder) or the real clipboard, and nothing makes a name clash that would bring Windows' dialog up.
/// </summary>
public sealed class FileOperationsTests : IDisposable
{
    private readonly TempFolder temp = new();

    public void Dispose() => temp.Dispose();

    private FileOperations Operations(params string[] kept) => new()
    {
        RecycleFolder = temp.At("Bin"),
        NoProgressWindow = true,
        Protected = kept.Select(RealPaths.Of).ToList(),
    };

    private static string Read(string path) => File.ReadAllText(path);

    [Fact]
    public async Task CopyKeepsTheOriginalsAndMoveDoesNot()
    {
        var file = temp.File("a ü.txt", "one");
        var folder = temp.Folder("Folder");
        temp.File(@"Folder\sub\deep.txt", "deep");
        var destination = temp.Folder("Dest");

        var copy = await Operations().PasteAsync([file, folder], destination, move: false);
        Assert.Empty(copy.Transferred.Failures);
        Assert.Equal("one", Read(temp.At(@"Dest\a ü.txt")));
        Assert.Equal("deep", Read(temp.At(@"Dest\Folder\sub\deep.txt")));
        Assert.True(File.Exists(file) && Directory.Exists(folder));
        Assert.Equal(
            [(file, temp.At(@"Dest\a ü.txt")), (folder, temp.At(@"Dest\Folder"))],
            copy.Transferred.Done.Select(i => (i.From!, i.To!)));
        Assert.All(copy.Transferred.Done, i => Assert.False(i.TargetExisted));

        var other = temp.Folder("Other");
        var move = await Operations().PasteAsync([file, folder], other, move: true);
        Assert.Equal(2, move.Transferred.Done.Count);
        Assert.False(File.Exists(file) || Directory.Exists(folder));
        Assert.Equal("deep", Read(temp.At(@"Other\Folder\sub\deep.txt")));
    }

    [Fact]
    public async Task AFolderNeverGoesIntoItselfNotEvenThroughAJunction()
    {
        var folder = temp.Folder("Alpha");
        temp.File(@"Alpha\inner\keep.txt", "keep");
        var alias = LinkFixtures.Junction(temp.At("Alias"), temp.At(@"Alpha\inner"));

        foreach (var destination in new[] { folder, temp.At(@"Alpha\inner"), alias })
            foreach (var move in new[] { false, true })
            {
                var result = await Operations().PasteAsync([folder], destination, move);
                Assert.Equal(FailureReason.IntoItself, Assert.Single(result.Transferred.Failures).Reason);
                Assert.Empty(result.Transferred.Done);
            }
        Assert.Equal(["inner"], Directory.GetFileSystemEntries(folder).Select(Path.GetFileName));
        Assert.Equal(["keep.txt"], Directory.GetFileSystemEntries(temp.At(@"Alpha\inner")).Select(Path.GetFileName));
        Directory.Delete(alias);
    }

    [Fact]
    public async Task PastingWhereTheItemsAreDuplicatesAndMovingThemThereDoesNothing()
    {
        var file = temp.File("a.txt", "original");
        var first = await Operations().PasteAsync([file], temp.Path, move: false);
        var second = await Operations().PasteAsync([file], temp.Path, move: false);
        Assert.Equal("a - Copy.txt", Path.GetFileName(Assert.Single(first.Duplicated.Done).To));
        Assert.Equal("a - Copy (2).txt", Path.GetFileName(Assert.Single(second.Duplicated.Done).To));
        Assert.Equal("original", Read(temp.At("a - Copy.txt")));

        var moved = await Operations().PasteAsync([file], temp.Path, move: true);
        Assert.Empty(moved.Transferred.Done);
        Assert.Empty(moved.Transferred.Failures);
        Assert.Equal("original", Read(file));
    }

    [Fact]
    public async Task DuplicateNumbersItsCopiesAndNeverTakesATakenName()
    {
        var file = temp.File("site.tar.gz", "new");
        temp.File("site - Copy.tar.gz", "was here first");
        temp.File(@"Folder\x.txt", "x");

        var result = await Operations().DuplicateAsync([file, temp.At("Folder")]);
        Assert.Empty(result.Failures);
        Assert.Equal(["site - Copy (2).tar.gz", "Folder - Copy"], result.Done.Select(i => Path.GetFileName(i.To)));
        Assert.Equal("was here first", Read(temp.At("site - Copy.tar.gz")));
        Assert.Equal("new", Read(temp.At("site - Copy (2).tar.gz")));
        Assert.Equal("x", Read(temp.At(@"Folder - Copy\x.txt")));
    }

    [Fact]
    public async Task NewItemsTakeTheFirstFreeName()
    {
        temp.File("New folder", "a file in the way");
        temp.Folder("New Text Document.txt");
        var operations = Operations();
        var folder = await operations.NewFolderAsync(temp.Path);
        var again = await operations.NewFolderAsync(temp.Path);
        var text = await operations.NewFileAsync(temp.Path, NewFileKind.Text);
        var markdown = await operations.NewFileAsync(temp.Path, NewFileKind.Markdown);
        Assert.Equal(temp.At("New folder (2)"), folder.Path);
        Assert.Equal(temp.At("New folder (3)"), again.Path);
        Assert.Equal(temp.At("New Text Document (2).txt"), text.Path);
        Assert.Equal(temp.At("New Markdown Document.md"), markdown.Path);
        Assert.Equal("a file in the way", Read(temp.At("New folder")));
        Assert.Equal(0, new FileInfo(text.Path!).Length);

        var nowhere = await operations.NewFolderAsync(temp.At("gone"));
        Assert.Null(nowhere.Path);
        Assert.Equal(FailureReason.NotFound, nowhere.Failure!.Reason);
    }

    [Fact]
    public async Task RecyclingMovesIntoTheStandInAndKeepsEarlierItems()
    {
        var bin = temp.Folder("Bin");
        temp.File(@"Bin\a.txt", "earlier");
        var file = temp.File("a.txt", "later");

        var result = await Operations().RecycleAsync([file]);
        var item = Assert.Single(result.Done);
        Assert.False(File.Exists(file));
        Assert.StartsWith(bin + "\\", item.To);
        Assert.Equal("later", Read(item.To!));
        Assert.Equal("earlier", Read(temp.At(@"Bin\a.txt")));
    }

    [Fact]
    public async Task DeleteIsForGoodAndSaysWhatIsMissing()
    {
        var file = temp.File("a.txt");
        temp.File(@"Folder\sub\x.txt");
        var locked = temp.File("read-only.txt");
        File.SetAttributes(locked, FileAttributes.ReadOnly);

        var result = await Operations().DeleteAsync([file, temp.At("Folder"), locked, temp.At("gone")]);
        Assert.Equal("", string.Join("; ", result.Failures.Where(f => f.Reason != FailureReason.NotFound)
            .Select(f => $"{f.Name} {f.Reason} 0x{f.Code:X8}")));
        Assert.Equal(3, result.Done.Count);
        Assert.All(result.Done, i => Assert.Null(i.To));
        Assert.Equal(FailureReason.NotFound, Assert.Single(result.Failures).Reason);
        Assert.Empty(Directory.GetFileSystemEntries(temp.Path));
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task RemovingALinkOrAFolderWithOneNeverTouchesWhatItPointsAt(bool recycle)
    {
        temp.File(@"Target\precious.txt", "precious");
        var link = LinkFixtures.Junction(temp.At("Link"), temp.At("Target"));
        temp.Folder("Holder");
        LinkFixtures.Junction(temp.At(@"Holder\inner"), temp.At("Target"));

        var operations = Operations();
        var paths = new[] { link, temp.At("Holder") };
        var result = recycle ? await operations.RecycleAsync(paths) : await operations.DeleteAsync(paths);
        Assert.Empty(result.Failures);
        Assert.False(Path.Exists(link));
        Assert.False(Path.Exists(temp.At("Holder")));
        Assert.Equal("precious", Read(temp.At(@"Target\precious.txt")));
    }

    [Fact]
    public async Task ProtectedFoldersAndWhatHoldsThemStay()
    {
        temp.File(@"Users\me\file.txt", "mine");
        var operations = Operations(temp.At(@"Users\me"));
        foreach (var path in new[] { temp.At("Users"), temp.At(@"Users\me") })
        {
            Assert.Equal(FailureReason.Protected, Assert.Single((await operations.DeleteAsync([path])).Failures).Reason);
            Assert.Equal(FailureReason.Protected, Assert.Single((await operations.RecycleAsync([path])).Failures).Reason);
            var moved = await operations.PasteAsync([path], temp.Folder("Dest"), move: true);
            Assert.Equal(FailureReason.Protected, Assert.Single(moved.Transferred.Failures).Reason);
        }
        var drive = await operations.DeleteAsync([Path.GetPathRoot(temp.Path)!]);
        Assert.Equal(FailureReason.Protected, Assert.Single(drive.Failures).Reason);
        Assert.Equal("mine", Read(temp.At(@"Users\me\file.txt")));
        // inside it is the user's business
        Assert.Single((await operations.DeleteAsync([temp.At(@"Users\me\file.txt")])).Done);
    }

    [Theory]
    [InlineData("report.")]
    [InlineData("report ")]
    public async Task ANameWindowsWouldReadAsAnotherIsLeftAlone(string odd)
    {
        var neighbour = temp.File("report", "the neighbour");
        File.WriteAllText(@"\\?\" + temp.At(odd), "odd");
        var operations = Operations();
        var path = temp.At(odd);

        foreach (var result in new[]
                 {
                     await operations.DeleteAsync([path]), await operations.RecycleAsync([path]),
                     (await operations.PasteAsync([path], temp.Folder("Dest"), move: true)).Transferred,
                 })
        {
            Assert.Empty(result.Done);
            Assert.NotEmpty(result.Failures);
        }
        Assert.Equal("the neighbour", Read(neighbour));
        Assert.Equal("odd", Read(@"\\?\" + path));
        File.Delete(@"\\?\" + path);
    }

    [Fact]
    public async Task AFileInUseStaysAndTheOthersGo()
    {
        var busy = temp.File("busy.txt", "busy");
        var free = temp.File("free.txt", "free");
        var destination = temp.Folder("Dest");
        using (new FileStream(busy, FileMode.Open, FileAccess.Read, FileShare.None))
        {
            var result = await Operations().PasteAsync([busy, free], destination, move: true);
            Assert.Equal("busy.txt", Assert.Single(result.Transferred.Failures).Name);
            Assert.Equal(free, Assert.Single(result.Transferred.Done).From);
        }
        Assert.Equal("busy", Read(busy));
        Assert.Equal("free", Read(temp.At(@"Dest\free.txt")));
    }

    [Fact]
    public async Task AWatchedFolderCanBeRenamedOnceItsWatchIsReleased()
    {
        temp.File(@"Outer\Shown\a.txt");
        var store = new DirectoryStore(new DirectoryLister(), new FolderWatcher());
        var lists = 0;
        using var subscription = store.Subscribe(temp.At(@"Outer\Shown"), _ => { Interlocked.Increment(ref lists); return Task.CompletedTask; });
        await subscription.RefreshAsync();

        using (store.ReleaseWatches([temp.At("Outer")]))
            Assert.Null(FileCalls.Rename(temp.At("Outer"), "Renamed"));
        Assert.True(Directory.Exists(temp.At(@"Renamed\Shown")));
    }

    [Fact]
    public async Task AnItemTheRecycleBinWouldNotTakeIsNeverDeletedInstead()
    {
        var file = temp.File("a.txt", "still here");
        temp.File(@"Folder\x.txt", "x");
        // without "allow undo" Windows would delete for good, which is what it also does when the bin cannot take an item
        var flags = ShellEngine.Silent | ShellEngine.NoConfirmation | ShellEngine.NoErrorUi;
        var run = await ShellEngine.RunAsync(
            [new EngineRequest(EngineVerb.Recycle, file), new EngineRequest(EngineVerb.Recycle, temp.At("Folder"))], flags, 0);
        Assert.Contains(run.Answers, a => a.Refused != null);
        Assert.Equal("still here", Read(file));
        Assert.Equal("x", Read(temp.At(@"Folder\x.txt")));
    }

    [Fact]
    public void TheDropListIsReadByWindowsOwnReader()
    {
        var paths = new[] { temp.At("a.txt"), temp.At("b ü c.txt") };
        var block = DropFiles.Build(paths);
        var memory = Marshal.AllocHGlobal(block.Length);
        try
        {
            Marshal.Copy(block, 0, memory, block.Length);
            Assert.Equal(paths, SystemClipboard.FilesOf(memory));
        }
        finally { Marshal.FreeHGlobal(memory); }
    }
}
