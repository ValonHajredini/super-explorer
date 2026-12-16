using SuperExplorer.Core;
using Xunit;

namespace SuperExplorer.Core.Tests;

/// <summary>w_39 · the gallery view's rules (the Mac's V3 tests, ported).</summary>
public class GalleryTests
{
    [Fact]
    public void TheTileIsTheSixtyFourBucketPlusTheRingsRoom()
    {
        Assert.Equal(64, GalleryLayout.ThumbnailSide);
        Assert.Equal(64, ThumbnailSizing.Bucket(GalleryLayout.ThumbnailSide));
        Assert.Equal(74, GalleryLayout.ItemSide);
        Assert.Equal(90, GalleryLayout.StripHeight);
    }

    [Fact]
    public void TheInsetLetsTheFirstAndTheLastTileSitInTheMiddle()
    {
        Assert.Equal(363, GalleryLayout.CenteringInset(800));
        Assert.Equal(0, GalleryLayout.CenteringInset(74));
        Assert.Equal(0, GalleryLayout.CenteringInset(40));
        var inset = GalleryLayout.CenteringInset(800);
        Assert.Equal(2 * inset, GalleryLayout.ContentWidth(0, inset));
        Assert.Equal(2 * inset + 74, GalleryLayout.ContentWidth(1, inset));
        Assert.Equal(2 * inset + 3 * 74 + 2 * 4, GalleryLayout.ContentWidth(3, inset));
    }

    [Fact]
    public void TheOffsetThatCentresATileIsClamped()
    {
        const double viewport = 800;
        const int count = 100;
        Assert.Equal(0, GalleryLayout.CenteredOffset(0, count, viewport));
        Assert.Equal(78, GalleryLayout.CenteredOffset(1, count, viewport));
        Assert.Equal(780, GalleryLayout.CenteredOffset(10, count, viewport));
        var inset = GalleryLayout.CenteringInset(viewport);
        var content = GalleryLayout.ContentWidth(count, inset);
        Assert.Equal(content - viewport, GalleryLayout.CenteredOffset(count - 1, count, viewport));
        var offset = GalleryLayout.CenteredOffset(40, count, viewport);
        Assert.InRange(inset + 40 * 78 + 37 - offset - viewport / 2, -1, 1);
        Assert.Equal(content - viewport, GalleryLayout.CenteredOffset(5000, count, viewport));
        Assert.Equal(0, GalleryLayout.CenteredOffset(-5, count, viewport));
        Assert.Equal(0, GalleryLayout.CenteredOffset(0, 1, 2000)); // one tile in a wide strip: nothing to scroll
    }

    [Fact]
    public void StepsStopAtTheEnds()
    {
        Assert.Equal(4, GalleryLayout.Step(3, +1, 10));
        Assert.Equal(2, GalleryLayout.Step(3, -1, 10));
        Assert.Equal(0, GalleryLayout.Step(0, -1, 10));
        Assert.Equal(9, GalleryLayout.Step(9, +1, 10));
        Assert.Equal(-1, GalleryLayout.Step(0, +1, 0));
    }

    [Fact]
    public void APictureKeepsItsProportionsAndIsNeverBlownUp()
    {
        var box = (900.0, 500.0);
        Assert.Equal((667.0, 500.0), GalleryLayout.Fit((4000, 3000), box));
        Assert.Equal((375.0, 500.0), GalleryLayout.Fit((3000, 4000), box));
        Assert.Equal((900.0, 150.0), GalleryLayout.Fit((6000, 1000), box));
        Assert.Equal((160.0, 100.0), GalleryLayout.Fit((160, 100), box));
        Assert.Equal((800.0, 500.0), GalleryLayout.Fit((160, 100), box, double.PositiveInfinity));
        Assert.Equal((0.0, 0.0), GalleryLayout.Fit((0, 0), box));
        Assert.Equal((0.0, 0.0), GalleryLayout.Fit((10, 10), (0, 0)));
    }

    [Fact]
    public void APictureIsDecodedAtTheSizeItIsDrawnAt()
    {
        var box = (900.0, 500.0);
        Assert.Equal(1536, GalleryLayout.DecodePixels((4000, 3000), box, 2));
        Assert.Equal(768, GalleryLayout.DecodePixels((4000, 3000), box, 1));
        Assert.Equal(320, GalleryLayout.DecodePixels((320, 200), box, 2));
        Assert.Equal(GalleryLayout.MaxDecodedPixels, GalleryLayout.DecodePixels((12000, 8000), (6000, 4000), 2));
        Assert.Equal(GalleryLayout.DecodePixels((4000, 3000), (900, 500), 2), GalleryLayout.DecodePixels((4000, 3000), (904, 507), 2));
        Assert.Equal(256, GalleryLayout.DecodePixels((4000, 3000), (40, 30), 1));
        Assert.Equal(256, GalleryLayout.DecodePixels((0, 0), box, 2));
    }

