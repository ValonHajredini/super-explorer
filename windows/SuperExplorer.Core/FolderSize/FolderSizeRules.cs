using System.Globalization;

namespace SuperExplorer.Core;

/// <summary>What the Size column, the disk card and the status bar say about one folder.</summary>
public static class FolderSizeText
{
    public const string Calculating = "Calculating…";

    /// <summary>
    /// The Size cell of a folder row while View ▸ Show folder sizes is on: "Calculating…" until the walk has an answer, then the size;
    /// nothing for a folder nobody may open.
    /// </summary>
    public static string ListCell(FolderSizeResult? result, CultureInfo? culture = null)
    {
        if (result == null) return Calculating;
        return result.IsUnreadable ? Formatting.FolderSizePlaceholder : DiskUsage.Size(result.Bytes, culture);
    }

    /// <summary>"Calculating…" with what the walk has found so far ("Calculating… 1.2 GB"), as the disk card shows it.</summary>
    public static string CalculatingSoFar(long? bytes, CultureInfo? culture = null) =>
        bytes is > 0 ? $"{Calculating} {DiskUsage.Size(bytes.Value, culture)}" : Calculating;

    /// <summary>The tooltip of a measured size: how many items it counts and whether some folders could not be read.</summary>
    public static string Detail(FolderSizeResult result, CultureInfo? culture = null)
    {
        var count = $"{result.Totals.Items.ToString("N0", culture ?? CultureInfo.CurrentCulture)} items in all subfolders";
        return result.Totals.IsPartial ? count + " · some folders couldn’t be read" : count;
    }
}

public static class FolderSizePolicy
{
    /// <summary>At most this many selected folders are measured on the selection's behalf.</summary>
    public const int SelectionLimit = 200;

    /// <summary>
    /// A drive's root is too big to measure on its own initiative (minutes of disk work, rarely wanted): the card says "—" and offers
    /// "Calculate", the status bar leaves the folder out of its total. <paramref name="mounts"/> are the roots of the drives (a fixture
    /// folder that stands for a drive in a test is one too).
    /// </summary>
    public static bool IsManualOnly(string folder, IEnumerable<string> mounts)
    {
        var path = PathUtil.Normalize(folder);
        if (PathUtil.IsRoot(path)) return true;
        return mounts.Any(m => PathUtil.Comparer.Equals(PathUtil.Normalize(m), path));
    }

    /// <summary>The folder the disk card names.</summary>
    public enum TargetKind { Selected, Current }

    public readonly record struct Target(string Path, TargetKind Kind);

    /// <summary>The folder the pane has selected when exactly one is selected, else the pane's own folder.</summary>
    public static Target TargetOf(string paneFolder, FileEntry? selectedEntry) =>
        selectedEntry is { } entry && entry.HasMeasurableSize ? new Target(entry.Path, TargetKind.Selected) : new Target(paneFolder, TargetKind.Current);

    /// <summary>The folders a window wants measured for its selection: the card's target first, then the selected folders (the first <see cref="SelectionLimit"/>). Drive roots are left out.</summary>
    public static List<string> SelectionDemand(string target, IEnumerable<string> selectedFolders, IReadOnlyCollection<string> mounts)
    {
        var seen = new HashSet<string>(PathUtil.Comparer);
        var list = new List<string>();
        foreach (var path in new[] { target }.Concat(selectedFolders.Take(SelectionLimit)))
            if (seen.Add(path) && !IsManualOnly(path, mounts)) list.Add(path);
        return list;
    }

    /// <summary>While a list is sorted by Size and answers keep coming, it re-sorts at most this often: the rows move in steps, not once per folder.</summary>
    public static double SortInterval(int count) => Math.Min(4.0, Math.Max(0.4, count / 40_000.0));
}

/// <summary>The disk card's usage bar with the folder called out: the "used" part and, as the tail of it, a highlighted part for the folder.</summary>
public static class DiskBar
{
    /// <summary>Below this share of the drive the folder is not drawn.</summary>
    public const double TooSmallFraction = 0.0005;
    /// <summary>A drawn folder is never thinner than this share of the bar. It is widened out of the used space, never added to it.</summary>
    public const double MinimumVisibleFraction = 0.012;

    public readonly record struct Segments(double Used, double Highlight, bool HighlightTooSmall)
    {
        /// <summary>Everything used, the folder included (0…1).</summary>
        public double UsedTotal => Used + Highlight;
    }

    public static Segments Compute(long total, long used, long? highlight)
    {
        if (total <= 0) return new Segments(0, 0, false);
        var usedFraction = (double)Math.Min(Math.Max(used, 0), total) / total;
        if (highlight is not { } folder) return new Segments(usedFraction, 0, false);
        var share = (double)Math.Min(Math.Max(folder, 0), Math.Min(Math.Max(used, 0), total)) / total;
        if (share < TooSmallFraction) return new Segments(usedFraction, 0, true);
        var slice = Math.Min(Math.Max(share, MinimumVisibleFraction), usedFraction);
        return new Segments(usedFraction - slice, slice, false);
    }

    /// <summary>The line under the folder row.</summary>
    public static string Legend(string name, bool tooSmall) =>
        tooSmall ? "Too small to show in the bar" : $"Highlighted in the bar = {name}";

    /// <summary>"Selected folder" / "This folder": what the card calls the folder it shows.</summary>
    public static string Kicker(FolderSizePolicy.TargetKind kind) => kind == FolderSizePolicy.TargetKind.Selected ? "Selected folder" : "This folder";
}
