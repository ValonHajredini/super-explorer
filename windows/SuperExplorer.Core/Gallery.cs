namespace SuperExplorer.Core;

/// <summary>
/// The numbers of the gallery view (the Mac's V3): a big preview of the selected item over a strip of thumbnails. Pure, so the
/// rules the view lays out by — how big a picture is drawn, how many pixels are decoded for it, where the strip scrolls to centre
/// an item — are tested without a window. Sizes are device-independent pixels unless a name says pixels.
/// </summary>
public static class GalleryLayout
{
    // MARK: the strip

    /// <summary>The thumbnail's side in a strip tile: a bucket the icon view fills too (<see cref="ThumbnailSizing"/>).</summary>
    public const double ThumbnailSide = 64;
    /// <summary>Room between a thumbnail and the edge of its tile: the selection ring is drawn there.</summary>
    public const double TilePadding = 5;
    /// <summary>One strip tile is a square of this side.</summary>
    public const double ItemSide = ThumbnailSide + 2 * TilePadding;
    /// <summary>Space between two tiles.</summary>
    public const double ItemSpacing = 4;
    /// <summary>Space above and below the tiles inside the strip.</summary>
    public const double StripPadding = 8;
    /// <summary>The strip's height.</summary>
    public const double StripHeight = ItemSide + 2 * StripPadding;

    /// <summary>How far the first and the last tile are pushed in so that any tile can sit in the middle of a strip <paramref name="viewport"/> wide.</summary>
    public static double CenteringInset(double viewport, double itemWidth = ItemSide) =>
        Math.Max(0, Math.Floor((viewport - itemWidth) / 2));

    /// <summary>The width of <paramref name="count"/> tiles with <paramref name="inset"/> at both ends.</summary>
    public static double ContentWidth(int count, double inset, double itemWidth = ItemSide, double spacing = ItemSpacing) =>
        count <= 0 ? 2 * inset : 2 * inset + count * itemWidth + (count - 1) * spacing;

    /// <summary>The horizontal scroll offset that puts tile <paramref name="index"/> in the middle of the strip (clamped to what can be scrolled).</summary>
    public static double CenteredOffset(int index, int count, double viewport, double itemWidth = ItemSide, double spacing = ItemSpacing)
    {
        var inset = CenteringInset(viewport, itemWidth);
        var content = ContentWidth(count, inset, itemWidth, spacing);
        var middle = inset + index * (itemWidth + spacing) + itemWidth / 2;
        return Math.Min(Math.Max(0, Math.Round(middle - viewport / 2, MidpointRounding.AwayFromZero)), Math.Max(0, content - viewport));
    }

    /// <summary>The tile a Left (-1) or Right (+1) step lands on, or <paramref name="index"/> itself at either end.</summary>
    public static int Step(int index, int delta, int count) => count <= 0 ? -1 : Math.Clamp(index + delta, 0, count - 1);

    // MARK: the big preview

    /// <summary>A picture is never drawn larger than one point per pixel: a 48 × 32 px icon stays small instead of becoming a blur.</summary>
    public const double MaxPointsPerPixel = 1;

    /// <summary>
    /// The size a picture of <paramref name="pixels"/> takes inside <paramref name="box"/>: its own proportions, as large as fits.
    /// <paramref name="maxPointsPerPixel"/> limits how far a small picture is blown up (infinity for a rendering that does not depend
    /// on resolution: a document page).
    /// </summary>
    public static (double Width, double Height) Fit((double Width, double Height) pixels, (double Width, double Height) box,
        double maxPointsPerPixel = MaxPointsPerPixel)
    {
        if (pixels.Width <= 0 || pixels.Height <= 0 || box.Width <= 0 || box.Height <= 0) return (0, 0);
        var factor = Math.Min(Math.Min(box.Width / pixels.Width, box.Height / pixels.Height), maxPointsPerPixel);
        return (Math.Round(pixels.Width * factor, MidpointRounding.AwayFromZero), Math.Round(pixels.Height * factor, MidpointRounding.AwayFromZero));
    }

    /// <summary>Pixel sizes are requested in steps, so a window dragged a little wider decodes the picture again only when a step is crossed.</summary>
    public const int PixelStep = 256;
    /// <summary>No decoded preview is larger than this on its longer side (a 3072 × 3072 bitmap is 36 MB).</summary>
    public const int MaxDecodedPixels = 3072;

