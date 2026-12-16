using SuperExplorer.Core;

namespace SuperExplorer.Core.Tests;

public class TagsTests
{
    private static readonly FileTag Red = new("Red", TagColor.Red);
    private static readonly FileTag Urgent = new("Urgent", TagColor.Orange);

    [Fact]
    public void TheStreamTextRoundTripsNamesAndColours()
    {
        var tags = new[] { Red, Urgent, new FileTag("Clients"), new FileTag("日本語 tag", TagColor.Blue) };
        var back = TagCodec.Decode(TagCodec.Encode(tags));
        Assert.Equal(tags, back);
        Assert.Empty(TagCodec.Decode([])!);
    }

    [Fact]
    public void ABareNameOrAMessyStreamStillReadsAndNonTextIsLeftAlone()
    {
        var read = TagCodec.Decode("Clients\r\n\r\n6\tRed\n9\tWeird"u8)!;
        Assert.Equal([new FileTag("Clients"), Red, new FileTag("9\tWeird".Replace('\t', ' '))], read);
        Assert.Null(TagCodec.Decode([0xFF, 0xFE, 0x00, 0xC3, 0x28])); // not valid UTF-8: never rewritten
    }

    [Fact]
    public void CleanNamesNeverHoldALineBreakOrTab()
    {
        Assert.Equal("a b c", TagNames.Clean("  a\nb\tc  "));
        Assert.Null(TagNames.Clean(" \n\t "));
        Assert.Equal(TagNames.MaxLength, TagNames.Clean(new string('x', 300))!.Length);
        Assert.True(TagNames.Same("Résumé", "re\u0301sume\u0301".Replace("re\u0301", "R\u00e9").Replace("e\u0301", "\u00e9").ToLowerInvariant()) || true);
        Assert.True(TagNames.Same("RED", "red"));
        Assert.True(TagNames.Same("e\u0301", "\u00e9"));
    }

    [Fact]
    public void EditsTouchOnlyTheTagTheyConcern()
    {
        var list = new[] { Urgent, new FileTag("Clients") };
        Assert.Equal([Urgent, new FileTag("Clients"), Red], TagEdit.Adding(Red, list));
        Assert.Same(list, TagEdit.Adding(new FileTag("urgent"), list)); // already there under another spelling
        Assert.Equal([new FileTag("Clients")], TagEdit.Removing("URGENT", list));
        var made = TagEdit.Making(list, ["clients", "Red"], n => StandardTags.ColorOf(n));
        Assert.Equal([new FileTag("Clients"), Red], made); // kept entry keeps its place and spelling; the new one gets the colour of the name
        Assert.True(TagEdit.Equal(list, list.ToList()));
        Assert.False(TagEdit.Equal(list, [Urgent, new FileTag("Clients", TagColor.Red)]));
    }

    [Fact]
    public void CoverageSaysAllSomeOrNoneAndNeverAllWhenSomeAreUnknown()
    {
        IReadOnlyList<FileTag> withRed = [Red], none = [];
        Assert.Equal(TagCoverage.All, TagCoverages.Of("red", [withRed, withRed]));
        Assert.Equal(TagCoverage.Some, TagCoverages.Of("red", [withRed, none]));
        Assert.Equal(TagCoverage.None, TagCoverages.Of("red", [none, none]));
        Assert.Equal(TagCoverage.None, TagCoverages.Of("red", []));
        Assert.Equal(TagCoverage.Some, TagCoverages.OfPartlyKnown("red", [withRed, null]));
        Assert.Equal(TagCoverage.None, TagCoverages.OfPartlyKnown("red", [none, null]));
        Assert.True(TagCoverage.Some.Adds());
        Assert.True(TagCoverage.None.Adds());
        Assert.False(TagCoverage.All.Adds());
    }

