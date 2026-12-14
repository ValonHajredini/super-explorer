namespace SuperExplorer.Core;

public enum LoadState { Loading, Loaded, Failed }

/// <summary>
/// What one pane shows: its folder's listing, without the hidden items unless asked for, in the pane's sort, and kept like that
/// while the folder changes on disk. The listing is the <see cref="DirectoryStore"/>'s; sorting runs off the caller's thread and
/// the result is applied where <see cref="UpdateAsync"/> was called from (the UI thread in the app). A result that was overtaken
/// (another folder, another flag) is dropped. The selection never names a row the pane does not show: it is pruned when a fresh
/// listing is applied, never by a remembered one (a selected path the listing does not have YET is kept until it decides).
/// </summary>
public sealed class PaneEntries(PaneState pane, DirectoryStore directories, IComparer<string>? names = null) : IDisposable
{
    private DirectoryStore.Subscription? subscription;
    private DirectoryListing? listing;
    private bool fresh;
    private Task listingTask = Task.CompletedTask;
    private string? folder;
    private bool showHidden;
    private SortSpec sort;
    private int folderTicket;
    private int showTicket;
    private bool closed;

    public IReadOnlyList<FileEntry> Entries { get; private set; } = [];
    public LoadState State { get; private set; } = LoadState.Loading;
    /// <summary>Why the folder cannot be shown; set exactly while <see cref="State"/> is <see cref="LoadState.Failed"/>.</summary>
    public FolderError? Error { get; private set; }

    /// <summary>The entries, the state or the error changed.</summary>
    public event Action? Changed;

    /// <summary>Call after the pane changed: lists a new folder, or re-filters / re-sorts the listing it has.</summary>
    public Task UpdateAsync()
    {
        if (closed) return Task.CompletedTask;
        if (folder == null || !PathUtil.Comparer.Equals(folder, pane.Path)) return ListAsync(keepRows: false);
        if (showHidden == pane.ShowHidden && sort == pane.Sort) return listingTask;
        return listing == null ? listingTask : ShowAsync(listing);
    }

    /// <summary>Lists the folder again; the rows on screen stay until the new ones are here.</summary>
    public Task ReloadAsync() => closed ? Task.CompletedTask : ListAsync(keepRows: true);

    /// <summary>Lets go of the folder (and of its watch): the pane is closed.</summary>
    public void Dispose()
    {
        closed = true;
        folderTicket++;
        showTicket++;
        subscription?.Dispose();
        subscription = null;
        folder = null;
    }

    private Task ListAsync(bool keepRows)
    {
        var target = pane.Path;
        var mine = ++folderTicket;
        showTicket++;
        folder = target;
        showHidden = pane.ShowHidden;
        sort = pane.Sort;
        listing = null;
        // the new subscription before the old one goes: a reload keeps the folder's one watch
        var old = subscription;
        var current = subscription = directories.Subscribe(target, result =>
            mine == folderTicket ? ApplyAsync(result, isFresh: true) : Task.CompletedTask);
        old?.Dispose();
        if (!keepRows || State != LoadState.Loaded)
        {
            Entries = [];
            Error = null;
            State = LoadState.Loading;
            Changed?.Invoke();
            // a folder seen before is there at once; the listing under way corrects it
            if (current.Cached is { } remembered) _ = ApplyAsync(remembered, isFresh: false);
        }
        return listingTask = current.RefreshAsync();
    }

    private Task ApplyAsync(DirectoryListing result, bool isFresh)
    {
        listing = result;
        fresh = isFresh;
        if (!result.Failed) return ShowAsync(result);
        showTicket++;
        var error = FolderError.Describe(result.Folder, result.ErrorCode, result.SystemMessage);
        if (State == LoadState.Failed && error == Error) return Task.CompletedTask;
        Entries = [];
        Error = error;
        State = LoadState.Failed;
        Changed?.Invoke();
        return Task.CompletedTask;
    }

    private async Task ShowAsync(DirectoryListing source)
    {
        var mine = ++showTicket;
        var hidden = showHidden = pane.ShowHidden;
        var by = sort = pane.Sort;
        if (source.Failed) return;
        var rows = await Task.Run(() => EntryPipeline.Display(source.Entries, hidden, by, names));
        if (mine != showTicket) return;
        // nothing to tell the views when a change on disk left the rows as they are
        var same = State == LoadState.Loaded && Entries.SequenceEqual(rows);
        if (!same)
        {
            Entries = rows;
            Error = null;
            State = LoadState.Loaded;
        }
        var pruned = fresh && PruneSelection(rows);
        if (!same || pruned) Changed?.Invoke();
    }

    private bool PruneSelection(List<FileEntry> rows)
    {
        if (pane.Selection.Count == 0) return false;
        // one pass over the rows against the selection, never a set of all the rows: this runs on the UI thread, on every listing
        var selected = new HashSet<string>(pane.Selection, PathUtil.Comparer);
        var shown = new HashSet<string>(PathUtil.Comparer);
        foreach (var row in rows)
            if (selected.Contains(row.Path)) shown.Add(row.Path);
        var kept = pane.Selection.Where(shown.Contains).ToList();
        if (kept.Count == pane.Selection.Count) return false;
        pane.SetSelection(kept, pane.Anchor != null && shown.Contains(pane.Anchor) ? pane.Anchor : null);
        return true;
    }
}
