using System.Globalization;

namespace SuperExplorer.Core.Tests;

public class FormattingTests
{
    private static readonly CultureInfo US = CultureInfo.GetCultureInfo("en-US");
    private static readonly CultureInfo GB = CultureInfo.GetCultureInfo("en-GB");
    private static readonly CultureInfo DE = CultureInfo.GetCultureInfo("de-DE");

    [Fact]
    public void SizesAreWholeKilobytesRoundedUpLikeExplorersColumn()
    {
        Assert.Equal("0 KB", Formatting.FormatSize(0, US));
        Assert.Equal("1 KB", Formatting.FormatSize(1, US));
        Assert.Equal("1 KB", Formatting.FormatSize(1024, US));
        Assert.Equal("2 KB", Formatting.FormatSize(1025, US));
        Assert.Equal("180 KB", Formatting.FormatSize(184_000, US));
        Assert.Equal("3,125,000 KB", Formatting.FormatSize(3_200_000_000, US));
        Assert.Equal("", Formatting.FormatSize(-1, US));
        // the digit grouping is the region's
        Assert.Equal("3.125.000 KB", Formatting.FormatSize(3_200_000_000, DE));
    }

    [Fact]
    public void DatesAreTheRegionsShortDateAndTime()
    {
        var when = new DateTime(2026, 12, 14, 16, 2, 0);
        Assert.Equal("12/14/2026 4:02 PM", Formatting.FormatDate(when, US).Replace('\u202F', ' '));
        Assert.Equal("14/12/2026 16:02", Formatting.FormatDate(when, GB));
        Assert.Equal("14.12.2026 16:02", Formatting.FormatDate(when, DE));
    }

    [Fact]
    public void TheDateCellIsInTheUsersTimeZoneAndEmptyWhenUnknown()
    {
        var entry = new FileEntry { Path = @"C:\t\a.txt", Name = "a.txt", Modified = new DateTime(2026, 12, 14, 23, 30, 0, DateTimeKind.Utc) };
        var plusTwo = TimeZoneInfo.CreateCustomTimeZone("t+2", TimeSpan.FromHours(2), "t+2", "t+2");
        Assert.Equal("15/12/2026 01:30", Formatting.DateText(entry, GB, plusTwo));
        Assert.Equal("14/12/2026 23:30", Formatting.DateText(entry, GB, TimeZoneInfo.Utc));
        Assert.Equal("", Formatting.DateText(new FileEntry { Path = @"C:\t\b", Name = "b" }, GB, TimeZoneInfo.Utc));
    }

    [Fact]
    public void ItemAndSelectionCounts()
    {
        Assert.Equal("0 items", Formatting.ItemCount(0, US));
        Assert.Equal("1 item", Formatting.ItemCount(1, US));
        Assert.Equal("7 items", Formatting.ItemCount(7, US));
        Assert.Equal("1,234 items", Formatting.ItemCount(1234, US));
        Assert.Equal("1 item selected", Formatting.SelectedCount(1, US));
        Assert.Equal("3 items selected", Formatting.SelectedCount(3, US));
    }

    [Fact]
    public void TheSizeCellIsEmptyForAFolder()
    {
        var folder = new FileEntry { Path = @"C:\t\Alpha", Name = "Alpha", IsDirectory = true };
        var file = new FileEntry { Path = @"C:\t\a.pdf", Name = "a.pdf", Size = 184_000 };
        var unknown = new FileEntry { Path = @"C:\t\b.pdf", Name = "b.pdf" };
        Assert.Equal("", Formatting.SizeText(folder, US));
        Assert.Equal("180 KB", Formatting.SizeText(file, US));
        Assert.Equal("", Formatting.SizeText(unknown, US));
    }
}
