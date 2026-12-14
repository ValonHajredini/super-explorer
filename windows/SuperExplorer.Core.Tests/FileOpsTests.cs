namespace SuperExplorer.Core.Tests;

public class FileOpsTests
{
    [Theory]
    [InlineData("a.txt", false, 1, "a - Copy.txt")]
    [InlineData("a.txt", false, 2, "a - Copy (2).txt")]
    [InlineData("a - Copy.txt", false, 1, "a - Copy.txt")]
    [InlineData("a - Copy (3).txt", false, 2, "a - Copy (2).txt")]
    [InlineData("site.tar.gz", false, 1, "site - Copy.tar.gz")]
    [InlineData(".gitignore", false, 1, ".gitignore - Copy")]
    [InlineData("v1.2", true, 1, "v1.2 - Copy")]
    public void CopyNames(string name, bool directory, int n, string expected) =>
        Assert.Equal(expected, FileOpNames.Copy(name, directory, n));

    [Fact]
    public void NewItemNames()
    {
        Assert.Equal("New folder", FileOpNames.NewFolder(1));
        Assert.Equal("New folder (2)", FileOpNames.NewFolder(2));
        Assert.Equal("New Text Document.txt", FileOpNames.NewFile(NewFileKind.Text, 1));
        Assert.Equal("New Markdown Document (3).md", FileOpNames.NewFile(NewFileKind.Markdown, 3));
    }

    [Theory]
    [InlineData("report.pdf", false, 6)]
    [InlineData("site.tar.gz", false, 4)]
    [InlineData(".gitignore", false, 10)]
    [InlineData("trailing.", false, 9)]
    [InlineData("v1.2", true, 4)]
    public void ARenameSelectsTheNameWithoutItsExtension(string name, bool directory, int length) =>
        Assert.Equal(length, FileOpNames.BaseNameLength(name, directory));

    [Theory]
    [InlineData("a.txt", "a.md", false, true)]
    [InlineData("a.txt", "a", false, true)]
    [InlineData("a.txt", "b.TXT", false, false)]
    [InlineData("a", "a.txt", false, false)]
    [InlineData("v1.2", "v1.3", true, false)]
    public void ChangingAnExtensionIsNoticed(string before, string after, bool directory, bool asks) =>
        Assert.Equal(asks, FileOpNames.ChangesExtension(before, after, directory));

    private static SourceFacts Folder(string real) => new(true, false, real);
    private static SourceFacts AFile(string real) => new(false, false, real);

    [Fact]
    public void APasteIsDecidedBeforeAnythingIsTouched()
    {
        var disk = new Dictionary<string, SourceFacts>(PathUtil.Comparer)
        {
            [@"C:\t\a.txt"] = AFile(@"C:\t\a.txt"),
            [@"C:\t\dest\here.txt"] = AFile(@"C:\t\dest\here.txt"),
            [@"C:\t\outer"] = Folder(@"C:\t\outer"),
            [@"C:\t\dest"] = Folder(@"C:\t\dest"),
            [@"C:\t\alias"] = Folder(@"C:\t\dest"), // spelled differently, the same folder
            [@"C:\t\link"] = new SourceFacts(true, true, @"C:\t\link"),
        };
        var sources = new[]
        {
            @"C:\t\a.txt", @"C:\t\A.TXT", @"C:\t\dest\here.txt", @"C:\t\dest", @"C:\t\alias", @"C:\t\link", @"C:\t\gone",
        };
        var copy = PastePlan.For(sources, @"C:\t\dest", move: false, disk.GetValueOrDefault, []);
        Assert.Equal([@"C:\t\a.txt", @"C:\t\link"], copy.Transfer);
        Assert.Equal([(@"C:\t\dest\here.txt", false)], copy.Beside);
        Assert.Equal(
            [(@"C:\t\dest", FailureReason.IntoItself), (@"C:\t\alias", FailureReason.IntoItself), (@"C:\t\gone", FailureReason.NotFound)],
            copy.Failures.Select(f => (f.Path, f.Reason)));

        var move = PastePlan.For(sources, @"C:\t\dest", move: true, disk.GetValueOrDefault, []);
        Assert.Empty(move.Beside); // moving an item to where it is does nothing
    }

