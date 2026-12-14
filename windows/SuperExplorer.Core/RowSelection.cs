namespace SuperExplorer.Core;

/// <summary>
/// How a rectangle drawn with the mouse combines with what was selected when the button went down — the rules of a Ctrl+click and
/// a Shift+click: nothing held replaces the selection, Ctrl toggles what the rectangle touches, Shift adds it.
/// </summary>
public enum MarqueeMode { Replace, Toggle, Add }

/// <summary>Selection arithmetic the list needs that is independent of any view.</summary>
public static class RowSelection
{
    /// <summary>The selection while a rectangle that touches <paramref name="hits"/> is held down, given the rows selected at the press.</summary>
    public static IndexRanges Merged(IndexRanges basis, IndexRanges hits, MarqueeMode mode) => mode switch
    {
        MarqueeMode.Add => basis.Union(hits),
        MarqueeMode.Toggle => basis.SymmetricExcept(hits),
        _ => hits,
    };

    /// <summary>
    /// The rows a rectangle between two heights touches in a list of uniform rows (<paramref name="rowHeight"/> each, the first row
    /// starting <paramref name="topInset"/> below the top of the list's coordinates). Empty when the rectangle lies outside the rows.
    /// </summary>
    public static IndexRanges Rows(double fromY, double toY, double rowHeight, int rowCount, double topInset = 0)
    {
        if (rowCount <= 0 || rowHeight <= 0) return IndexRanges.Empty;
        var low = Math.Min(fromY, toY) - topInset;
        var high = Math.Max(fromY, toY) - topInset;
        var end = rowCount * rowHeight;
        if (high < 0 || low >= end) return IndexRanges.Empty;
        var first = Math.Max(0, (int)Math.Floor(Math.Max(low, 0) / rowHeight));
        // a rectangle that ends exactly on a row's top edge does not touch that row
        var last = Math.Min(rowCount - 1, (int)Math.Floor(Math.Min(high, end - 0.0001) / rowHeight));
        return first <= last ? IndexRanges.Span(first, last) : IndexRanges.Empty;
    }

    /// <summary>
    /// Where a Shift+click or Shift+arrow range starts after the selection went from <paramref name="old"/> to
    /// <paramref name="now"/>: a single row is its own anchor, a range keeps the anchor it grew from, a row added with Ctrl becomes
    /// the anchor, and an anchor that is no longer selected falls back to the first selected row.
    /// </summary>
    public static int? Anchor(IndexRanges old, IndexRanges now, int? previous, bool extending)
    {
        if (now.IsEmpty) return null;
        var first = now.Ranges[0].First;
        if (now.Ranges.Count == 1 && now.Ranges[0].Length == 1) return first;
        var kept = previous is { } p && now.Contains(p);
        if (extending && kept) return previous;
        var added = now.Except(old);
        if (added.Ranges.Count == 1 && added.Ranges[0].Length == 1) return added.Ranges[0].First; // Ctrl+click added this row
        return kept ? previous : first;
    }
}
