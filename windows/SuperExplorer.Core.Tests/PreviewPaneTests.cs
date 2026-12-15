using SuperExplorer.Core;

namespace SuperExplorer.Core.Tests;

public class PreviewPaneTests
{
    private static FileEntry File(string name, long? size = 10, int minute = 0) => new()
    {
        Path = @"C:\f\" + name, Name = name, Size = size, Modified = new DateTime(2026, 1, 1, 0, minute, 0, DateTimeKind.Utc),
    };

    [Fact]
    public void SettingsStartHiddenAndReadLeniently()
    {
        Assert.False(PreviewSettings.FromJson(null).Visible);
        Assert.False(PreviewSettings.FromJson("not json").Visible);
        Assert.Equal(new PreviewSettings(true, 333), PreviewSettings.FromJson(new PreviewSettings(true, 333).ToJson()));
        Assert.Null(PreviewSettings.FromJson("""{"visible":true,"width":"wide"}""").Width);
        Assert.True(PreviewSettings.FromJson("""{"visible":true}""").Visible);
        Assert.Null(PreviewSettings.FromJson("[1]").Width);
    }

    [Theory]
    [InlineData(1400, 1, 300)]
    [InlineData(1100, 1, 300)]
    [InlineData(1099, 1, 260)]
    [InlineData(1600, 4, 260)]
    public void DefaultWidthDependsOnTheWindowNotTheSelection(double window, int panes, double expected) =>
        Assert.Equal(expected, PreviewWidth.DefaultWidth(window, panes));

    [Fact]
    public void WidthIsClampedAndASavedOneWins()
    {
        Assert.Equal(240, PreviewWidth.Clamp(100));
        Assert.Equal(640, PreviewWidth.Clamp(9000));
        Assert.Equal(400, PreviewWidth.Clamp(400, available: 400));
        Assert.Equal(240, PreviewWidth.Clamp(500, available: 100)); // too little room: the minimum, the pane steps aside instead
        Assert.Equal(300, PreviewWidth.Clamp(double.NaN));
        Assert.Equal(420, PreviewWidth.Resolved(420, 1000));
        Assert.Equal(260, PreviewWidth.Resolved(null, 900));
    }

    [Fact]
    public void ThePaneStepsAsideWithAHysteresis()
    {
        var needed = PreviewWidth.RoomNeeded(320); // 560
        Assert.Equal(560, needed);
        Assert.True(PreviewWidth.HasRoom(560, needed, paneIsOut: false));
        Assert.False(PreviewWidth.HasRoom(559, needed, paneIsOut: false));
        Assert.False(PreviewWidth.HasRoom(570, needed, paneIsOut: true));
        Assert.True(PreviewWidth.HasRoom(584, needed, paneIsOut: true));
    }

    [Fact]
    public void ShownNeedsTheWishRoomAndAViewThatDoesNotPreviewItself()
    {
        Assert.True(PreviewPaneRules.IsShown(true, false, false));
        Assert.False(PreviewPaneRules.IsShown(false, false, false));
        Assert.False(PreviewPaneRules.IsShown(true, true, false));
        Assert.True(PreviewPaneRules.IsShown(true, true, true)); // search results are a list again
        Assert.False(PreviewPaneRules.IsShown(true, false, false, windowHasRoom: false));
    }

    [Fact]
    public void TheBestScoreWinsAndTheEarlierOneOnATie()
    {
        Assert.Null(PreviewMatch.Best([]));
        Assert.Null(PreviewMatch.Best([0, 0]));
        Assert.Equal(1, PreviewMatch.Best([0, 20, 20, 5]));
        Assert.Equal(3, PreviewMatch.Best([0, 20, 20, 25]));
    }

    [Fact]
    public void ARendererLivesAndDiesWithItsFile()
    {
        var a = File("a.png");
        Assert.Equal(PreviewRendererLifetime.Step.Replace, PreviewRendererLifetime.Decide(false, a, a));
        Assert.Equal(PreviewRendererLifetime.Step.Replace, PreviewRendererLifetime.Decide(true, null, a));
        Assert.Equal(PreviewRendererLifetime.Step.Keep, PreviewRendererLifetime.Decide(true, a, a with { }));
        Assert.Equal(PreviewRendererLifetime.Step.Refresh, PreviewRendererLifetime.Decide(true, a, File("a.png", 11)));
        Assert.Equal(PreviewRendererLifetime.Step.Refresh, PreviewRendererLifetime.Decide(true, a, File("a.png", 10, minute: 5)));
    }

    [Fact]
    public void TargetsFollowTheSelectionCount()
    {
        Assert.Equal(PreviewTargetKind.Folder, PreviewTarget.For(0));
        Assert.Equal(PreviewTargetKind.Single, PreviewTarget.For(1));
        Assert.Equal(PreviewTargetKind.Multiple, PreviewTarget.For(2));
    }

    [Fact]
    public void ImagesAreByExtension()
    {
        Assert.True(PreviewKinds.IsImage("PNG"));
        Assert.True(PreviewKinds.IsImage(".jpg"));
        Assert.False(PreviewKinds.IsImage("txt"));
        Assert.False(PreviewKinds.IsImage(""));
    }

    [Fact]
    public void TheCardsSayKindAndSize()
    {
        Assert.Equal("PNG File · 2 KB", PreviewText.Subtitle("PNG File", false, 2048, null));
        Assert.Equal("File folder · 3 items", PreviewText.Subtitle("File folder", true, null, 3));
        Assert.Equal("File folder", PreviewText.Subtitle("File folder", true, null, null));
        Assert.Equal("PDF File", PreviewText.Subtitle("PDF File", false, null, null));
        var (title, subtitle) = PreviewText.Multiple(3, 2048, hasFolders: true);
        Assert.Equal("3 items", title);
        Assert.Equal("2 KB · folder sizes not included", subtitle);
        Assert.Equal("2 KB", PreviewText.Multiple(2, 2048, false).Subtitle);
    }