    [Fact]
    public void ProtectedFoldersAreNeverMovedButMayBeCopied()
    {
        var disk = new Dictionary<string, SourceFacts>(PathUtil.Comparer)
        {
            [@"C:\Users"] = Folder(@"C:\Users"), [@"C:\Users\me"] = Folder(@"C:\Users\me"), [@"D:\"] = Folder(@"D:\"),
        };
        var paths = disk.Keys.ToList();
        var move = PastePlan.For(paths, @"E:\x", move: true, disk.GetValueOrDefault, [@"C:\Users\me"]);
        Assert.Empty(move.Transfer);
        Assert.All(move.Failures, f => Assert.Equal(FailureReason.Protected, f.Reason));
        Assert.Equal(3, move.Failures.Count);
        Assert.Equal(3, PastePlan.For(paths, @"E:\x", move: false, disk.GetValueOrDefault, [@"C:\Users\me"]).Transfer.Count);
        // a link to such a folder is only a link
        Assert.False(ProtectedPaths.IsProtected(new SourceFacts(true, true, @"C:\Users\me"), [@"C:\Users\me"]));
    }

    [Fact]
    public void AfterAPasteOnlyWhatDidNotMoveStaysCut()
    {
        var cut = new ClipboardFiles([@"C:\t\a", @"C:\t\b"], true);
        Assert.Equal((true, (ClipboardFiles?)null), ClipboardPlan.AfterPaste(cut, [@"C:\t\a", @"C:\t\B"], true));
        var (write, rest) = ClipboardPlan.AfterPaste(cut, [@"C:\t\a"], true);
        Assert.True(write);
        Assert.Equal([@"C:\t\b"], rest!.Paths);
        Assert.True(rest.Cut);
        Assert.False(ClipboardPlan.AfterPaste(cut, [], true).Write);
        Assert.False(ClipboardPlan.AfterPaste(cut, [@"C:\t\a"], unchanged: false).Write); // somebody copied something else
        Assert.False(ClipboardPlan.AfterPaste(cut with { Cut = false }, [@"C:\t\a"], true).Write);
    }

    [Fact]
    public void TheClipboardBlocksAreExplorers()
    {
        var block = DropFiles.Build([@"C:\a", @"C:\b b"]);
        Assert.Equal(20, BitConverter.ToInt32(block, 0));
        Assert.Equal(1, BitConverter.ToInt32(block, 16));
        Assert.Equal("C:\\a\0C:\\b b\0\0", System.Text.Encoding.Unicode.GetString(block, 20, block.Length - 20));

        Assert.Equal(5u, DropFiles.Effect(cut: false));
        Assert.Equal(2u, DropFiles.Effect(cut: true));
        Assert.True(DropFiles.IsCut(2));
        Assert.False(DropFiles.IsCut(5));
        Assert.False(DropFiles.IsCut(3)); // a copy is offered too: keep the originals
        Assert.False(DropFiles.IsCut(0));
    }

    [Fact]
    public void FailuresAreSentences()
    {
        var (title, detail) = FileOpMessages.For([new FileOpFailure(@"C:\t\Alpha", FailureReason.IntoItself)], FileOpAction.Copy);
        Assert.Equal("You can’t copy “Alpha” here because a folder can’t contain itself.", title);
        Assert.Equal("", detail);

        (title, detail) = FileOpMessages.For([FileOpFailure.FromHResult(@"C:\t\a.txt", unchecked((int)0x80070020))], FileOpAction.Recycle);
        Assert.Equal("“a.txt” couldn’t be moved to the Recycle Bin.", title);
        Assert.Equal("It is in use by another program.", detail);

        var many = Enumerable.Range(1, 7).Select(i => new FileOpFailure($@"C:\t\f{i}", FailureReason.AccessDenied)).ToList();
        (title, detail) = FileOpMessages.For(many, FileOpAction.Move);
        Assert.Equal("7 items couldn’t be moved.", title);
        Assert.EndsWith("And 2 more.", detail);

        foreach (var reason in Enum.GetValues<FailureReason>())
            Assert.EndsWith(".", new FileOpFailure("x", reason).Sentence);
        Assert.Equal("Windows reported error 0x80004005.", FileOpFailure.FromHResult("x", unchecked((int)0x80004005)).Sentence);
    }

    [Theory]
    [InlineData(@"C:\t\report ")]
    [InlineData(@"C:\t\report.")]
    public void ATrailingSpaceOrDotIsPartOfTheNameOnDisk(string path)
    {
        // dropping it would turn an operation on this item into one on its neighbour "report"
        Assert.Equal(path, PathUtil.Normalize(path));
        Assert.False(PathUtil.Same(path, @"C:\t\report"));
        Assert.Equal(path[5..], PathUtil.Name(path));
    }

    [Fact]
    public void TheJournalKeepsWhatWasDone()
    {
        var journal = new FileJournal();
        var heard = new List<JournalEntry>();
        journal.Recorded += heard.Add;
        Assert.Null(journal.Record(JournalOp.Copy, []));
        for (var i = 0; i < FileJournal.Kept + 5; i++) journal.Record(JournalOp.Move, [new JournalItem("a" + i, "b" + i)]);
        Assert.Equal(FileJournal.Kept, journal.Entries.Count);
        Assert.Equal(6, journal.Entries[0].Id);
        Assert.Equal(FileJournal.Kept + 5, heard.Count);
        Assert.False(heard[^1].IsReplay);
    }

    [Fact]
    public void AClipboardSaysWhenItChanges()
    {
        var clipboard = new MemoryClipboard();
        var before = clipboard.Sequence;
        clipboard.Write(new ClipboardFiles([@"C:\a"], false));
        Assert.NotEqual(before, clipboard.Sequence);
        before = clipboard.Sequence;
        clipboard.Clear();
        Assert.NotEqual(before, clipboard.Sequence);
    }
}
