using System.Globalization;

namespace SuperExplorer.Core;

/// <summary>
/// Size, date and count wording shared by every view, written the way Explorer's details list writes them. Digits, separators and
/// the date and clock formats come from the user's region (the culture handed in; the current one by default).
/// </summary>
public static class Formatting
{
    /// <summary>What the Size column shows for a folder: nothing, as in Explorer.</summary>
    public const string FolderSizePlaceholder = "";

    /// <summary>
    /// Explorer's Size column: whole kilobytes of 1,024 bytes, rounded UP, with the region's digit grouping — "1 KB" for one byte,
    /// "180 KB", "3,125,000 KB"; "0 KB" for an empty file. Nothing for a negative value.
    /// </summary>
    public static string FormatSize(long bytes, CultureInfo? culture = null)
    {
        if (bytes < 0) return FolderSizePlaceholder;
        var kilobytes = bytes / 1024 + (bytes % 1024 == 0 ? 0 : 1);
        return kilobytes.ToString("N0", culture ?? CultureInfo.CurrentCulture) + " KB";
    }

    /// <summary>Explorer's Date modified: the region's short date and short time ("14/12/2026 16:02", "12/14/2026 4:02 PM").</summary>
    public static string FormatDate(DateTime local, CultureInfo? culture = null) =>
        local.ToString("g", culture ?? CultureInfo.CurrentCulture);

    /// <summary>The Size cell: empty for a folder, the size for a file.</summary>
    public static string SizeText(FileEntry entry, CultureInfo? culture = null) =>
        entry.IsDirectory || entry.Size is null ? FolderSizePlaceholder : FormatSize(entry.Size.Value, culture);

    /// <summary>The Date modified cell, in <paramref name="zone"/> (the user's by default); "" when the system did not say.</summary>
    public static string DateText(FileEntry entry, CultureInfo? culture = null, TimeZoneInfo? zone = null)
    {
        if (entry.Modified is not { } utc) return "";
        var local = TimeZoneInfo.ConvertTimeFromUtc(DateTime.SpecifyKind(utc, DateTimeKind.Utc), zone ?? TimeZoneInfo.Local);
        return FormatDate(local, culture);
    }

    /// <summary>"0 items" · "1 item" · "1,234 items" — the status bar.</summary>
    public static string ItemCount(int count, CultureInfo? culture = null) =>
        count == 1 ? "1 item" : count.ToString("N0", culture ?? CultureInfo.CurrentCulture) + " items";

    /// <summary>"1 item selected" · "3 items selected" (Explorer's words).</summary>
    public static string SelectedCount(int count, CultureInfo? culture = null) => ItemCount(count, culture) + " selected";
}
