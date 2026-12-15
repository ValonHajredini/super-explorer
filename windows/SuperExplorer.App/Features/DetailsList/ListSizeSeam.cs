using SuperExplorer.Core;

namespace SuperExplorer.App.Features.DetailsList;

/// <summary>
/// What a feature adds to the details list's Size column: a folder's cell (folder sizes, w_27). <see cref="FolderCell"/> answers null
/// for "nothing special" (the cell stays empty, as in Explorer); <see cref="RaiseChanged"/> redraws the cells that are on screen.
/// </summary>
public static class ListSizeSeam
{
    /// <summary>The text of a folder's Size cell, or null for the plain (empty) one. Asked on the UI thread for every cell that is drawn.</summary>
    public static Func<FileEntry, string?>? FolderCell { get; set; }

    /// <summary>The cells' texts may have changed: the rows on screen ask again.</summary>
    public static event Action? CellsChanged;
    public static void RaiseChanged() => CellsChanged?.Invoke();

    /// <summary>The rows a list shows changed place (scrolled, resized, a new listing): what is on screen is asked for again.</summary>
    public static event Action<PaneId>? VisibleRowsChanged;
    internal static void RaiseVisible(PaneId pane) => VisibleRowsChanged?.Invoke(pane);
}
