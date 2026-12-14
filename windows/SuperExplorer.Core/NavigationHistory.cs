namespace SuperExplorer.Core;

/// <summary>
/// Where a view was scrolled to when a folder was left, so Back / Forward bring it back at that place. Opaque to everyone but the
/// view that wrote it: the anchor is the first row in view, so a listing that grew or shrank does not move what the user saw.
/// </summary>
/// <param name="ViewMode">The view that wrote it ("list"…): an offset only means something to the same view.</param>
/// <param name="Anchor">The entry in the top row.</param>
/// <param name="Offset">How far the top of that row lies below the top of the visible area (≤ 0 while partly scrolled out).</param>
/// <param name="Y">The raw scroll offset, used when the anchor is no longer listed.</param>
public sealed record ScrollState(string ViewMode, string? Anchor, double Offset, double Y);

/// <summary>One line of a Back / Forward menu; <paramref name="Index"/> is what <see cref="PaneState.Go"/> takes.</summary>
public sealed record HistoryItem(int Index, string Path);

public sealed partial class PaneState
{
    /// <summary>A Back / Forward menu lists this many entries at most.</summary>
    public const int HistoryMenuLimit = 20;

    /// <summary>The folders Back would walk through, nearest first.</summary>
    public IReadOnlyList<HistoryItem> BackItems(int limit = HistoryMenuLimit) =>
        Enumerable.Range(0, HistoryIndex).Reverse().Take(limit).Select(i => new HistoryItem(i, history[i])).ToList();

    /// <summary>The folders Forward would walk through, nearest first.</summary>
    public IReadOnlyList<HistoryItem> ForwardItems(int limit = HistoryMenuLimit) =>
        Enumerable.Range(HistoryIndex + 1, history.Count - HistoryIndex - 1).Take(limit).Select(i => new HistoryItem(i, history[i])).ToList();

    /// <summary>What the view reports for the entry about to be left.</summary>
    public void RecordScroll(ScrollState? scroll) => memory[HistoryIndex] = memory[HistoryIndex] with { Scroll = scroll };

    /// <summary>Where the current entry was left; null in a folder walked into afresh.</summary>
    public ScrollState? RememberedScroll => memory[HistoryIndex].Scroll;
}