    [Fact]
    public void ASelectionAddsUpFilesAndNotesFolders()
    {
        var folder = new FileEntry { Path = @"C:\f\d", Name = "d", IsDirectory = true };
        var sum = PreviewSelectionSize.Of([File("a", 5), File("b", 7), folder]);
        Assert.Equal(12, sum.FilesSize);
        Assert.True(sum.HasFolders);
        Assert.False(PreviewSelectionSize.Of([File("a", 5)]).HasFolders);
    }

    [Fact]
    public void RowsWithTheSameLabelCollapseToTheHighestPriority()
    {
        var merged = InfoRowMerge.Merge<string>(
        [
            new("Size", 30, 0, "--"), new("Created", 10, 0, "Monday"), new("Size", 30, 10, "1.2 GB"),
            new("Tags", 40, 5, null), new("Where", 20, 0, "C:\\f"),
        ]);
        Assert.Equal(["Created", "Where", "Size"], merged.Select(r => r.Label));
        Assert.Equal("1.2 GB", merged[2].Value);
        // a higher priority with no value leaves the lower one standing
        var kept = InfoRowMerge.Merge<string>([new("Size", 1, 0, "--"), new("Size", 1, 9, null)]);
        Assert.Equal("--", Assert.Single(kept).Value);
    }

    [Fact]
    public void ZoomStepsGoByTwentyFive()
    {
        Assert.Equal(125, ImageZoom.StepZoom(100, 1));
        Assert.Equal(100, ImageZoom.StepZoom(110, -1));
        Assert.Equal(100, ImageZoom.StepZoom(87, 1));
        Assert.Equal(800, ImageZoom.StepZoom(800, 1));
        Assert.Equal(25, ImageZoom.StepZoom(25, -1));
        Assert.Equal("Fit", ImageZoom.Label(null));
        Assert.Equal("125%", ImageZoom.Label(125));
        Assert.Equal("800 × 600 · Fit", ImageZoom.Status(ImageZoom.Dimensions(800, 600), null));
        Assert.Equal("Fit", ImageZoom.Status(null, null));
    }

    [Fact]
    public void FitNeverBlowsASmallPictureUp()
    {
        Assert.Equal(1, ImageZoom.FitScale((500, 500), (100, 50)));
        Assert.Equal(0.5, ImageZoom.FitScale((500, 500), (1000, 400)));
        Assert.Equal(1, ImageZoom.FitScale((0, 0), (100, 50)));
        Assert.Equal((50.0, 100.0), ImageZoom.RotatedSize((100, 50), 90));
        Assert.Equal((100.0, 50.0), ImageZoom.RotatedSize((100, 50), 180));
        Assert.Equal(0, ImageZoom.RotateStep(270));
        Assert.Equal((50.0, 100.0), ImageZoom.DisplaySize(100, 50, 6));
    }

    [Fact]
    public void ABigPhotoIsDecodedInTwoPassesAndAHugeOneNotAtAll()
    {
        Assert.Equal([1280, 4096], ImageDecodePlan.Sides(6000, 4000));
        Assert.Equal([1280, 2560], ImageDecodePlan.Sides(2560, 1000));
        Assert.Equal([1000], ImageDecodePlan.Sides(1000, 800)); // not twice the quick pass: once
        Assert.Equal([2559], ImageDecodePlan.Sides(2559, 100));
        Assert.Equal([4096], ImageDecodePlan.Sides(0, 0)); // the header did not say
        Assert.Empty(ImageDecodePlan.Sides(10_000, 10_000)); // 100 megapixels: the shell draws it
        Assert.Equal([1280, 4096], ImageDecodePlan.Sides(8000, 8000)); // exactly 64 megapixels is still ours
    }

    // 2 x 1 picture: left pixel red-ish (1), right (2)
    private static readonly byte[] TwoByOne = [1, 1, 1, 255, 2, 2, 2, 255];

    [Theory]
    [InlineData(1, 2, 1, new byte[] { 1, 2 })]
    [InlineData(2, 2, 1, new byte[] { 2, 1 })]
    [InlineData(3, 2, 1, new byte[] { 2, 1 })]
    [InlineData(4, 2, 1, new byte[] { 1, 2 })]
    [InlineData(5, 1, 2, new byte[] { 1, 2 })]
    [InlineData(6, 1, 2, new byte[] { 1, 2 })] // turned clockwise: the left pixel ends up on top
    [InlineData(7, 1, 2, new byte[] { 2, 1 })]
    [InlineData(8, 1, 2, new byte[] { 2, 1 })] // counter-clockwise: the right pixel on top
    public void OrientationTurnsThePixels(int orientation, int width, int height, byte[] expected)
    {
        var (bgra, w, h) = PixelOrientation.Apply(TwoByOne, 2, 1, orientation);
        Assert.Equal((width, height), (w, h));
        Assert.Equal(expected, Enumerable.Range(0, w * h).Select(i => bgra[i * 4]).ToArray());
    }

    [Fact]
    public void AnUnknownOrientationLeavesThePixelsAlone()
    {
        Assert.Same(TwoByOne, PixelOrientation.Apply(TwoByOne, 2, 1, 0).Bgra);
        Assert.Same(TwoByOne, PixelOrientation.Apply(TwoByOne, 2, 1, 9).Bgra);
        Assert.Same(TwoByOne, PixelOrientation.Apply(TwoByOne, 2, 1, 1).Bgra);
    }
}
