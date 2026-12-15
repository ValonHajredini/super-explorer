using System.Globalization;

namespace SuperExplorer.Core;

/// <summary>
/// The status bar's wording, long and short (the short forms are what a narrow window shows, <see cref="StatusFit"/> decides
/// when). Sizes are written as Explorer's status bar and drive captions write them (<see cref="DiskUsage.Size"/>).
/// </summary>
public static class StatusText
{
    /// <summary>"7 items" · "7 items, 3 groups"; the groups part (w_24) is the long wording's.</summary>
    public static string Items(int count, int groups = 0, bool shortForm = false, CultureInfo? culture = null)
    {
        var items = Formatting.ItemCount(count, culture);
        if (groups <= 0 || shortForm) return items;
        return items + ", " + (groups == 1 ? "1 group" : groups.ToString("N0", culture ?? CultureInfo.CurrentCulture) + " groups");
    }

    /// <summary>"3 selected" · short "3 sel."</summary>
    public static string Selected(int count, bool shortForm = false, CultureInfo? culture = null) =>
        count.ToString("N0", culture ?? CultureInfo.CurrentCulture) + (shortForm ? " sel." : " selected");

    /// <summary>
    /// The selection's size in brackets — "(3.2 GB)", "(—)" for folders nobody has measured — or null when there is nothing to say
    /// (nothing is selected, or the sizes are still being added up).
    /// </summary>
    public static string? SelectionSizeText(SelectionSummary? summary, CultureInfo? culture = null)
    {
        if (summary == null || summary.Files + summary.Folders == 0) return null;
        return summary.HasKnownSize ? "(" + Size(summary.TotalBytes, culture) + ")" : "(—)";
    }

    /// <summary>What Narrator says for the size: "3.2 GB", or why there is none.</summary>
    public static string? SelectionSizeSpoken(SelectionSummary? summary, CultureInfo? culture = null)
    {
        if (summary == null || summary.Files + summary.Folders == 0) return null;
        if (!summary.HasKnownSize) return "Folder sizes are not counted";
        var size = Size(summary.TotalBytes, culture);
        return summary.IsComplete ? size : size + ", folders are not counted";
    }

    /// <summary>"Data (D:) · 182 GB free", short "182 GB free". Null without a size.</summary>
    public static string? Volume(string name, long? free, long? total, bool shortForm = false, CultureInfo? culture = null)
    {
        if (free is not { } available || total is not { } size || size <= 0) return null;
        var text = DiskUsage.Size(Math.Clamp(available, 0, size), culture) + " free";
        return shortForm ? text : name + " · " + text;
    }

    private static string Size(long bytes, CultureInfo? culture) => bytes == 1 ? "1 byte" : DiskUsage.Size(bytes, culture);
}
