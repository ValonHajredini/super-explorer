using Xunit;

namespace SuperExplorer.Core.Tests;

public class PreviewMediaTests
{
    [Theory]
    [InlineData("mp4", PreviewMediaKind.Video)]
    [InlineData(".MOV", PreviewMediaKind.Video)]
    [InlineData("mkv", PreviewMediaKind.Video)]
    [InlineData("mp3", PreviewMediaKind.Audio)]
    [InlineData("WAV", PreviewMediaKind.Audio)]
    [InlineData("flac", PreviewMediaKind.Audio)]
    public void WhichFilesPlay(string extension, PreviewMediaKind kind) => Assert.Equal(kind, PreviewMediaKinds.Kind(extension));

    [Theory]
    [InlineData("ts")]
    [InlineData("tsx")]
    [InlineData("m3u8")]
    [InlineData("txt")]
    [InlineData("")]
    [InlineData(null)]
    public void TypeScriptAndOtherFilesAreNotMedia(string? extension) => Assert.Null(PreviewMediaKinds.Kind(extension, 5_000_000));

    [Fact]
    public void AnMtsUnderAMegabyteIsASourceFileNotAClip()
    {
        Assert.Null(PreviewMediaKinds.Kind("mts", 4_000));
        Assert.Null(PreviewMediaKinds.Kind("mts", PreviewMediaKinds.SmallestCamcorderClip - 1));
        Assert.Equal(PreviewMediaKind.Video, PreviewMediaKinds.Kind("mts", PreviewMediaKinds.SmallestCamcorderClip));
        Assert.Equal(PreviewMediaKind.Video, PreviewMediaKinds.Kind("mts")); // size unknown: believe the name
    }

    [Fact]
    public void ProtectedContentWinsThenPlayableWithTracks()
    {
        Assert.Equal(MediaOutcome.Protected, PreviewMediaRules.Outcome(true, true, true));
        Assert.Equal(MediaOutcome.Playable, PreviewMediaRules.Outcome(true, false, true));
        Assert.Equal(MediaOutcome.Unplayable, PreviewMediaRules.Outcome(true, false, false));
        Assert.Equal(MediaOutcome.Unplayable, PreviewMediaRules.Outcome(false, false, true));
    }

    [Fact]
    public void TheMessagesAreSentencesAndAPlayableFileHasNone()
    {
        Assert.Null(PreviewMediaRules.Message(MediaOutcome.Playable, PreviewMediaKind.Video));
        Assert.StartsWith("This video can’t be played", PreviewMediaRules.Message(MediaOutcome.Unplayable, PreviewMediaKind.Video));
        Assert.StartsWith("This audio can’t be played", PreviewMediaRules.Message(MediaOutcome.Unplayable, PreviewMediaKind.Audio));
        Assert.Contains("copy-protected", PreviewMediaRules.Message(MediaOutcome.Protected, PreviewMediaKind.Video));
        Assert.Contains("copy-protected", PreviewMediaRules.Message(MediaOutcome.Protected, PreviewMediaKind.Audio));
    }

    [Theory]
    [InlineData(null, 0)]
    [InlineData(0.0, 0)]
    [InlineData(-3.0, 0)]
    [InlineData(double.NaN, 0)]
    [InlineData(5.0, 0.5)]
    [InlineData(10.0, 1.0)]
    [InlineData(600.0, 1.0)]
    public void ThePosterIsATenthInAtMostASecond(double? duration, double expected) => Assert.Equal(expected, PreviewMediaRules.PosterTime(duration), 6);

    [Theory]
    [InlineData(1.97, "0:02")]
    [InlineData(0, "0:00")]
    [InlineData(59.4, "0:59")]
    [InlineData(154, "2:34")]
    [InlineData(3723, "1:02:03")]
    [InlineData(-5, "0:00")]
    public void Durations(double seconds, string text) => Assert.Equal(text, PreviewMediaFormat.Duration(seconds));

    [Theory]
    [InlineData(60.0, "60 fps")]
    [InlineData(29.97, "29.97 fps")]
    [InlineData(29.970029970029969, "29.97 fps")]
    [InlineData(23.976, "23.98 fps")]
    [InlineData(24.0004, "24 fps")]
    [InlineData(12.5, "12.5 fps")]
    public void FrameRates(double fps, string text) => Assert.Equal(text, PreviewMediaFormat.FrameRate(fps));

    [Fact]
    public void ADimensionLineAndAClipShotUpright()
    {
        Assert.Equal("1920 × 1080", PreviewMediaFormat.Dimensions(1920, 1080));
        Assert.Equal((1920, 1080), PreviewMediaFormat.DisplaySize(1920, 1080, 0));
        Assert.Equal((1080, 1920), PreviewMediaFormat.DisplaySize(1920, 1080, 90));
        Assert.Equal((1080, 1920), PreviewMediaFormat.DisplaySize(1920, 1080, 270));
        Assert.Equal((1920, 1080), PreviewMediaFormat.DisplaySize(1920, 1080, 180));
    }

    [Theory]
    [InlineData("H264", "H.264")]
    [InlineData("hevc", "HEVC")]
    [InlineData("AAC", "AAC")]
    [InlineData("MP3", "MP3")]
    [InlineData("PCM", "PCM")]
    [InlineData("FLAC", "FLAC")]
    [InlineData("WMV3", "WMV")]
    [InlineData("zzzz", "ZZZZ")]
    [InlineData(null, "")]
    public void CodecNames(string? subtype, string name) => Assert.Equal(name, PreviewMediaFormat.CodecName(subtype));

    [Fact]
    public void CodecsAreListedOnceInTrackOrder()
    {
        Assert.Equal("H.264, AAC", PreviewMediaFormat.Codecs(["H.264", "AAC", "AAC", ""]));
        Assert.Null(PreviewMediaFormat.Codecs([]));
        Assert.Null(PreviewMediaFormat.Codecs([""]));
    }

    [Fact]
    public void TagsAreTrimmedAndBlankOnesAreNone()
    {
        Assert.Equal("Song", PreviewMediaRules.Clean("  Song \n"));
        Assert.Null(PreviewMediaRules.Clean("   "));
        Assert.Null(PreviewMediaRules.Clean(null));
    }

    [Fact]
    public void TestModeIsAlwaysSilent()
    {
        Assert.True(PreviewMediaRules.IsSilent(true));
        Assert.False(PreviewMediaRules.IsSilent(false));
    }
}
