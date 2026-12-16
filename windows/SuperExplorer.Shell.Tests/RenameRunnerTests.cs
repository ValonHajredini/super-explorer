using SuperExplorer.Core;

namespace SuperExplorer.Shell.Tests;

/// <summary>Renaming several items at once on real files: all or nothing, never over anything, rings and shifted series work.</summary>
public sealed class RenameRunnerTests : IDisposable
{
    private readonly TempFolder temp = new();
    private readonly UndoDisk disk;

    public RenameRunnerTests() => disk = new UndoDisk(temp.At("Bin"), temp.At("Home"));

    public void Dispose() => temp.Dispose();

    private BatchRenameResult Run(params (string From, string To)[] pairs) =>
        RenameRunner.Run(pairs.Select(p => new RenamePair(temp.At(p.From), temp.At(p.To))).ToList(), disk);

    private string Text(string relative) => File.ReadAllText(temp.At(relative));

    [Fact]
    public void ARenameOfSeveralItemsLandsAndIsOneJournalList()
    {
        temp.File("a.txt", "a");
        temp.File("b.txt", "b");
        temp.Folder("dir");
        var result = Run(("a.txt", "x.txt"), ("b.txt", "y.txt"), ("dir", "folder"));
        Assert.Empty(result.Failures);
        Assert.Equal(3, result.Items.Count);
        Assert.Equal("a", Text("x.txt"));
        Assert.Equal("b", Text("y.txt"));
        Assert.True(Directory.Exists(temp.At("folder")));
    }

    [Fact]
    public void AShiftedSeriesWorksInOneGo()
    {
        for (var i = 1; i <= 3; i++) temp.File($"Photo {i}.jpg", i.ToString());
        var result = Run(("Photo 1.jpg", "Photo 2.jpg"), ("Photo 2.jpg", "Photo 3.jpg"), ("Photo 3.jpg", "Photo 4.jpg"));
        Assert.Empty(result.Failures);
        Assert.False(File.Exists(temp.At("Photo 1.jpg")));
        Assert.Equal("1", Text("Photo 2.jpg"));
        Assert.Equal("2", Text("Photo 3.jpg"));
        Assert.Equal("3", Text("Photo 4.jpg"));
    }

    [Fact]
    public void ASwapOfTwoNamesStepsAsideUnderAVisibleNameAndEndsWithBothRight()
    {
        temp.File("a.txt", "A");
        temp.File("b.txt", "B");
        var result = Run(("a.txt", "b.txt"), ("b.txt", "a.txt"));
        Assert.Empty(result.Failures);
        Assert.Equal("B", Text("a.txt"));
        Assert.Equal("A", Text("b.txt"));
        Assert.Equal(["a.txt", "b.txt"], Directory.GetFiles(temp.Path).Select(Path.GetFileName).Order());
    }

    [Fact]
    public void AnItemWithATakenNameIsRefusedAndEverythingGoesBack()
    {
        temp.File("a.txt", "a");
        temp.File("b.txt", "b");
        temp.File("taken.txt", "mine");
        var result = Run(("a.txt", "new-a.txt"), ("b.txt", "taken.txt"));
        Assert.Empty(result.Items);
        Assert.Empty(result.Stranded);
        var failure = Assert.Single(result.Failures);
        Assert.Equal(FailureReason.NameTaken, failure.Reason);
        Assert.Equal("a", Text("a.txt"));          // the first rename was taken back
        Assert.False(File.Exists(temp.At("new-a.txt")));
        Assert.Equal("mine", Text("taken.txt"));   // never overwritten
        Assert.Equal("b", Text("b.txt"));
    }

    [Fact]
    public void AMissingItemFailsTheWholeBatchBeforeAnythingMoves()
    {
        temp.File("a.txt", "a");
        var result = Run(("a.txt", "z.txt"), ("ghost.txt", "g.txt"));
        Assert.Equal(FailureReason.NotFound, Assert.Single(result.Failures).Reason);
        Assert.True(File.Exists(temp.At("a.txt")));
        Assert.False(File.Exists(temp.At("z.txt")));
    }

    [Fact]
    public void BadNamesDuplicatesAndNestedItemsAreRefusedBeforeAnythingIsTouched()
    {
        temp.File("a.txt");
        temp.File("b.txt");
        Assert.Contains("can’t be used", Assert.Single(Run(("a.txt", "x?.txt")).Failures).Sentence);
        Assert.Contains("More than one", Assert.Single(Run(("a.txt", "same.txt"), ("b.txt", "SAME.txt")).Failures).Sentence);
        temp.File("d/inner.txt");
        Assert.Contains("inside it", Assert.Single(Run(("d", "e"), ("d/inner.txt", "d/other.txt")).Failures).Sentence);
        Assert.True(File.Exists(temp.At("a.txt")));
        Assert.True(File.Exists(temp.At("d/inner.txt")));
    }

    [Fact]
    public void ACaseOnlyRenameWorks()
    {
        temp.File("photo.jpg", "p");
        var result = Run(("photo.jpg", "Photo.jpg"));
        Assert.Empty(result.Failures);
        Assert.Equal(["Photo.jpg"], Directory.GetFiles(temp.Path).Select(Path.GetFileName));
    }

    [Fact]
    public void ABatchRenameIsOneStepThatUndoTakesBackWhole()
    {
        temp.File("a.txt", "a");
        temp.File("b.txt", "b");
        temp.File("c.txt", "c");
        var result = Run(("a.txt", "x1.txt"), ("b.txt", "x2.txt"), ("c.txt", "x3.txt"));
        var entry = new JournalEntry(1, JournalOp.Rename, result.Items, DateTime.UtcNow, false);
        var step = UndoCapture.Capture(entry, disk)!;
        Assert.Equal("Undo Rename of 3 items", UndoWording.UndoTitle(step));
        var undo = UndoEngine.Apply(step, UndoDirection.Undo, disk);
        Assert.Empty(undo.Failures);
        Assert.Equal(["a.txt", "b.txt", "c.txt"], Directory.GetFiles(temp.Path).Select(Path.GetFileName).Order());
    }

    [Fact]
    public void CompressAndExtractAreUndoneAsCreatedItems()
    {
        temp.File("src/a.txt", "a");
        var zip = ZipCompressor.Compress([temp.At("src")]);
        var compress = UndoCapture.Capture(new JournalEntry(1, JournalOp.Compress, [new JournalItem(null, zip)], DateTime.UtcNow, false), disk)!;
        Assert.Equal("Undo Compress of “src.zip”", UndoWording.UndoTitle(compress));

        var made = ZipExtractor.Extract(zip, temp.At("out"));
        var extract = UndoCapture.Capture(new JournalEntry(2, JournalOp.Extract, [new JournalItem(zip, made.Folder)], DateTime.UtcNow, false), disk)!;
        Assert.Equal("Undo Extract of “src.zip”", UndoWording.UndoTitle(extract));
        Assert.Empty(UndoEngine.Apply(extract, UndoDirection.Undo, disk).Failures);
        Assert.False(Directory.Exists(made.Folder));
        Assert.Empty(UndoEngine.Apply(compress, UndoDirection.Undo, disk).Failures);
        Assert.False(File.Exists(zip));
    }
}