    [Fact]
    public void AnEnormousPictureIsLeftToTheShell()
    {
        Assert.True(GalleryLayout.DecodesInProcess((6000, 4000)));
        Assert.True(GalleryLayout.DecodesInProcess((8000, 8000))); // exactly 64 MP
        Assert.False(GalleryLayout.DecodesInProcess((20000, 20000)));
        Assert.False(GalleryLayout.DecodesInProcess((2000, 80000)));
    }

    [Fact]
    public void DocumentsAreAskedForInStepsOf128()
    {
        Assert.Equal(768, GalleryLayout.ThumbnailPoints((700, 500)));
        Assert.Equal(1024, GalleryLayout.ThumbnailPoints((900, 500)));
        Assert.Equal(256, GalleryLayout.ThumbnailPoints((100, 100)));
        Assert.Equal(1024, GalleryLayout.ThumbnailPoints((3000, 2000)));
        Assert.Equal(256, GalleryLayout.ThumbnailPoints((0, 0)));
        Assert.Equal(GalleryLayout.ThumbnailPoints((900, 500)), GalleryLayout.ThumbnailPoints((910, 480)));
    }

    [Fact]
    public void TheNeighboursAreTheNextOneFirstThenThePreviousOne()
    {
        Assert.Equal([6, 4], GalleryLayout.Neighbours(5, 10));
        Assert.Equal([1], GalleryLayout.Neighbours(0, 10));
        Assert.Equal([8], GalleryLayout.Neighbours(9, 10));
        Assert.Empty(GalleryLayout.Neighbours(0, 1));
        Assert.Empty(GalleryLayout.Neighbours(0, 0));
    }

    [Fact]
    public void ThePreviewShowsTheItemLastClickedWhileItIsSelected()
    {
        Assert.Null(GalleryFocus.PreviewItem([], null));
        Assert.Equal(@"C:\x\a", GalleryFocus.PreviewItem([@"C:\x\a"], @"C:\x\a"));
        Assert.Equal(@"C:\x\b", GalleryFocus.PreviewItem([@"C:\x\a", @"C:\x\b", @"C:\x\c"], @"C:\x\b"));
        Assert.Equal(@"C:\x\B", GalleryFocus.PreviewItem([@"C:\x\a", @"C:\x\b", @"C:\x\c"], @"C:\x\B")); // paths ignore case
        Assert.Equal(@"C:\x\c", GalleryFocus.PreviewItem([@"C:\x\a", @"C:\x\b", @"C:\x\c"], null));
        Assert.Equal(@"C:\x\c", GalleryFocus.PreviewItem([@"C:\x\a", @"C:\x\b", @"C:\x\c"], @"C:\x\d"));
        Assert.Null(GalleryFocus.PreviewItem([], @"C:\x\a"));
    }

    [Fact]
    public void AnEmptySelectionBecomesTheFirstItemButASelectionOnItsWayIsLeftAlone()
    {
        string[] entries = [@"C:\x\a", @"C:\x\b"];
        Assert.Equal(@"C:\x\a", GalleryFocus.InitialSelection([], entries));
        Assert.Null(GalleryFocus.InitialSelection([], []));
        Assert.Null(GalleryFocus.InitialSelection([@"C:\x\b"], entries));
        Assert.Null(GalleryFocus.InitialSelection([@"C:\x\new"], entries));
    }

    [Fact]
    public void WhenTheItemOnShowGoesTheOneThatTookItsPlaceIsSelected()
    {
        string[] urls = [@"C:\x\a", @"C:\x\b", @"C:\x\c"];
        Assert.Equal(@"C:\x\b", GalleryFocus.Replacement(1, urls));
        Assert.Equal(@"C:\x\c", GalleryFocus.Replacement(3, urls));
        Assert.Null(GalleryFocus.Replacement(0, []));
        Assert.Equal(@"C:\x\a", GalleryFocus.Replacement(-1, urls));
    }

    [Fact]
    public void TheCaptionSaysTypeAndSize()
    {
        Assert.Equal("PNG File · " + Formatting.FormatSize(19), GalleryCaption.Detail("PNG File", false, 19, null));
        Assert.Equal("File folder · 12 items", GalleryCaption.Detail("File folder", true, null, 12));
        Assert.Equal("File folder · 1 item", GalleryCaption.Detail("File folder", true, null, 1));
        Assert.Equal("File folder", GalleryCaption.Detail("File folder", true, null, null));
        Assert.Equal("Text Document", GalleryCaption.Detail("Text Document", false, null, null));
    }
}
