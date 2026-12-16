namespace SuperExplorer.Core;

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
