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
    private IReadOnlyList<FileEntry>? overridden;
    private int overrideTicket;

    /// <summary>Narrows what the folder's listing shows (the folders a group holds): null = no filter. Not applied to a search's rows.</summary>
    public Func<PaneState, Func<IEnumerable<FileEntry>, IEnumerable<FileEntry>>?>? EntryFilter { get; set; }

    /// <summary>The measured size of a folder (w_27), or null while sizes are off or the folder is not measured: a list sorted by Size ranks folders by it. Asked off the UI thread: must be thread-safe.</summary>
    public Func<string, long?>? FolderSizes { get; set; }

    /// <summary>The measured sizes changed: a list sorted by Size is shown again in the new order.</summary>
    public Task ResortBySizeAsync() =>
        closed || listing == null || listing.Failed || overridden != null || pane.Sort.Key != SortKey.Size ? Task.CompletedTask : ShowAsync(listing);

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
        if (!pane.ListsFolder) return ShowNothing();
        if (folder == null || !PathUtil.Comparer.Equals(folder, pane.Path)) return ListAsync(keepRows: false);
        if (overridden != null) return sort == pane.Sort ? Task.CompletedTask : ShowOverrideAsync();
        if (showHidden == pane.ShowHidden && sort == pane.Sort) return listingTask;
        return listing == null ? listingTask : ShowAsync(listing);
    }

    /// <summary>What <see cref="EntryFilter"/> answers changed although the listing did not: shows the listing again, and lets go of a selected entry the filter now hides.</summary>
    public Task RefilterAsync() => closed || listing == null || listing.Failed ? Task.CompletedTask : ShowAsync(listing, prune: true);

    /// <summary>Lists the folder again; the rows on screen stay until the new ones are here.</summary>
    public Task ReloadAsync() => closed ? Task.CompletedTask : !pane.ListsFolder ? ShowNothing() : ListAsync(keepRows: true);

    /// <summary>A terminal pane shows no files: nothing is listed and no folder is watched.</summary>
    private Task ShowNothing()
    {
        folderTicket++;
        showTicket++;
        subscription?.Dispose();
        subscription = null;
        listing = null;
        folder = null;
        overridden = null;
        Entries = [];
        Error = null;
        State = LoadState.Loaded;
        Changed?.Invoke();
        return Task.CompletedTask;
    }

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

    /// <summary>The entries are somebody else's (a search's results) while this is non-null; the folder's own listing is still kept.</summary>
    public bool IsOverridden => overridden != null;

    /// <summary>
    /// Shows <paramref name="rows"/> in place of the folder's entries (a search's hits), in the pane's sort; null gives the folder back.
    /// The folder stays listed and watched underneath, so it is there at once when the override ends. The selection is left alone.
    /// </summary>
    public Task SetOverrideAsync(IReadOnlyList<FileEntry>? rows)
    {
        if (closed) return Task.CompletedTask;
        overrideTicket++;
        overridden = rows;
        if (rows != null) return ShowOverrideAsync();
        showTicket++;
        // the folder's rows are shown again: a listing in hand is applied now, else the one under way will be
        return listing != null && !listing.Failed && folder != null && PathUtil.Comparer.Equals(folder, pane.Path)
            ? ShowAsync(listing)
            : Task.CompletedTask;
    }

    private async Task ShowOverrideAsync()
    {
        var mine = ++overrideTicket;
        showTicket++;
        var rows = overridden!;
        var by = sort = pane.Sort;
        var sorted = rows.Count == 0 ? [] : await Task.Run(() => ExplorerOrder.Sorted(rows, by, foldersFirst: true, names));
        if (mine != overrideTicket || closed) return;
        Entries = sorted;
        Error = null;
        State = LoadState.Loaded;
        Changed?.Invoke();
    }

    private Task ListAsync(bool keepRows)
    {
        var target = pane.Path;
        if (folder != null && !PathUtil.Comparer.Equals(folder, target)) overridden = null; // another folder: the search is over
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

    private async Task ShowAsync(DirectoryListing source, bool prune = false)
    {
        if (overridden != null) return; // a search's results are on show; the folder is kept for when they go
        var mine = ++showTicket;
        var hidden = showHidden = pane.ShowHidden;
        var by = sort = pane.Sort;
        if (source.Failed) return;
        var narrow = EntryFilter?.Invoke(pane);
        var sizes = by.Key == SortKey.Size ? FolderSizes : null;
        var rows = await Task.Run(() => EntryPipeline.Display(narrow == null ? source.Entries : narrow(source.Entries), hidden, by, names, true, sizes));
        if (mine != showTicket) return;
        // nothing to tell the views when a change on disk left the rows as they are
        var same = State == LoadState.Loaded && Entries.SequenceEqual(rows);
        if (!same)
        {
            Entries = rows;
            Error = null;
            State = LoadState.Loaded;
        }
        var pruned = (fresh || prune) && PruneSelection(rows);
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
