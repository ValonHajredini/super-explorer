using System.Globalization;

namespace SuperExplorer.Core.Tests;

/// <summary>What a folder's size says, the disk card's bar, sorting by size (ported from the Mac's FS1 rules tests).</summary>
public class FolderSizeRulesTests
{
    private static readonly CultureInfo En = CultureInfo.GetCultureInfo("en-US");
    private static FileEntry Folder(string name) => new() { Path = @"C:\fs1\" + name, Name = name, IsDirectory = true };
    private static FileEntry File(string name, long size) => new() { Path = @"C:\fs1\" + name, Name = name, Size = size };
    private static FolderSizeResult Result(long bytes, int items = 1, int unreadable = 0) => new(new FolderTotals(items, bytes, bytes, unreadable), 0, 0);
    private static List<string> Names(IEnumerable<FileEntry> entries) => entries.Select(e => e.Name).ToList();

    [Fact]
    public void TheListCellSaysCalculatingThenTheSize()
    {
        Assert.Equal("Calculating…", FolderSizeText.ListCell(null));
        Assert.Equal("3.05 MB", FolderSizeText.ListCell(Result(3_200_000), En));
        Assert.Equal("0 bytes", FolderSizeText.ListCell(Result(0, 0), En)); // an empty folder weighs nothing
        Assert.Equal("", FolderSizeText.ListCell(Result(0, 0, 1), En)); // a folder nobody may open has no size
        Assert.Equal("4.88 KB", FolderSizeText.ListCell(Result(5_000, 3, 1), En)); // partly readable: what could be read
    }

    [Fact]
    public void CalculatingShowsWhatTheWalkHasFoundSoFar()
    {
        Assert.Equal("Calculating…", FolderSizeText.CalculatingSoFar(null));
        Assert.Equal("Calculating…", FolderSizeText.CalculatingSoFar(0));
        Assert.Equal("Calculating… 1.11 GB", FolderSizeText.CalculatingSoFar(1_200_000_000, En));
    }

    [Fact]
    public void ADriveRootIsNotMeasuredOnItsOwn()
    {
        string[] mounts = [@"C:\", @"D:\"];
        Assert.True(FolderSizePolicy.IsManualOnly(@"C:\", mounts));
        Assert.True(FolderSizePolicy.IsManualOnly(@"\\server\share", []));
        Assert.True(FolderSizePolicy.IsManualOnly(@"C:\fixture-drive", [@"C:\fixture-drive"]));
        Assert.False(FolderSizePolicy.IsManualOnly(@"C:\Users", mounts));
        Assert.False(FolderSizePolicy.IsManualOnly(@"D:\Photos", mounts));
    }

    [Fact]
    public void TheCardFollowsTheOneSelectedFolderElseTheFoldersOwnPlace()
    {
        var here = @"C:\fs1";
        Assert.Equal(new FolderSizePolicy.Target(@"C:\fs1\Documents", FolderSizePolicy.TargetKind.Selected), FolderSizePolicy.TargetOf(here, Folder("Documents")));
        Assert.Equal(new FolderSizePolicy.Target(here, FolderSizePolicy.TargetKind.Current), FolderSizePolicy.TargetOf(here, File("a.txt", 1)));
        Assert.Equal(new FolderSizePolicy.Target(here, FolderSizePolicy.TargetKind.Current), FolderSizePolicy.TargetOf(here, null));
        var link = Folder("link") with { Link = LinkKind.Junction };
        Assert.False(link.HasMeasurableSize);
        Assert.Equal(FolderSizePolicy.TargetKind.Current, FolderSizePolicy.TargetOf(here, link).Kind);
    }

    [Fact]
    public void TheSelectionDemandNamesTheCardsFolderFirstAndLeavesDrivesOut()
    {
        var target = @"C:\fs1\Documents";
        var others = Enumerable.Range(0, 300).Select(i => $@"C:\fs1\f{i}").ToList();
        var demand = FolderSizePolicy.SelectionDemand(target, new[] { target }.Concat(others), [@"C:\"]);
        Assert.Equal(target, demand[0]);
        Assert.Equal(1 + FolderSizePolicy.SelectionLimit - 1, demand.Count); // the target once, then the first selected up to the limit
        Assert.Empty(FolderSizePolicy.SelectionDemand(@"C:\", [], [@"C:\"]));
    }

    [Fact]
    public void AListSortedBySizeReSortsInStepsNotOncePerAnswer()
    {
        Assert.Equal(0.4, FolderSizePolicy.SortInterval(50));
        Assert.Equal(2.5, FolderSizePolicy.SortInterval(100_000));
        Assert.Equal(4, FolderSizePolicy.SortInterval(10_000_000));
    }

    [Fact]
    public void TheFoldersSliceIsTakenOutOfTheUsedSpace()
    {
        var bar = DiskBar.Compute(994_000_000_000, 582_000_000_000, 48_700_000_000);
        Assert.InRange(bar.Used, 0.5356, 0.5376);
        Assert.InRange(bar.Highlight, 0.0480, 0.0500);
        Assert.Equal(582.0 / 994.0, bar.UsedTotal, 9); // the two parts together are the used space
        Assert.False(bar.HighlightTooSmall);
    }

    [Fact]
    public void ATinyFolderIsNotDrawnAndASmallOneIsAtLeastASliver()
    {
        var tiny = DiskBar.Compute(994_000_000_000, 582_000_000_000, 1_300_000);
        Assert.True(tiny.HighlightTooSmall);
        Assert.Equal(0, tiny.Highlight);
        var small = DiskBar.Compute(1_000_000_000_000, 500_000_000_000, 1_000_000_000);
        Assert.Equal(DiskBar.MinimumVisibleFraction, small.Highlight);
        Assert.False(small.HighlightTooSmall);
    }

    [Fact]
    public void AFolderBiggerThanTheUsedSpaceIsClampedAndNoHighlightIsJustTheUsedBar()
    {
        var clamped = DiskBar.Compute(100, 40, 90);
        Assert.Equal(0.4, clamped.Highlight);
        Assert.Equal(0, clamped.Used);
        Assert.Equal(new DiskBar.Segments(0.25, 0, false), DiskBar.Compute(100, 25, null));
        Assert.Equal(new DiskBar.Segments(0, 0, false), DiskBar.Compute(0, 0, 5));
    }

    [Fact]
    public void TheCardsWords()
    {
        Assert.Equal("Selected folder", DiskBar.Kicker(FolderSizePolicy.TargetKind.Selected));
        Assert.Equal("This folder", DiskBar.Kicker(FolderSizePolicy.TargetKind.Current));
        Assert.Equal("Too small to show in the bar", DiskBar.Legend("Documents", true));
        Assert.Contains("Documents", DiskBar.Legend("Documents", false));
    }

    [Fact]
    public void FoldersSortByTheirMeasuredSizeAndUnmeasuredOnesGoLastBothWays()
    {
        var list = new[] { File("big.bin", 5_000), File("small.txt", 10), Folder("Media"), Folder("Notes"), Folder("Empty"), Folder("Locked") };
        var sizes = new Dictionary<string, long>(PathUtil.Comparer) { [@"C:\fs1\Media"] = 3_200, [@"C:\fs1\Notes"] = 120, [@"C:\fs1\Empty"] = 0 }; // Locked: not measured
        long? Size(string path) => sizes.TryGetValue(path, out var s) ? s : null;
        // folders form their own block (Explorer's way): on top while ascending, at the bottom while descending
        Assert.Equal(["Empty", "Notes", "Media", "Locked", "small.txt", "big.bin"], Names(FolderSizeRanking.Sorted(list, new SortSpec(SortKey.Size, true), Size)));
        Assert.Equal(["big.bin", "small.txt", "Media", "Notes", "Empty", "Locked"], Names(FolderSizeRanking.Sorted(list, new SortSpec(SortKey.Size, false), Size)));
    }

    [Fact]
    public void ALinkToAFolderIsNeverGivenItsTargetsSize()
    {
        var link = Folder("link") with { Link = LinkKind.Junction };
        var sorted = FolderSizeRanking.Sorted([Folder("big"), link], new SortSpec(SortKey.Size, false), _ => 99);
        Assert.Equal(["big", "link"], Names(sorted));
        Assert.Null(sorted.First(e => e.Name == "link").Size);
    }

    [Fact]
    public void TheSortDoesNotLeaveMadeUpSizesOnTheEntries()
    {
        var sorted = FolderSizeRanking.Sorted([Folder("A"), File("f", 1)], new SortSpec(SortKey.Size), _ => 99);
        Assert.Null(sorted.First(e => e.Name == "A").Size); // other views read entry.Size
    }

    [Fact]
    public void UnmeasuredFoldersKeepTheirNameOrderAmongThemselves()
    {
        var list = new[] { Folder("b"), Folder("c"), Folder("a"), File("f", 1) };
        foreach (var ascending in new[] { true, false })
        {
            var names = Names(FolderSizeRanking.Sorted(list, new SortSpec(SortKey.Size, ascending), _ => null));
            Assert.Equal(ascending ? ["a", "b", "c", "f"] : ["f", "a", "b", "c"], names);
        }
    }

    [Fact]
    public void ABigListSortsTheSameThroughTheFastPath()
    {
        // above the fast-order threshold the entries are laid out by FastOrder first: the same rule must hold there
        var list = Enumerable.Range(0, 3_000).Select(i => File($"f{i}", i % 50 * 10)).ToList();
        var sizes = new Dictionary<string, long>(PathUtil.Comparer);
        for (var i = 0; i < 300; i++)
        {
            var dir = Folder($"d{i}");
            list.Add(dir);
            if (i % 3 != 0) sizes[dir.Path] = i * 7L;
        }
        long? Size(string path) => sizes.TryGetValue(path, out var s) ? s : null;
        foreach (var ascending in new[] { true, false })
        {
            var sorted = FolderSizeRanking.Sorted(list, new SortSpec(SortKey.Size, ascending), Size);
            var folders = sorted.Where(e => e.IsDirectory).ToList();
            var unmeasured = folders.Where(e => !sizes.ContainsKey(e.Path)).ToList();
            Assert.Equal(100, unmeasured.Count);
            // the unmeasured ones are the last 100 folders, in both directions
            Assert.True(folders.TakeLast(100).All(e => !sizes.ContainsKey(e.Path)));
            var measured = folders.Where(e => sizes.ContainsKey(e.Path)).Select(e => sizes[e.Path]).ToList();
            Assert.Equal(ascending ? measured.Order() : measured.OrderDescending(), measured);
        }
    }

    [Fact]
    public void ANullSizeStillSortsFirstAscendingWhenNothingIsMeasuring()
    {
        var list = new[] { File("file", 10), Folder("Folder"), File("big", 1000) };
        Assert.Equal(["Folder", "file", "big"], Names(ExplorerOrder.Sorted(list, new SortSpec(SortKey.Size))));
    }

    [Fact]
    public void TheEntryPipelineSortsByMeasuredSizesWhenGiven()
    {
        var list = new[] { File("a", 50), Folder("F"), Folder("G") };
        long? Sizes(string path) => path.EndsWith("F") ? 10 : path.EndsWith("G") ? 100 : null;
        // folders form a block at the bottom while descending, largest first within it
        Assert.Equal(["a", "G", "F"], Names(EntryPipeline.Display(list, false, new SortSpec(SortKey.Size, false), null, true, Sizes)));
        // not given: the folders sort as before (by name)
        Assert.Equal(["a", "F", "G"], Names(EntryPipeline.Display(list, false, new SortSpec(SortKey.Size, false))));
    }
}
