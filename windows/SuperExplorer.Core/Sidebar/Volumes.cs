using System.Globalization;

namespace SuperExplorer.Core;

public enum VolumeKind { Fixed, Removable, Optical, Network }

/// <summary>One drive of "This PC".</summary>
/// <param name="Path">The root (<c>E:\</c>).</param>
/// <param name="Title">What Explorer calls it: label and letter ("USB Stick (E:)").</param>
public sealed record VolumeInfo(string Path, string Title, VolumeKind Kind)
{
    /// <summary>What Explorer offers to eject. A network drive is disconnected, not ejected.</summary>
    public bool CanEject => Kind is VolumeKind.Removable or VolumeKind.Optical;

    /// <summary>Is <paramref name="path"/> this drive's root, or anywhere below it?</summary>
    public bool Contains(string path) => PathUtil.Same(path, Path) || PathUtil.IsInside(path, Path);
}

public static class VolumeList
{
    /// <summary>By drive letter, as This PC.</summary>
    public static IReadOnlyList<VolumeInfo> Sorted(IEnumerable<VolumeInfo> volumes) =>
        volumes.OrderBy(v => v.Path, StringComparer.OrdinalIgnoreCase).ToList();

    /// <summary>The drive a path lives on: the longest matching root.</summary>
    public static VolumeInfo? For(string path, IReadOnlyList<VolumeInfo> volumes) =>
        volumes.Where(v => v.Contains(path)).MaxBy(v => v.Path.Length);
}

public static class DiskUsage
{
    /// <summary>"182 GB free of 476 GB" — the disk card's line. Null without a size.</summary>
    public static string? Caption(long free, long total, CultureInfo? culture = null) =>
        total <= 0 ? null : $"{Size(Math.Max(0, free), culture)} free of {Size(total, culture)}";

    /// <summary>
    /// Explorer's way with a capacity: units of 1,024, three figures, cut rather than rounded ("9.53 GB", "45.2 GB", "182 GB",
    /// "1.81 TB").
    /// </summary>
    public static string Size(long bytes, CultureInfo? culture = null)
    {
        culture ??= CultureInfo.CurrentCulture;
        if (bytes < 1024) return bytes.ToString("N0", culture) + " bytes";
        string[] units = ["KB", "MB", "GB", "TB", "PB"];
        double value = bytes;
        var unit = -1;
        do
        {
            value /= 1024;
            unit++;
        }
        while (value >= 1000 && unit < units.Length - 1);
        var digits = value >= 100 ? 0 : value >= 10 ? 1 : 2;
        var scale = Math.Pow(10, digits);
        return (Math.Floor(value * scale) / scale).ToString("0." + new string('#', digits), culture) + " " + units[unit];
    }

    /// <summary>The used share for the bar, 0 to 1.</summary>
    public static double UsedShare(long free, long total) => total <= 0 ? 0 : Math.Clamp((double)(total - free) / total, 0, 1);
}

/// <summary>What an eject that did not work says.</summary>
public static class EjectFailure
{
    public static (string Title, string Message) For(string volume) =>
        ($"“{volume}” couldn’t be ejected.",
            "One or more programs may be using it. Close them, or their windows on it, and try again.");
}
