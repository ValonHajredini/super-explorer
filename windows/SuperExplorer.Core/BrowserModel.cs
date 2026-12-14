namespace SuperExplorer.Core;

/// <summary>
/// One window's browsing state plus what each pane lists, and the announcements views follow. No UI: the app renders it.
/// Change the state through this class so the views hear of it. Every action names its pane.
/// </summary>
public sealed class BrowserModel(BrowserState state, DirectoryStore directories, IComparer<string>? names = null)
{
    private readonly Dictionary<PaneId, PaneEntries> entries = [];

    /// <summary>A model with a store of its own that follows nothing on disk.</summary>
    public BrowserModel(BrowserState state, IDirectoryLister lister, IComparer<string>? names = null)
        : this(state, new DirectoryStore(lister), names) { }

    public BrowserState State { get; } = state;

    /// <summary>A pane went somewhere else, or what it shows changed.</summary>
    public event Action<PaneId>? PaneChanged;
    /// <summary>A pane's selection changed by someone calling <see cref="SetSelection"/>.</summary>
    public event Action<PaneId>? SelectionChanged;

    public PaneState ActivePane => State.ActivePane;

    public PaneEntries Entries(PaneId id)
    {
        if (entries.TryGetValue(id, out var found)) return found;
        var pane = State.Pane(id) ?? throw new ArgumentException($"no pane {id}", nameof(id));
        var made = new PaneEntries(pane, directories, names);
        made.Changed += () => PaneChanged?.Invoke(id);
        return entries[id] = made;
    }

    /// <summary>Lists what every pane of the showing tab is in; call once when the window is up.</summary>
    public Task StartAsync() => Task.WhenAll(State.ActiveTab.Panes.Select(p => Entries(p.Id).UpdateAsync()).ToList());

    public Task NavigateAsync(PaneId id, string path, IEnumerable<string>? select = null) =>
        State.Navigate(id, path, select) ? Entries(id).UpdateAsync() : Task.CompletedTask;

    public Task SetShowHiddenAsync(PaneId id, bool on) =>
        State.SetShowHidden(id, on) ? Entries(id).UpdateAsync() : Task.CompletedTask;

    public Task ReloadAsync(PaneId id) => State.Pane(id) != null ? Entries(id).ReloadAsync() : Task.CompletedTask;

    public void SetSelection(PaneId id, IEnumerable<string> paths)
    {
        if (State.SetSelection(id, paths)) SelectionChanged?.Invoke(id);
    }

    /// <summary>The selected entries the pane shows, in the order it shows them.</summary>
    public IReadOnlyList<FileEntry> SelectedEntries(PaneId id)
    {
        if (State.Pane(id) is not { } pane || pane.Selection.Count == 0) return [];
        var selected = new HashSet<string>(pane.Selection, PathUtil.Comparer);
        return Entries(id).Entries.Where(e => selected.Contains(e.Path)).ToList();
    }
}