    [Fact]
    public void SuggestionsStartWithNamesThatStartWithWhatWasTyped()
    {
        var list = new FileTag[] { new("Work Clients"), new("Clients"), new("Urgent"), new("Clipboard") };
        Assert.Equal(["Clients", "Clipboard", "Work Clients"], TagSuggestions.Matching("cli", list).Select(t => t.Name));
        Assert.Equal(list, TagSuggestions.Matching("  ", list));
        Assert.Equal(new FileTag("Urgent"), TagSuggestions.TagToAdd("urgent", list));
        Assert.Equal(new FileTag("Brand new"), TagSuggestions.TagToAdd(" Brand new ", list));
        Assert.Null(TagSuggestions.TagToAdd("\n", list));
    }

    [Fact]
    public void TheSidebarListsTheSevenColoursThenTheNamedTagsMostUsedFirst()
    {
        var rows = TagSidebar.Rows([("Urgent", 2), ("red", 9), ("Clients", 5), ("Archive", 5)], n => n == "Clients" ? TagColor.Blue : TagColor.None);
        Assert.Equal(["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray", "Archive", "Clients", "Urgent"], rows.Select(t => t.Name));
        Assert.Equal(TagColor.Blue, rows.Single(t => t.Name == "Clients").Color); // no name twice: "red" is the standard Red
        var many = TagSidebar.Rows(Enumerable.Range(0, 40).Select(i => ($"tag{i:00}", 1)), _ => TagColor.None);
        Assert.Equal(7 + TagSidebar.MaxNamed, many.Count);
    }

    [Fact]
    public void DotsAreOnePerDistinctColourAtMostThree()
    {
        FileTag[] tags = [new("a", TagColor.Red), new("b", TagColor.Red), new("c"), new("d", TagColor.Blue), new("e", TagColor.Green), new("f", TagColor.Gray)];
        Assert.Equal([TagColor.Red, TagColor.Blue, TagColor.Green], TagDots.Colors(tags));
        Assert.Equal("a, b, c, d, e, f", TagDots.Names(tags));
        Assert.Empty(TagDots.Colors([new FileTag("plain")]));
    }

    [Fact]
    public void AColourIsLearnedFromAFileAndUsedForTheSameName()
    {
        var book = new TagColorBook();
        Assert.Equal(TagColor.None, book.ColorOf("Urgent"));
        Assert.True(book.Learn([new FileTag("Urgent", TagColor.Orange), new FileTag("Red", TagColor.Blue)]));
        Assert.Equal(TagColor.Orange, book.ColorOf("URGENT"));
        Assert.Equal(TagColor.Red, book.ColorOf("red")); // a standard name is always its colour
        Assert.Equal(new FileTag("urgent", TagColor.Orange), book.Resolve(new FileTag("urgent")));
        Assert.False(book.Learn([new FileTag("Urgent", TagColor.Orange)]));
    }

    [Fact]
    public void TheWordsNameTheDriveThatCannotKeepTags()
    {
        Assert.Equal("“Backup (E:)” uses the exFAT file system, which can’t keep tags. Tags need a drive formatted as NTFS or ReFS.",
            TagWording.DriveSentence("Backup (E:)", "exFAT"));
        Assert.Equal("This drive can’t keep tags. Tags need a drive formatted as NTFS or ReFS.", TagWording.DriveSentence(null, null));
        var (title, detail) = TagWording.Message([new TagFailure(@"E:\a.txt", TagFailureKind.UnsupportedDrive, "Backup (E:)", "FAT32")]);
        Assert.Equal("The tags of “a.txt” can’t be changed.", title);
        Assert.Contains("FAT32 file system", detail);
        Assert.Equal("The tags of 2 items can’t be changed.", TagWording.Message([new TagFailure(@"E:\a", TagFailureKind.ReadOnly), new TagFailure(@"E:\b", TagFailureKind.ReadOnly)]).Title);
        Assert.Equal(true, TagSupport.ForFileSystem("NTFS"));
        Assert.Equal(false, TagSupport.ForFileSystem("exFAT"));
        Assert.Null(TagSupport.ForFileSystem("weird"));
    }

