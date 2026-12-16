using System.Diagnostics;
using System.Globalization;
using SuperExplorer.Core;
using static SuperExplorer.Core.StatusFit;

namespace SuperExplorer.Core.Tests;

/// <summary>The status bar's rules, ported from the Mac's StatusFit / CrumbFit / SelectionSize / StatusText tests.</summary>
public class StatusFitTests
{
    // "7 items, 3 groups  1 selected (3.2 GB)" 230 / "7 items · 1 sel." 105, the drive text 235 / 75, 140 that always stays (slider)
    private static readonly Widths Bar = new(230, 105, 235 + 140, 75 + 140, 140);

    private static Wording Choose(double bar, bool centerUsed = true, Widths? widths = null) =>
        StatusFit.Choose(bar, 12, widths ?? Bar, centerUsed);

    [Fact]
    public void AWideBarSaysEverythingLong()
    {
        Assert.Equal(Wording.Full, Choose(1200));
        Assert.Equal(Wording.Full, Choose(829)); // 230 + 24 + 200 + 375: exactly enough
    }

    [Fact]
    public void TheRightSideShortensFirstThenTheLeft()
    {
        Assert.Equal(new(Left.Full, Right.Short), Choose(828));
        Assert.Equal(new(Left.Full, Right.Short), Choose(669));
        Assert.Equal(new(Left.Short, Right.Short), Choose(668));
        Assert.Equal(new(Left.Short, Right.Short), Choose(544));
    }

    [Fact]
    public void ThenThePathIsSqueezedToItsFloorAndOnlyThenTheDriveTextGoes()
    {
        Assert.Equal(new(Left.Short, Right.Short), Choose(543));
        Assert.Equal(new(Left.Short, Right.Short), Choose(464));
        Assert.Equal(new(Left.Short, Right.Hidden), Choose(463));
        Assert.Equal(new(Left.Short, Right.Hidden), Choose(10));
    }

    [Fact]
    public void WithoutAPathNoRoomIsKeptForOne()
    {
        Assert.Equal(new(Left.Short, Right.Short), Choose(344, centerUsed: false));
        Assert.Equal(new(Left.Short, Right.Hidden), Choose(343, centerUsed: false));
        Assert.Equal(Wording.Full, Choose(629, centerUsed: false));
        Assert.Equal(new(Left.Full, Right.Short), Choose(628, centerUsed: false));
        Assert.Equal(new(Left.Short, Right.Short), Choose(628));
    }

    [Fact]
    public void TheWordingOnlyGetsShorterAsTheBarShrinksAndFitsWheneverAnyDoes()
    {
        foreach (var centerUsed in new[] { true, false })
        {
            var last = Wording.Full;
            for (var bar = 1400; bar >= 0; bar--)
            {
                var now = Choose(bar, centerUsed);
                Assert.True(now.Left >= last.Left && now.Right >= last.Right, $"bar {bar}: {last} → {now}");
                last = now;
            }
        }
        for (var bar = 0; bar <= 1400; bar += 3)
        {
            var w = Choose(bar, centerUsed: false);
            if (Bar.LeftShort + 24 + Bar.RightHidden <= bar + Slack) Assert.True(Bar.Of(w.Left) + 24 + Bar.Of(w.Right) <= bar + Slack);
        }
    }

    [Fact]
    public void ARightSideWithoutAShortWordingOnlyChangesTheLeft()
    {
        var flat = new Widths(230, 105, 140, 140, 140);
        Assert.Equal(Wording.Full, Choose(594, widths: flat));
        Assert.Equal(Left.Short, Choose(593, widths: flat).Left);
        Assert.Equal(new(Left.Short, Right.Hidden), Choose(10, widths: flat));
    }
}

public class CrumbFitTests
{
    private static readonly double[] Path = [100, 50, 30, 70, 60];

    private static int Hidden(double available, double[]? widths = null) => CrumbFit.HiddenCount(widths ?? Path, available, 4, 24);

    [Theory]
    [InlineData(1000, 0)]
    [InlineData(326, 0)]
    [InlineData(325, 1)]
    [InlineData(250, 1)]
    [InlineData(249, 2)]
    [InlineData(196, 2)]
    [InlineData(195, 3)]
    [InlineData(162, 3)]
    [InlineData(161, 3)] // the folder and the item never go
    [InlineData(0, 3)]
    public void TheDriveGoesFirstThenTheNextFolder(double available, int hidden) => Assert.Equal(hidden, Hidden(available));

    [Fact]
    public void AShortPathHasNothingToHideAndHidingNeverGrowsWithRoom()
    {
        Assert.Equal(0, Hidden(0, [80, 60]));
        Assert.Equal(0, Hidden(0, [80]));
        Assert.Equal(0, Hidden(0, []));
        Assert.Equal(1, Hidden(10, [100, 50, 60]));
        Assert.Equal(0, Hidden(218, [100, 50, 60]));
        var last = int.MaxValue;
        for (var room = 0; room <= 400; room++)
        {
            var now = Hidden(room);
            Assert.True(now <= last, $"room {room}");
            last = now;
        }
    }
}

