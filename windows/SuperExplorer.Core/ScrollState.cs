namespace SuperExplorer.Core;

/// <summary>
/// Where a view was scrolled to, kept by entry rather than by pixel so it still means something when rows came or went: the entry
/// at the top and how far it was scrolled past, with the plain offset as the fallback when that entry is gone. A view ignores a
/// state of another <see cref="ViewMode"/>.
/// </summary>
public sealed record ScrollState(string ViewMode, string? TopPath, double Delta, double Offset);

/// <summary>
/// A pane view that scrolls implements this so navigation can bring a folder back where it was left: ask
/// <see cref="SaveScrollState"/> just before the pane leaves the folder, hand the answer back to <see cref="RestoreScrollState"/>
/// right after going back to it (the rows may still be on their way: the view applies it when they are in).
/// </summary>
public interface IScrollStateful
{
    ScrollState? SaveScrollState();
    void RestoreScrollState(ScrollState state);
}