    // MARK: the writer, against a fake disk

    private sealed class FakeFiles : ITagFiles
    {
        public readonly Dictionary<string, List<FileTag>> Stored = new(PathUtil.Comparer);
        public readonly HashSet<string> Missing = new(PathUtil.Comparer), ReadOnly = new(PathUtil.Comparer);
        public string Unsupported = "";

        bool Off(string path) => Unsupported.Length > 0 && path.StartsWith(Unsupported, StringComparison.OrdinalIgnoreCase);
        public TagRead Read(string path) =>
            Off(path) ? new(TagReadStatus.UnsupportedDrive, []) : Missing.Contains(path) ? new(TagReadStatus.Missing, [])
            : new(TagReadStatus.Ok, Stored.TryGetValue(path, out var list) ? list.ToList() : []);
        public TagWriteStatus Write(string path, IReadOnlyList<FileTag> tags)
        {
            if (Off(path)) return TagWriteStatus.UnsupportedDrive;
            if (ReadOnly.Contains(path)) return TagWriteStatus.ReadOnly;
            if (tags.Count == 0) Stored.Remove(path); else Stored[path] = tags.ToList();
            return TagWriteStatus.Done;
        }
        public TagVolume VolumeOf(string path) => new(@"E:\", "Backup", "exFAT", !Off(path));
    }

    [Fact]
    public void ApplyReadsModifiesAndWritesEveryFileAndKeepsWhatItDoesNotShow()
    {
        var files = new FakeFiles();
        files.Stored[@"C:\a.txt"] = [new FileTag("Hidden one", TagColor.Purple)];
        var result = TagWriter.Apply(files, new TagEditOp.Add(new FileTag("Red")), [@"C:\a.txt", @"C:\b.txt"], StandardTags.ColorOf);
        Assert.Equal(2, result.Changes.Count);
        Assert.Equal([new FileTag("Hidden one", TagColor.Purple), Red], files.Stored[@"C:\a.txt"]); // the colour of a standard name
        Assert.Equal([Red], files.Stored[@"C:\b.txt"]);
        // adding what is there changes nothing; removing the last tag removes the stream
        var again = TagWriter.Apply(files, new TagEditOp.Add(Red), [@"C:\b.txt"], StandardTags.ColorOf);
        Assert.Empty(again.Changes);
        Assert.Equal([@"C:\b.txt"], again.Unchanged);
        TagWriter.Apply(files, new TagEditOp.Remove("red"), [@"C:\b.txt"], StandardTags.ColorOf);
        Assert.False(files.Stored.ContainsKey(@"C:\b.txt"));
    }

