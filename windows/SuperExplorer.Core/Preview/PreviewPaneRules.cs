using System.Text.Json;
using System.Text.Json.Serialization;

namespace SuperExplorer.Core;

/// <summary>
/// What the preview pane remembers between launches (<c>settings\preview.json</c>). Unlike the Mac the pane starts hidden: Explorer's
/// preview pane is off until Alt+P, and every other view of the window keeps the room it has had.
/// </summary>
public sealed record PreviewSettings(
    [property: JsonPropertyName("visible")] bool Visible = false,
    [property: JsonPropertyName("width")] double? Width = null)
{
    public static PreviewSettings FromJson(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return new PreviewSettings();
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return new PreviewSettings();
            var visible = root.TryGetProperty("visible", out var v) && v.ValueKind is JsonValueKind.True or JsonValueKind.False && v.GetBoolean();
            double? width = root.TryGetProperty("width", out var w) && w.ValueKind == JsonValueKind.Number && w.TryGetDouble(out var d)
                && double.IsFinite(d) ? d : null;
            return new PreviewSettings(visible, width);
        }
        catch (JsonException) { return new PreviewSettings(); }
    }

    public string ToJson() => JsonSerializer.Serialize(this);
}

/// <summary>
/// The preview pane has ONE width: what is selected never changes it, so a list never reflows under the pointer between the two
/// clicks of a double-click. Only the window and the user's own drag move it. Device-independent pixels.
/// </summary>
public static class PreviewWidth
{
    public const double Standard = 300;
    /// <summary>The default in a narrow window or with four panes, so the panes stay usable.</summary>
    public const double Compact = 260;
    public const double Minimum = 240;
    public const double Maximum = 640;
    public const double NarrowWindow = 1100;
    /// <summary>What one column of the file view needs (the Mac's <c>Metrics.contentMinWidth</c>).</summary>
    public const double ContentMinimum = 320;
    public const double RoomHysteresis = 24;
    /// <summary>A drag of the edge this far past the minimum closes the pane.</summary>
    public const double CloseDrag = 40;

    /// <summary>The room the pane needs beside the file area: the area's own minimum plus the pane at its narrowest.</summary>
    public static double RoomNeeded(double contentMinimum) => contentMinimum + Minimum;

    /// <summary>
    /// Does an area this wide have room for the pane? A pane that stepped aside only comes back with <see cref="RoomHysteresis"/> to
    /// spare, so it does not flicker while a window edge is dragged across the line.
    /// </summary>
    public static bool HasRoom(double areaWidth, double needed, bool paneIsOut) =>
        paneIsOut ? areaWidth >= needed + RoomHysteresis : areaWidth >= needed;

    public static double DefaultWidth(double areaWidth, int paneCount = 1) =>
        areaWidth < NarrowWindow || paneCount >= 4 ? Compact : Standard;

    /// <summary>A saved or dragged width brought into its range; <paramref name="available"/> is the most the window leaves the pane.</summary>
    public static double Clamp(double width, double available = Maximum)
    {
        var upper = Math.Max(Minimum, Math.Min(Maximum, available));
        return Math.Round(Math.Min(upper, Math.Max(Minimum, double.IsFinite(width) ? width : Standard)));
    }

    /// <summary>What the pane measures right now: the user's width if there is one, else the default for this window.</summary>
    public static double Resolved(double? saved, double areaWidth, int paneCount = 1, double available = Maximum) =>
        Clamp(saved ?? DefaultWidth(areaWidth, paneCount), available);
}

/// <summary>Is the pane on screen?</summary>
public static class PreviewPaneRules
{
    /// <summary>
    /// The user's wish, unless the active pane shows a view that previews the selection itself (the column view) — and that is not
    /// covered by an override (search results), which is a list again. The wish is kept for the other views.
    /// </summary>
    public static bool IsShown(bool userWants, bool viewHidesPreview, bool overridden, bool windowHasRoom = true) =>
        userWants && windowHasRoom && (overridden || !viewHidesPreview);
}

/// <summary>Which preview renderer wins.</summary>
public static class PreviewMatch
{
    /// <summary>The index of the highest score above zero, the earlier one on a tie (contributions are sorted by order). Null = nobody claims it.</summary>
    public static int? Best(IReadOnlyList<int> scores)
    {
        int? best = null;
        var bestScore = 0;
        for (var i = 0; i < scores.Count; i++)
            if (scores[i] > bestScore) { best = i; bestScore = scores[i]; }
        return best;
    }
}