    /// <summary>
    /// A picture with more pixels than this is never opened in this process: the shell draws it (the same limit as the preview pane's
    /// image renderer, <see cref="ImageDecodePlan.ShellOnlyPixels"/>; the Mac's is 120 megapixels).
    /// </summary>
    public const double MaxInProcessPixelCount = ImageDecodePlan.ShellOnlyPixels;

    public static bool DecodesInProcess((double Width, double Height) natural) => natural.Width * natural.Height <= MaxInProcessPixelCount;

    /// <summary>
    /// The longer side, in pixels, a picture of <paramref name="natural"/> pixels is decoded at to be drawn in <paramref name="box"/>
    /// points on a screen of <paramref name="scale"/>: just enough for the size it is drawn at, rounded up to a step, never more than
    /// the picture has.
    /// </summary>
    public static int DecodePixels((double Width, double Height) natural, (double Width, double Height) box, double scale)
    {
        var longest = Math.Max(natural.Width, natural.Height);
        if (longest <= 0 || box.Width <= 0 || box.Height <= 0 || scale <= 0) return PixelStep;
        var drawn = Fit(natural, (box.Width * scale, box.Height * scale), double.PositiveInfinity);
        var needed = Math.Max(drawn.Width, drawn.Height);
        var stepped = (int)Math.Ceiling(needed / PixelStep) * PixelStep;
        return Math.Min(Math.Max(PixelStep, stepped), Math.Min(MaxDecodedPixels, (int)Math.Ceiling(longest)));
    }

    /// <summary>The square (device-independent pixels) the shell is asked to draw a document in, for a preview area of <paramref name="box"/>: the longer side in steps of 128, 256 to 1024.</summary>
    public static int ThumbnailPoints((double Width, double Height) box)
    {
        var longest = Math.Max(box.Width, box.Height);
        if (longest <= 0) return 256;
        var stepped = Math.Ceiling(longest / 128) * 128;
        return (int)Math.Min(Math.Max(256, stepped), 1024);
    }

    /// <summary>The tiles beside <paramref name="index"/> worth decoding in the background once the one looked at is on screen: the one the next Right step lands on first, then the previous one.</summary>
    public static IReadOnlyList<int> Neighbours(int index, int count) =>
        new[] { index + 1, index - 1 }.Where(i => i >= 0 && i < count).ToList();
}

/// <summary>Which item the big preview shows.</summary>
public static class GalleryFocus
{
    /// <summary>
    /// The preview item of a selection: the one the user last clicked or stepped to (the pane's anchor) while it is still selected,
    /// else the last selected one; null with nothing selected.
    /// </summary>
    public static string? PreviewItem(IReadOnlyList<string> selection, string? anchor)
    {
        if (anchor != null && selection.Contains(anchor, PathUtil.Comparer)) return anchor;
        return selection.Count == 0 ? null : selection[^1];
    }

    /// <summary>
    /// What to select when the folder is entered with nothing selected (the gallery always has an item selected): the first one.
    /// Null when something is selected already — a path the listing does not have yet counts, the listing is on its way — or there is
    /// nothing to select.
    /// </summary>
    public static string? InitialSelection(IReadOnlyList<string> selection, IReadOnlyList<string> entries) =>
        selection.Count == 0 && entries.Count > 0 ? entries[0] : null;

    /// <summary>The item to select when the one on show disappeared: the one that now sits where it was, or the last one. Null for an empty folder.</summary>
    public static string? Replacement(int removedIndex, IReadOnlyList<string> entries) =>
        entries.Count == 0 ? null : entries[Math.Min(Math.Max(0, removedIndex), entries.Count - 1)];
}

/// <summary>The line under the preview's name.</summary>
public static class GalleryCaption
{
    /// <summary>"PNG File · 184 KB", "File folder · 12 items" ("File folder" until the count is known); a shortcut or other non-file says its type only.</summary>
    public static string Detail(string kind, bool isFolder, long? size, int? itemCount)
    {
        if (isFolder) return itemCount is { } n ? $"{kind} · {Formatting.ItemCount(n)}" : kind;
        return size is { } bytes ? $"{kind} · {Formatting.FormatSize(bytes)}" : kind;
    }
}