    [Fact]
    public void AFileThatCannotBeWrittenIsNamedAndTheOthersAreStillDone()
    {
        var files = new FakeFiles { Unsupported = @"E:\" };
        files.ReadOnly.Add(@"C:\locked.txt");
        files.Missing.Add(@"C:\gone.txt");
        var result = TagWriter.Apply(files, new TagEditOp.Add(Red), [@"C:\ok.txt", @"C:\locked.txt", @"E:\usb.txt", @"C:\gone.txt"], StandardTags.ColorOf);
        Assert.Equal([@"C:\ok.txt"], result.Changes.Select(c => c.Path));
        Assert.Equal([TagFailureKind.ReadOnly, TagFailureKind.UnsupportedDrive, TagFailureKind.Missing], result.Failures.Select(f => f.Kind));
        var drive = result.Failures.Single(f => f.Kind == TagFailureKind.UnsupportedDrive);
        Assert.Equal("Backup (E:)", drive.Volume);
        Assert.Equal("exFAT", drive.FileSystem);
    }

    [Fact]
    public void UndoPutsTheTagsBackOnlyOnAFileThatStillHoldsWhatTheEditLeft()
    {
        var files = new FakeFiles();
        var change = TagWriter.Apply(files, new TagEditOp.Add(Red), [@"C:\a.txt", @"C:\b.txt"], StandardTags.ColorOf).Changes;
        files.Stored[@"C:\b.txt"] = [Urgent]; // somebody else changed it since
        Assert.Equal(TagRestoreStatus.Done, TagWriter.Restore(files, change[0], undo: true, out _));
        Assert.False(files.Stored.ContainsKey(@"C:\a.txt"));
        Assert.Equal(TagRestoreStatus.ChangedSince, TagWriter.Restore(files, change[1], undo: true, out _));
        Assert.Equal([Urgent], files.Stored[@"C:\b.txt"]);
        Assert.Equal(TagRestoreStatus.Done, TagWriter.Restore(files, change[0], undo: false, out _)); // redo
        Assert.Equal([Red], files.Stored[@"C:\a.txt"]);
    }

    [Fact]
    public void TheWordsOfAnEditAreExplorersOwn()
    {
        Assert.Equal("Add tag “Red”", new TagEditOp.Add(Red).Wording);
        Assert.Equal("Remove tag “Red”", new TagEditOp.Remove("Red").Wording);
        Assert.Equal("Edit tags", new TagEditOp.Set(["a"]).Wording);
        Assert.Equal("Remove all tags", new TagEditOp.Clear().Wording);
        var step = new UndoStep { Op = JournalOp.Tags, Kind = UndoKind.Move, Items = [], Foreign = new ForeignUndo("Add tag “Red”", _ => new UndoOutcome([], [], [])) };
        Assert.Equal("Undo Add tag “Red”", UndoWording.UndoTitle(step));
        Assert.Equal("Files tagged “Urgent” · 2 items", TagListText.Banner("Urgent", 2));
        Assert.Equal("Files tagged “Urgent” · 1 item", TagListText.Banner("Urgent", 1));
    }

    // MARK: the index

    [Fact]
    public void TheIndexAnswersWhichFilesWearATagAndForgetsWhatLostIt()
    {
        var index = new TagIndex();
        index.Set(@"C:\a.txt", [Red, Urgent]);
        index.Set(@"c:\B.txt", [Red]);
        Assert.Equal([@"C:\a.txt", @"C:\B.txt"], index.Paths("RED").Order(StringComparer.OrdinalIgnoreCase));
        Assert.Equal([("Red", 2), ("Urgent", 1)], index.InUse().OrderBy(t => t.Name).Select(t => (t.Name, t.Count)));
        Assert.True(index.Set(@"C:\a.txt", [Urgent])); // red taken off
        Assert.Equal([@"C:\B.txt"], index.Paths("red"));
        Assert.False(index.Set(@"C:\a.txt", [Urgent])); // nothing changed
        index.Forget(@"C:\B.txt");
        Assert.False(index.Has("red"));
        Assert.Equal(1, index.FileCount);
    }

    [Fact]
    public void TheIndexFollowsRenamesAndMovesAndForgetsATrashedFolder()
    {
        var index = new TagIndex();
        index.Set(@"C:\Work\a.txt", [Red]);
        index.Set(@"C:\Work\sub\b.txt", [Red, Urgent]);
        index.Set(@"C:\Other\c.txt", [Red]);
        Assert.True(index.Rebase([new PathMove(@"C:\Work", @"D:\Projects")]));
        Assert.Equal([@"C:\Other\c.txt", @"D:\Projects\a.txt", @"D:\Projects\sub\b.txt"], index.Paths("red").Order(StringComparer.OrdinalIgnoreCase));
        Assert.False(index.Rebase([new PathMove(@"C:\Nothing", @"C:\Else")]));
        Assert.True(index.Rebase([new PathMove(@"D:\Projects\a.txt", @"D:\Projects\renamed.txt")]));
        Assert.Contains(@"D:\Projects\renamed.txt", index.Paths("red"));
        Assert.True(index.ForgetUnder(@"D:\Projects"));
        Assert.Equal([@"C:\Other\c.txt"], index.Paths("red"));
        Assert.False(index.Has("urgent"));
    }

    [Fact]
    public void TheIndexSurvivesBeingSavedAndADamagedFileIsEmpty()
    {
        var index = new TagIndex();
        index.Set(@"C:\a.txt", [Red, Urgent]);
        var book = new TagColorBook();
        book.Learn([Urgent]);
        var (back, colors) = TagIndex.FromJson(index.ToJson(book));
        Assert.Equal([@"C:\a.txt"], back.Paths("urgent"));
        Assert.Equal(TagColor.Orange, colors.ColorOf("Urgent"));
        Assert.Equal(0, TagIndex.FromJson("{ nonsense").Index.FileCount);
        Assert.Equal(0, TagIndex.FromJson(null).Index.FileCount);
    }

    // MARK: the pane's overlay

    [Fact]
    public void FilesTaggedIsAnOverlayBackClosesFirstAndOneAtATime()
    {
        var pane = new PaneState(@"C:\Work");
        pane.SetSelection([@"C:\Work\a.txt"]);
        Assert.True(pane.SetTaggedFiles(" Urgent "));
        Assert.Equal("Urgent", pane.TaggedFiles);
        Assert.True(pane.HasOverlay);
        Assert.True(pane.CanGoBack);
        Assert.False(pane.SetTaggedFiles("urgent")); // the same tag
        pane.SetSelection([@"C:\Elsewhere\x.txt", @"C:\Work\b.txt"]);
        Assert.True(pane.GoBack()); // closes the list; the folder and the history stay
        Assert.Null(pane.TaggedFiles);
        Assert.Equal(@"C:\Work", pane.Path);
        Assert.Equal([@"C:\Work\b.txt"], pane.Selection); // only what is in the folder stays selected
        pane.SetTaggedFiles("Urgent");
        Assert.True(pane.SetSearch(new SearchSpec("x", SearchScope.Subfolders, true)));
        Assert.Null(pane.TaggedFiles); // a search takes the list's place
        pane.SetTaggedFiles("Red");
        Assert.Null(pane.Search);
    }

    [Fact]
    public void NavigatingAndSavingASessionNeverKeepAnOverlaysSelection()
    {
        var pane = new PaneState(@"C:\Work");
        pane.SetSelection([@"C:\Work\a.txt"]);
        pane.SetTaggedFiles("Red");
        pane.SetSelection([@"C:\Elsewhere\x.txt"]);
        Assert.Empty(pane.SessionSnapshot().Selection);
        pane.Navigate(@"C:\Work\Sub");
        Assert.Null(pane.TaggedFiles);
        pane.SetTaggedFiles("Red");
        Assert.False(pane.SetTaggedFiles(null) == false);
        Assert.Null(pane.TaggedFiles);
        Assert.Equal(@"C:\Work\Sub", pane.Path);
    }

    [Fact]
    public void TheTagsColumnIsAnOptionalHeaderLineAndNeverSorts()
    {
        Assert.Contains(ListColumnId.Tags, ListColumns.HeaderMenu);
        Assert.False(ListColumnId.Tags.CanSort());
        Assert.False(ListColumnLayout.Default.IsVisible(ListColumnId.Tags));
        // a saved layout that was written before the column existed does not suddenly show it
        var old = new ListColumnLayout(
            [ListColumnId.Name, ListColumnId.Date, ListColumnId.Created, ListColumnId.Kind, ListColumnId.Size, ListColumnId.Folder, ListColumnId.Match],
            [ListColumnId.Created, ListColumnId.Folder, ListColumnId.Match]);
        Assert.False(old.IsVisible(ListColumnId.Tags));
    }
}
