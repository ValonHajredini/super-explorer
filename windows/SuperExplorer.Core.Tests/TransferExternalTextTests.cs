using System.Globalization;
using SuperExplorer.Core;
using Xunit;

namespace SuperExplorer.Core.Tests;

/// <summary>The words and the ring's number of a row that is not a copy on this disk (Super Drop's transfers).</summary>
public sealed class TransferExternalTextTests
{
    private static readonly CultureInfo En = CultureInfo.GetCultureInfo("en-US");

    [Fact]
    public void ASpeedIsASizePerSecond() => Assert.Equal("12.0 MB/s", TransferText.Speed(12 * 1024 * 1024, En));

    [Fact]
    public void TheLineHasSizeSpeedAndTimeLeft() =>
        Assert.Equal("1.20 GB of 4.80 GB — 12.0 MB/s — about 2 min left",
            TransferText.ProgressLine(1_288_490_189, 5_153_960_755, 12 * 1024 * 1024, "about 2 min left", En));

    [Fact]
    public void AMissingPartIsLeftOut()
    {
        Assert.Equal("1.00 MB of 2.00 MB", TransferText.ProgressLine(1 << 20, 2 << 20, null, null, En));
        Assert.Equal("1.00 MB of 2.00 MB — about 5 sec left", TransferText.ProgressLine(1 << 20, 2 << 20, 0, "about 5 sec left", En));
        Assert.Equal("1.00 MB of 2.00 MB — 1.00 MB/s", TransferText.ProgressLine(1 << 20, 2 << 20, 1 << 20, null, En));
    }

    [Fact]
    public void WithoutATotalOnlyWhatIsDoneIsSaid()
    {
        Assert.Equal("Preparing…", TransferText.ProgressLine(0, null, null, null, En));
        Assert.Equal("3.00 MB — 1.00 MB/s", TransferText.ProgressLine(3 << 20, null, 1 << 20, null, En));
        Assert.Equal("3.00 MB", TransferText.ProgressLine(3 << 20, 0, null, null, En));
        Assert.Equal("3.00 MB", TransferText.ProgressLine(3 << 20, 1 << 20, null, null, En)); // more than was counted: no "of"
    }

    [Fact]
    public void TheRingWeighsBySizeAndIsHonest()
    {
        Assert.Equal(0.25, TransferText.Overall([(0.0, 100), (0.5, 100)]));
        Assert.Equal(0.1, TransferText.Overall([(0.1, 1000)]));
        Assert.Equal(0.5, TransferText.Overall([(0.0, 0), (1.0, 0)])); // unknown sizes weigh one byte each
        Assert.Null(TransferText.Overall([(0.5, 10), (null, 10)])); // one without a percentage: none for all
        Assert.Null(TransferText.Overall([]));
    }
}
