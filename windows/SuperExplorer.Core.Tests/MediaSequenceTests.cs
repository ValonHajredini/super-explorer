using SuperExplorer.Core;
using Xunit;

namespace SuperExplorer.Core.Tests;

/// <summary>The picture and video viewer's rules (the Mac's X17 tests, ported).</summary>
public class MediaSequenceTests
{
    private static FileEntry F(string name, bool dir = false, long size = 5000) =>
        new() { Path = @"C:\f\" + name, Name = name, IsDirectory = dir, Size = dir ? null : size };

    private static readonly IReadOnlyList<FileEntry> Folder =
    [
        F("Sub", dir: true), F("a.jpg"), F("notes.txt"), F("b.mp4"), F("c.png"), F("song.mp3"), F("code.ts"), F("d.webp"),
    ];

    [Fact]
    public void KindsAreDecidedByTheExtension()
    {
        Assert.Equal(ViewerKind.Picture, ViewerKinds.Kind("JPG"));
        Assert.Equal(ViewerKind.Video, ViewerKinds.Kind(".mp4"));
        Assert.Null(ViewerKinds.Kind("mp3"));
        Assert.Null(ViewerKinds.Kind("ts"));
        Assert.Null(ViewerKinds.Kind("mts", 10));
        Assert.Null(ViewerKinds.Kind(""));
    }

    [Fact]
    public void OneItemOpenedShowsEveryPictureAndVideoOfTheFolderInOrder()
    {
        var s = MediaSequence.For(Folder, [Folder[3]]);
        Assert.Equal(["a.jpg", "b.mp4", "c.png", "d.webp"], s.Paths.Select(Path.GetFileName));
        Assert.Equal(1, s.Index);
        Assert.Equal("2 of 4", s.Position);
    }

    [Fact]
    public void SeveralOpenedShowExactlyThose()
    {
        var s = MediaSequence.For(Folder, [Folder[4], Folder[1]]);
        Assert.Equal(["a.jpg", "c.png"], s.Paths.Select(Path.GetFileName));
        Assert.Equal("c.png", Path.GetFileName(s.Current));
    }

    [Fact]
    public void AFixedSetKeepsTheOrderGiven()
    {
        var s = MediaSequence.For(Folder, [Folder[4]], fixedSet: true);
        Assert.Single(s.Paths);
        var t = MediaSequence.For([], [Folder[4], Folder[1]], fixedSet: true);
        Assert.Equal(["c.png", "a.jpg"], t.Paths.Select(Path.GetFileName));
    }

    [Fact]
    public void NothingViewableIsEmpty()
    {
        Assert.True(MediaSequence.For(Folder, [Folder[2]]).IsEmpty);
        Assert.Equal("", MediaSequence.Empty.Position);
    }

    [Fact]
    public void SteppingDoesNotWrap()
    {
        var s = MediaSequence.For(Folder, [Folder[1]]);
        Assert.Equal(0, s.Step(-1).Index);
        Assert.False(s.CanStepBack);
        Assert.Equal(3, s.Last().Step(1).Index);
        Assert.False(s.Last().CanStepForward);
        Assert.Equal(2, s.Step(1).Step(1).Index);
        Assert.Equal(0, s.Last().First().Index);
    }

    [Fact]
    public void NeighboursFollowTheDirectionOfTravel()
    {
        var s = MediaSequence.For(Folder, [Folder[3]]);
        Assert.Equal([2, 0], s.Neighbours(1));
        Assert.Equal([0, 2], s.Neighbours(-1));
        Assert.Equal([1], s.First().Neighbours(-1));
    }

    [Fact]
    public void WhenTheItemOnShowIsDeletedTheNextTakesItsPlace()
    {
        var s = MediaSequence.For(Folder, [Folder[3]]);             // b.mp4
        var after = s.Follow([@"C:\f\a.jpg", @"C:\f\c.png", @"C:\f\d.webp"]);
        Assert.Equal("c.png", Path.GetFileName(after.Current));
        var last = s.Last();
        var afterLast = last.Follow([@"C:\f\a.jpg", @"C:\f\b.mp4", @"C:\f\c.png"]);
        Assert.Equal("c.png", Path.GetFileName(afterLast.Current));
    }

    [Fact]
    public void NewPicturesJoinAndTheItemOnShowStays()
    {
        var s = MediaSequence.For(Folder, [Folder[3]]);
        var after = s.Follow([@"C:\f\0.jpg", @"C:\f\a.jpg", @"C:\f\b.mp4", @"C:\f\c.png"]);
        Assert.Equal("b.mp4", Path.GetFileName(after.Current));
        Assert.Equal(2, after.Index);
        Assert.True(s.Follow([]).IsEmpty);
    }

    [Fact]
    public void AFixedSetOnlyLosesWhatIsGone()
    {
        var s = MediaSequence.For([], [Folder[1], Folder[4]], fixedSet: true);
        var after = s.Follow([@"C:\f\a.jpg", @"C:\f\zzz.jpg"], fixedSet: true);
        Assert.Equal(["a.jpg"], after.Paths.Select(Path.GetFileName));
    }

    [Fact]
    public void ARenamedItemStaysOnShow()
    {
        var s = MediaSequence.For(Folder, [Folder[3]]).Renamed(@"C:\f\b.mp4", @"C:\f\b2.mp4");
        Assert.Equal(@"C:\f\b2.mp4", s.Current);
    }

    [Fact]
    public void TheStripCentresATile()
    {
        Assert.Equal(0, MediaSequence.CenterOffset(0, 74, 8, 800));
        Assert.Equal(10 * 82 + 37 - 400, MediaSequence.CenterOffset(10, 74, 8, 800));
    }
}