/// <summary>How long the pane keeps a renderer (the rule every preview renderer lives by).</summary>
public static class PreviewRendererLifetime
{
    public enum Step
    {
        /// <summary>Nothing about the file changed: the renderer stays as it is and is not asked anything.</summary>
        Keep,
        /// <summary>The same file, changed on disk: ask the renderer to refresh in place; one that cannot is replaced.</summary>
        Refresh,
        /// <summary>Another file, or another renderer wins now: a fresh one.</summary>
        Replace,
    }

    public static Step Decide(bool sameRendererAndFile, FileEntry? shown, FileEntry now) =>
        !sameRendererAndFile || shown == null ? Step.Replace : ChangedOnDisk(shown, now) ? Step.Refresh : Step.Keep;

    /// <summary>A new size or modification date (not the access time, which reading the file for its preview may move).</summary>
    public static bool ChangedOnDisk(FileEntry a, FileEntry b) => a.Size != b.Size || a.Modified != b.Modified;
}

/// <summary>What the pane shows for a selection.</summary>
public enum PreviewTargetKind { Folder, Single, Multiple }

public static class PreviewTarget
{
    /// <summary>Nothing selected = the folder the pane is in; one item = that item; more = a count and a total.</summary>
    public static PreviewTargetKind For(int selected) => selected switch { 0 => PreviewTargetKind.Folder, 1 => PreviewTargetKind.Single, _ => PreviewTargetKind.Multiple };
}

/// <summary>Which files the image renderer draws (by extension; the shell's own types are not asked on the UI thread).</summary>
public static class PreviewKinds
{
    public static readonly IReadOnlySet<string> ImageExtensions = new HashSet<string>
    {
        "png", "jpg", "jpeg", "jfif", "gif", "webp", "bmp", "ico", "heic", "heif", "tif", "tiff", "avif", "dib",
    };

    public static bool IsImage(string extension) => ImageExtensions.Contains(extension.TrimStart('.').ToLowerInvariant());
}

/// <summary>The words of the cards.</summary>
public static class PreviewText
{
    /// <summary>"Report.pdf" under a title: "PDF File · 184 KB", "File folder · 3 items" (just the kind while the count is unknown).</summary>
    public static string Subtitle(string kind, bool isFolder, long? size, int? itemCount) =>
        isFolder ? itemCount is { } n ? $"{kind} · {Formatting.ItemCount(n)}" : kind
        : size is { } bytes ? $"{kind} · {Formatting.FormatSize(bytes)}" : kind;

    /// <summary>Several items: "3 items" and their total size ("folder sizes not included" when a folder is among them).</summary>
    public static (string Title, string Subtitle) Multiple(int count, long filesSize, bool hasFolders)
    {
        var size = Formatting.FormatSize(filesSize);
        return (Formatting.ItemCount(count), hasFolders ? $"{size} · folder sizes not included" : size);
    }
}

/// <summary>The total of a selection of several: one pass, so a big selection (Ctrl+A in a folder of 100,000) is summed off the UI thread.</summary>
public readonly record struct PreviewSelectionSize(long FilesSize, bool HasFolders)
{
    /// <summary>Up to this many entries are summed on the UI thread, at once.</summary>
    public const int InlineLimit = 2_000;

    public static PreviewSelectionSize Of(IEnumerable<FileEntry> entries)
    {
        long size = 0;
        var folders = false;
        foreach (var entry in entries)
        {
            if (entry.IsDirectory) folders = true;
            else size += entry.Size ?? 0;
        }
        return new PreviewSelectionSize(size, folders);
    }
}

/// <summary>One row of the info list, from one feature. Two rows with the same label collapse to the highest priority that has a value.</summary>
public sealed record InfoRowCandidate<TValue>(string Label, int Order, int Priority, TValue? Value) where TValue : class;

public static class InfoRowMerge
{
    /// <summary>One row per label (the highest priority with a value wins; the first of equals), ordered by the winner's order.</summary>
    public static IReadOnlyList<(string Label, TValue Value)> Merge<TValue>(IReadOnlyList<InfoRowCandidate<TValue>> candidates) where TValue : class
    {
        var winners = new List<(int Index, InfoRowCandidate<TValue> Candidate)>();
        for (var i = 0; i < candidates.Count; i++)
        {
            var candidate = candidates[i];
            if (candidate.Value == null) continue;
            var existing = winners.FindIndex(w => w.Candidate.Label == candidate.Label);
            if (existing < 0) winners.Add((i, candidate));
            else if (candidate.Priority > winners[existing].Candidate.Priority) winners[existing] = (i, candidate);
        }
        return winners
            .OrderBy(w => w.Candidate.Order).ThenBy(w => w.Index)
            .Select(w => (w.Candidate.Label, w.Candidate.Value!))
            .ToList();
    }
}
