namespace SuperExplorer.Core;

/// <summary>
/// One window's browsing state plus what each pane lists, and the announcements views follow. No UI: the app renders it.
/// Change the state through this class so the views hear of it. Every action names its pane.
/// </summary>
public sealed partial class BrowserModel(BrowserState state, DirectoryStore directories, IComparer<string>? names = null)
{
    private readonly Dictionary<PaneId, PaneEntries> entries = [];

    /// <summary>A model with a store of its own that follows nothing on disk.</summary>
    public BrowserModel(BrowserState state, IDirectoryLister lister, IComparer<string>? names = null)
        : this(state, new DirectoryStore(lister), names) { }

    public BrowserState State { get; } = state;

    /// <summary>What a pane's listing is narrowed by (the folders a group holds); null = nothing. Set by a feature; <see cref="RefilterAsync"/> after it changed its answer.</summary>
    public Func<PaneState, Func<IEnumerable<FileEntry>, IEnumerable<FileEntry>>?>? EntryFilter { get; set; }

    /// <summary>The measured size of a folder (w_27); null = sizes are off or it is not measured. Called off the UI thread.</summary>
    public Func<string, long?>? FolderSizes { get; set; }

    /// <summary>The measured sizes changed: every pane sorted by Size shows its rows again.</summary>
    public Task ResortBySizeAsync() => Task.WhenAll(entries.Values.Select(e => e.ResortBySizeAsync()).ToList());

    /// <summary>The filter's answer changed: every pane shows its listing again.</summary>
    public Task RefilterAsync() => Task.WhenAll(entries.Values.Select(e => e.RefilterAsync()).ToList());

    /// <summary>A pane went somewhere else, or what it shows changed.</summary>
    public event Action<PaneId>? PaneChanged;
    /// <summary>A pane's selection changed by someone calling <see cref="SetSelection"/>.</summary>
    public event Action<PaneId>? SelectionChanged;

    public PaneState ActivePane => State.ActivePane;

    public PaneEntries Entries(PaneId id)
    {
        if (entries.TryGetValue(id, out var found)) return found;
        var pane = State.Pane(id) ?? throw new ArgumentException($"no pane {id}", nameof(id));
        var made = new PaneEntries(pane, directories, names) { EntryFilter = p => EntryFilter?.Invoke(p), FolderSizes = path => FolderSizes?.Invoke(path) };
        made.Changed += () => PaneChanged?.Invoke(id);
        return entries[id] = made;
    }

    /// <summary>Lists what every pane of the showing tab is in; call once when the window is up.</summary>
    public Task StartAsync() => Task.WhenAll(State.ActiveTab.Panes.Select(p => Entries(p.Id).UpdateAsync()).ToList());

    public Task NavigateAsync(PaneId id, string path, IEnumerable<string>? select = null)
    {
        id = FilePane(id);
        RememberScroll(id);
        var searching = State.Pane(id)?.HasOverlay == true;
        if (!State.Navigate(id, path, select)) return Task.CompletedTask;
        if (searching)
        {
            // going somewhere ends a search, even into the folder it was in: whoever follows the search hears of it first
            SelectionChanged?.Invoke(id);
            PaneChanged?.Invoke(id);
        }
        return Entries(id).UpdateAsync();
    }

    public Task SetShowHiddenAsync(PaneId id, bool on) =>
        State.SetShowHidden(id, on) ? Entries(id).UpdateAsync() : Task.CompletedTask;

    public Task ReloadAsync(PaneId id) => State.Pane(id) != null ? Entries(id).ReloadAsync() : Task.CompletedTask;

    public void SetSelection(PaneId id, IEnumerable<string> paths)
    {
        if (State.SetSelection(id, paths)) SelectionChanged?.Invoke(id);
    }

    /// <summary>A view's own selection: paths exactly as the listing has them (see <see cref="PaneState.SetListedSelection"/>).</summary>
    public void SetListedSelection(PaneId id, IReadOnlyList<string> paths, string? anchor)
    {
        if (State.Pane(id) is not { } pane) return;
        pane.SetListedSelection(paths, anchor);
        SelectionChanged?.Invoke(id);
    }

    /// <summary>Something about how the pane is shown changed (a column, a setting): views and menus look again.</summary>
    public void Announce(PaneId id) => PaneChanged?.Invoke(id);

    /// <summary>The pane's selection was changed by the model's own rules (a search ended and handed the old one back): views read it again.</summary>
    public void AnnounceSelection(PaneId id) => SelectionChanged?.Invoke(id);

    /// <summary>The selected entries the pane shows, in the order it shows them.</summary>
    public IReadOnlyList<FileEntry> SelectedEntries(PaneId id)
    {
        if (State.Pane(id) is not { } pane || pane.Selection.Count == 0) return [];
        var selected = new HashSet<string>(pane.Selection, PathUtil.Comparer);
        return Entries(id).Entries.Where(e => selected.Contains(e.Path)).ToList();
    }
}
