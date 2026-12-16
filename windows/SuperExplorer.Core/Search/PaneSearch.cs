namespace SuperExplorer.Core;

/// <summary>
/// A pane's search (<see cref="PaneState.Search"/>): non-null = the pane shows results instead of its folder. The pane keeps
/// the search's text and scope; the results themselves are the app's (they stream in). Ending a search keeps what was selected
/// in the folder, or brings back what was selected before the search began.
/// </summary>
public sealed partial class PaneState
{
    private IReadOnlyList<string> selectionBeforeSearch = [];
    private string? anchorBeforeSearch;

    /// <summary>What the pane is searching for; null = it shows its folder.</summary>
    public SearchSpec? Search { get; private set; }

    public bool IsSearching => Search != null;

    /// <summary>Starts, changes or (blank text) ends the search. Answers whether anything changed.</summary>
    public bool SetSearch(SearchSpec? spec)
    {
        if (spec == null || string.IsNullOrWhiteSpace(spec.Text)) return CloseSearch();
        if (Equals(Search, spec)) return false;
        if (!HasOverlay)
        {
            selectionBeforeSearch = Selection;
            anchorBeforeSearch = Anchor;
        }
        TaggedFiles = null; // one overlay at a time: a search takes a tag's list's place (w_40)
        Search = spec;
        return true;
    }

    /// <summary>The selected items that sit directly in the pane's folder (a search's deeper hits do not count).</summary>
    public IReadOnlyList<string> FolderSelection() =>
        Selection.Where(p => PathUtil.Same(PathUtil.Parent(p), Path)).ToList();

    /// <summary>
    /// Ends the search: hits that are directly in the folder stay selected; if there are none, the selection from before the
    /// search comes back. False when there was no search.
    /// </summary>
    public bool CloseSearch()
    {
        if (Search == null) return false;
        Search = null;
        var kept = FolderSelection();
        if (kept.Count > 0)
        {
            Selection = kept;
            Anchor = Anchor != null && kept.Contains(Anchor, PathUtil.Comparer) ? Anchor : kept[^1];
        }
        else
        {
            Selection = selectionBeforeSearch;
            Anchor = anchorBeforeSearch;
        }
        selectionBeforeSearch = [];
        anchorBeforeSearch = null;
        return true;
    }
}