public class SelectionSizeTests
{
    private static FileEntry File(string name, long? size) => new() { Path = @"C:\x\" + name, Name = name, Size = size };
    private static FileEntry Folder(string name) => new() { Path = @"C:\x\" + name, Name = name, IsDirectory = true };
    private static string[] Paths(IEnumerable<FileEntry> entries) => entries.Select(e => e.Path).ToArray();

    [Fact]
    public void FilesAreSummedWithoutRegardToCaseOfTheirPaths()
    {
        FileEntry[] entries = [File("a", 1_000), File("b", 2_500), File("c", 7), Folder("F")];
        var s = SelectionSize.Summarize([@"C:\X\A", entries[1].Path], entries)!;
        Assert.Equal((2, 0, 3_500L), (s.Files, s.Folders, s.TotalBytes));
        Assert.True(s.HasKnownSize && s.IsComplete && s.Unlisted == 0);
    }

    [Fact]
    public void FoldersNeedASizeFromSomeoneElse()
    {
        FileEntry[] entries = [File("a", 100), Folder("F"), Folder("G")];
        var none = SelectionSize.Summarize(Paths(entries), entries)!;
        Assert.Equal((1, 2, 2, 100L), (none.Files, none.Folders, none.UnmeasuredFolders, none.TotalBytes));
        var some = SelectionSize.Summarize(Paths(entries), entries, p => p.EndsWith('F') ? 900 : null)!;
        Assert.Equal((1, 1_000L), (some.UnmeasuredFolders, some.TotalBytes));
        Assert.True(SelectionSize.Summarize(Paths(entries), entries, _ => 50)!.IsComplete);
        Assert.False(SelectionSize.Summarize(Paths(entries[1..]), entries)!.HasKnownSize);
    }

    [Fact]
    public void AnUnlistedPathIsNotSizedAndNothingSelectedIsEmpty()
    {
        FileEntry[] entries = [File("a", 10)];
        var s = SelectionSize.Summarize([entries[0].Path, @"C:\x\new"], entries)!;
        Assert.Equal((1, 1, 10L), (s.Files, s.Unlisted, s.TotalBytes));
        Assert.Equal(new SelectionSummary(), SelectionSize.Summarize([], entries));
    }

    [Fact]
    public void ACancelledRunReturnsNothingAndAHundredThousandAreQuick()
    {
        var entries = Enumerable.Range(0, 100_000).Select(i => File($"file-{i}.dat", i)).ToArray();
        var paths = Paths(entries);
        Assert.Null(SelectionSize.Summarize(paths, entries, isCancelled: () => true));
        var clock = Stopwatch.StartNew();
        var s = SelectionSize.Summarize(paths, entries)!;
        Assert.Equal((100_000, 4_999_950_000L), (s.Files, s.FileBytes));
        Assert.True(clock.Elapsed.TotalSeconds < 3, $"took {clock.Elapsed}");
    }
}

public class StatusTextTests
{
    private static readonly CultureInfo English = CultureInfo.GetCultureInfo("en-GB");

    [Fact]
    public void ItemsGroupsAndSelected()
    {
        Assert.Equal("0 items", StatusText.Items(0, culture: English));
        Assert.Equal("1 item", StatusText.Items(1, culture: English));
        Assert.Equal("7 items, 3 groups", StatusText.Items(7, 3, culture: English));
        Assert.Equal("7 items, 1 group", StatusText.Items(7, 1, culture: English));
        Assert.Equal("7 items", StatusText.Items(7, 3, shortForm: true, culture: English));
        Assert.Equal("100,000 items", StatusText.Items(100_000, culture: English));
        Assert.Equal("1 selected", StatusText.Selected(1, culture: English));
        Assert.Equal("12 sel.", StatusText.Selected(12, shortForm: true, culture: English));
    }

    [Fact]
    public void TheSelectionSizeInBracketsAndSpoken()
    {
        var file = new SelectionSummary { Files = 1, FileBytes = 184 * 1024 };
        var folder = new SelectionSummary { Folders = 1, UnmeasuredFolders = 1 };
        var both = new SelectionSummary { Files = 1, FileBytes = 184 * 1024, Folders = 1, UnmeasuredFolders = 1 };
        Assert.Null(StatusText.SelectionSizeText(null, English));
        Assert.Null(StatusText.SelectionSizeText(new SelectionSummary(), English));
        Assert.Equal("(184 KB)", StatusText.SelectionSizeText(file, English));
        Assert.Equal("(0 bytes)", StatusText.SelectionSizeText(new SelectionSummary { Files = 1 }, English));
        Assert.Equal("(1 byte)", StatusText.SelectionSizeText(new SelectionSummary { Files = 1, FileBytes = 1 }, English));
        Assert.Equal("(—)", StatusText.SelectionSizeText(folder, English));
        Assert.Equal("(184 KB)", StatusText.SelectionSizeText(both, English));
        Assert.Equal("Folder sizes are not counted", StatusText.SelectionSizeSpoken(folder, English));
        Assert.Equal("184 KB", StatusText.SelectionSizeSpoken(file, English));
        Assert.Equal("184 KB, folders are not counted", StatusText.SelectionSizeSpoken(both, English));
    }

    [Fact]
    public void TheDriveWording()
    {
        const long gb = 1L << 30;
        Assert.Equal("Data (D:) · 182 GB free", StatusText.Volume("Data (D:)", 182 * gb, 476 * gb, culture: English));
        Assert.Equal("182 GB free", StatusText.Volume("Data (D:)", 182 * gb, 476 * gb, shortForm: true, culture: English));
        Assert.Null(StatusText.Volume("X", null, 10, culture: English));
        Assert.Null(StatusText.Volume("X", 10, null, culture: English));
        Assert.Null(StatusText.Volume("X", 5, 0, culture: English));
        Assert.Equal("8 GB free", StatusText.Volume("Stick", 9 * gb, 8 * gb, shortForm: true, culture: English));
    }

    [Fact]
    public void TheSettingIsReadLeniently()
    {
        Assert.True(StatusBarSettings.FromJson(new StatusBarSettings(true).ToJson()).Hidden);
        Assert.False(StatusBarSettings.FromJson(null).Hidden);
        Assert.False(StatusBarSettings.FromJson("not json").Hidden);
    }
}
