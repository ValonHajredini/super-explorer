namespace SuperExplorer.Core;

public enum LoadState { Loading, Loaded, Failed }

/// <summary>
/// What one pane shows: its folder's listing, without the hidden items unless asked for, in the pane's sort. Listing and sorting
/// run off the caller's thread; the result is applied where <see cref="UpdateAsync"/> was called from (the UI thread in the app).
/// A result that was overtaken (another folder, another flag) is dropped. The selection never names a row the pane does not show:
/// it is pruned when a result is applied, not before (a selected path the listing does not have YET is kept until it decides).
/// </summary>
public sealed class PaneEntries(PaneState pane, IDirectoryLister lister, IComparer<string>? names = null)
{
    private DirectoryListing? listing;
    private CancellationTokenSource? listingCancel;
    private Task listingTask = Task.CompletedTask;
    private string? folder;
    private bool showHidden;
    private SortSpec sort;
    private int ticket;

    public IReadOnlyList<FileEntry> Entries { get; private set; } = [];
    public LoadState State { get; private set; } = LoadState.Loading;
    /// <summary>Why the folder cannot be shown; set exactly while <see cref="State"/> is <see cref="LoadState.Failed"/>.</summary>
    public FolderError? Error { get; private set; }

    /// <summary>The entries, the state or the error changed.</summary>
    public event Action? Changed;

    /// <summary>Call after the pane changed: lists a new folder, or re-filters / re-sorts the listing it has.</summary>
    public Task UpdateAsync()
    {
        if (folder == null || !PathUtil.Comparer.Equals(folder, pane.Path)) return ListAsync(keepRows: false);
        if (showHidden == pane.ShowHidden && sort == pane.Sort) return listingTask;
        return listing == null ? listingTask : ShowAsync(listing, ++ticket);
    }

    /// <summary>Lists the folder again; the rows on screen stay until the new ones are here.</summary>
    public Task ReloadAsync() => ListAsync(keepRows: true);

    private Task ListAsync(bool keepRows)
    {
        listingCancel?.Cancel();
        listingCancel = new CancellationTokenSource();
        var mine = ++ticket;
        var target = pane.Path;
        folder = target;
        showHidden = pane.ShowHidden;
        sort = pane.Sort;
        listing = null;
        if (!keepRows || State != LoadState.Loaded)
        {
            Entries = [];
            Error = null;
            State = LoadState.Loading;
            Changed?.Invoke();
        }
        return listingTask = RunAsync(target, mine, listingCancel.Token);
    }

    private async Task RunAsync(string target, int mine, CancellationToken cancel)
    {
        DirectoryListing result;
        try
        {
            result = await lister.ListAsync(target, cancel);
        }
        catch (OperationCanceledException) { return; }
        catch (Exception error) // a lister answers with an error code; anything else must still not end the app
        {
            result = new DirectoryListing(target, [], -1, error.Message);
        }
        if (mine != ticket) return;
        listing = result;
        if (result.Failed)
        {
            Entries = [];
            Error = FolderError.Describe(target, result.ErrorCode, result.SystemMessage);
            State = LoadState.Failed;
            Changed?.Invoke();
            return;
        }
        await ShowAsync(result, mine);
    }

    private async Task ShowAsync(DirectoryListing source, int mine)
    {
        var hidden = showHidden = pane.ShowHidden;
        var by = sort = pane.Sort;
        if (source.Failed) return;
        var rows = await Task.Run(() => EntryPipeline.Display(source.Entries, hidden, by, names));
        if (mine != ticket) return;
        Entries = rows;
        Error = null;
        State = LoadState.Loaded;
        PruneSelection(rows);
        Changed?.Invoke();
    }

    private void PruneSelection(List<FileEntry> rows)
    {
        if (pane.Selection.Count == 0) return;
        // one pass over the rows against the selection, never a set of all the rows: this runs on the UI thread, on every reload
        var selected = new HashSet<string>(pane.Selection, PathUtil.Comparer);
        var shown = new HashSet<string>(PathUtil.Comparer);
        foreach (var row in rows)
            if (selected.Contains(row.Path)) shown.Add(row.Path);
        var kept = pane.Selection.Where(shown.Contains).ToList();
        if (kept.Count == pane.Selection.Count) return;
        pane.SetSelection(kept, pane.Anchor != null && shown.Contains(pane.Anchor) ? pane.Anchor : null);
    }
}
