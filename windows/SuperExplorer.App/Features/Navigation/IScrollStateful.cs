using SuperExplorer.App.Extensibility;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Navigation;

/// <summary>A pane view that scrolls: it can say where it is, and go back there (Back / Forward).</summary>
public interface IScrollStateful : IPaneView
{
    /// <summary>Where the view is scrolled to; null when there is nothing to say (no rows, not on screen).</summary>
    ScrollState? SaveScrollState();

    /// <summary>Called once the folder's rows are in. A view ignores a state another view mode wrote.</summary>
    void RestoreScrollState(ScrollState state);
}
