namespace SuperExplorer.Core;

public readonly record struct PaneId(string Raw)
{
    public static PaneId New() => new(Guid.NewGuid().ToString("N"));
    public override string ToString() => Raw;
}

public readonly record struct TabId(string Raw)
{
    public static TabId New() => new(Guid.NewGuid().ToString("N"));
    public override string ToString() => Raw;
}

/// <summary>What a history entry remembers from when it was left: Back / Forward bring the folder back with its selection.</summary>
public sealed record HistoryMemory(IReadOnlyList<string> Selection, string? Anchor)
{
    /// <summary>Where the view was scrolled to when the folder was left; null = at the top.</summary>
    public ScrollState? Scroll { get; init; }

    public static readonly HistoryMemory Empty = new([], null);
}

/// <summary>
/// One pane: a folder with its own history, selection, view mode, sort and hidden-files flag. The methods are the rules of
/// navigation — pure and unit-tested; the app's <c>BrowserModel</c> wraps a <see cref="BrowserState"/> and tells the views when it changed.
/// Paths are normalised (<see cref="PathUtil.Normalize"/>) and compared without regard to case.
/// </summary>
public sealed partial class PaneState
{
    /// <summary>The history keeps this many folders; older ones fall off the start.</summary>
    public const int HistoryLimit = 200;

    public PaneId Id { get; }
    public string Path { get; private set; }
    private readonly List<string> history;
    private readonly List<HistoryMemory> memory;
    /// <summary>Visited folders, oldest first; <see cref="HistoryIndex"/> points at the current one.</summary>
    public IReadOnlyList<string> History => history;
    public int HistoryIndex { get; private set; }
    /// <summary>Selected entries (paths), in the order they were added.</summary>
    public IReadOnlyList<string> Selection { get; private set; } = [];
    /// <summary>The entry a Shift-click range starts from.</summary>
    public string? Anchor { get; private set; }
    /// <summary>The id of a registered view ("list"…).</summary>
    public string ViewMode { get; set; }
    public SortSpec Sort { get; set; }
    public bool ShowHidden { get; set; }

    public PaneState(string path, string viewMode = "list", SortSpec? sort = null, bool showHidden = false, PaneId? id = null)
    {
        Id = id ?? PaneId.New();
        Path = PathUtil.Normalize(path);
        history = [Path];
        memory = [HistoryMemory.Empty];
        ViewMode = viewMode;
        Sort = sort ?? SortSpec.Default;
        ShowHidden = showHidden;
    }

    public bool CanGoBack => HistoryIndex > 0 || HasOverlay;
    public bool CanGoForward => HistoryIndex < history.Count - 1;
    public bool CanGoUp => !PathUtil.IsRoot(Path);

    /// <summary>
    /// Go to <paramref name="path"/>. Going to the folder we are already in adds no history (but still applies <paramref name="select"/>).
    /// <paramref name="replace"/> rewrites the current history entry instead of adding one (a folder that moved). A new entry drops
    /// what lay ahead of it, and the oldest ones past <see cref="HistoryLimit"/>.
    /// </summary>
    public void Navigate(string path, IEnumerable<string>? select = null, bool replace = false)
    {
        var target = PathUtil.Normalize(path);
        CloseSearch();
        CloseTaggedFiles();
        if (!PathUtil.Comparer.Equals(target, Path))
        {
            if (replace)
            {
                history[HistoryIndex] = target;
                memory[HistoryIndex] = HistoryMemory.Empty; // another folder now: nothing it remembered applies
            }
            else
            {
                RememberLeaving();
                history.RemoveRange(HistoryIndex + 1, history.Count - HistoryIndex - 1);
                memory.RemoveRange(HistoryIndex + 1, memory.Count - HistoryIndex - 1);
                history.Add(target);
                memory.Add(HistoryMemory.Empty);
                if (history.Count > HistoryLimit)
                {
                    var extra = history.Count - HistoryLimit;
                    history.RemoveRange(0, extra);
                    memory.RemoveRange(0, extra);
                }
                HistoryIndex = history.Count - 1;
            }
            Path = target;
        }
        Selection = (select ?? []).Select(PathUtil.Normalize).ToList();
        Anchor = Selection.Count > 0 ? Selection[^1] : null;
    }

    /// <summary>Back closes a search first (the folder and the history stay as they were); then it walks the history.</summary>
    public bool GoBack() => Search != null ? CloseSearch() : TaggedFiles != null ? CloseTaggedFiles() : Go(HistoryIndex - 1);
    public bool GoForward() => Go(HistoryIndex + 1);

    /// <summary>Jump to another entry of the history. The selection comes back as it was left.</summary>
    public bool Go(int index)
    {
        if (index < 0 || index >= history.Count || index == HistoryIndex) return false;
        CloseSearch();
        CloseTaggedFiles();
        RememberLeaving();
        HistoryIndex = index;
        Path = history[index];
        Selection = memory[index].Selection;
        Anchor = memory[index].Anchor;
        return true;
    }

    private void RememberLeaving() => memory[HistoryIndex] = memory[HistoryIndex] with { Selection = Selection, Anchor = Anchor };

    /// <summary>Up one folder, leaving the folder we came from selected.</summary>
    public bool GoUp()
    {
        if (!CanGoUp) return false;
        var from = Path;
        Navigate(PathUtil.Parent(from), select: [from]);
        return true;
    }

    public void SetSelection(IEnumerable<string> paths, string? anchor = null)
    {
        Selection = paths.Select(PathUtil.Normalize).ToList();
        Anchor = anchor != null ? PathUtil.Normalize(anchor) : (Selection.Count > 0 ? Selection[^1] : null);
    }

    /// <summary>
    /// The selection as a view reads it off its rows: the paths are the listing's own, so they are not normalised again (Ctrl+A in
    /// a folder of 100,000 files).
    /// </summary>
    public void SetListedSelection(IReadOnlyList<string> paths, string? anchor)
    {
        Selection = paths;
        Anchor = anchor ?? (paths.Count > 0 ? paths[^1] : null);
    }
}

public sealed partial class TabState
{
    public TabId Id { get; }
    private readonly List<PaneState> panes;
    public IReadOnlyList<PaneState> Panes => panes;
    public PaneId ActivePaneId { get; internal set; }
    /// <summary>One, two or four panes (see <c>SplitLayout.cs</c>).</summary>
    public TabLayout Layout { get; private set; }
    /// <summary>Where the dividers sit.</summary>
    public SplitSizes Split { get; set; } = SplitSizes.Equal;

    public TabState(IEnumerable<PaneState> panes, PaneId? activePaneId = null, TabId? id = null, TabLayout? layout = null, SplitSizes? split = null)
    {
        this.panes = panes.ToList();
        if (this.panes.Count == 0) throw new ArgumentException("a tab has at least one pane", nameof(panes));
        Id = id ?? TabId.New();
        ActivePaneId = activePaneId ?? this.panes[0].Id;
        Layout = TabLayouts.Fitting(this.panes.Count, layout ?? TabLayout.Single);
        Split = split ?? SplitSizes.Equal;
    }

    public PaneState ActivePane => panes.FirstOrDefault(p => p.Id == ActivePaneId) ?? panes[0];
}

/// <summary>
/// The whole of one window's browsing state: tabs → panes. Every action names its pane, so nothing is baked in as "the" pane;
/// an unknown pane id is ignored. Actions answer whether anything changed.
/// </summary>
public sealed partial class BrowserState
{
    private readonly List<TabState> tabs;
    public IReadOnlyList<TabState> Tabs => tabs;
    public TabId ActiveTabId { get; private set; }

    public BrowserState(string startPath, string viewMode = "list", bool showHidden = false)
    {
        var tab = new TabState([new PaneState(startPath, viewMode, showHidden: showHidden)]);
        tabs = [tab];
        ActiveTabId = tab.Id;
    }

    public TabState ActiveTab => tabs.FirstOrDefault(t => t.Id == ActiveTabId) ?? tabs[0];
    public PaneState ActivePane => ActiveTab.ActivePane;

    public PaneState? Pane(PaneId id) => tabs.SelectMany(t => t.Panes).FirstOrDefault(p => p.Id == id);
    public TabState? TabContaining(PaneId id) => tabs.FirstOrDefault(t => t.Panes.Any(p => p.Id == id));

    // tabs

    /// <summary>A new tab on <paramref name="path"/> that copies the view, the sort and the hidden flag of the pane it came from.</summary>
    public TabId OpenTab(string path, bool activate = true)
    {
        var source = ActivePane;
        var tab = new TabState([new PaneState(path, PaneViewModes.IsFolderView(source.ViewMode) ? source.ViewMode : PaneViewModes.List, source.Sort, source.ShowHidden)]);
        tabs.Add(tab);
        if (activate) ActiveTabId = tab.Id;
        return tab.Id;
    }

    /// <summary>The last tab is never closed.</summary>
    public bool CloseTab(TabId id)
    {
        var index = tabs.FindIndex(t => t.Id == id);
        if (tabs.Count <= 1 || index < 0) return false;
        tabs.RemoveAt(index);
        if (ActiveTabId == id) ActiveTabId = tabs[Math.Min(index, tabs.Count - 1)].Id;
        return true;
    }

    public bool ActivateTab(TabId id)
    {
        if (tabs.All(t => t.Id != id) || ActiveTabId == id) return false;
        ActiveTabId = id;
        return true;
    }

    public bool ActivatePane(PaneId id)
    {
        var tab = TabContaining(id);
        if (tab == null) return false;
        if (tab.ActivePaneId == id && ActiveTabId == tab.Id) return false;
        tab.ActivePaneId = id;
        ActiveTabId = tab.Id;
        return true;
    }

    // pane actions

    public bool Navigate(PaneId id, string path, IEnumerable<string>? select = null, bool replace = false)
    {
        if (Pane(id) is not { } pane) return false;
        pane.Navigate(path, select, replace);
        return true;
    }

    public bool GoBack(PaneId id) => Pane(id)?.GoBack() ?? false;
    public bool GoForward(PaneId id) => Pane(id)?.GoForward() ?? false;
    public bool GoUp(PaneId id) => Pane(id)?.GoUp() ?? false;

    public bool SetSelection(PaneId id, IEnumerable<string> paths, string? anchor = null)
    {
        if (Pane(id) is not { } pane) return false;
        pane.SetSelection(paths, anchor);
        return true;
    }

    public bool SetViewMode(PaneId id, string mode)
    {
        if (Pane(id) is not { } pane) return false;
        pane.ViewMode = mode;
        return true;
    }

    public bool SetSort(PaneId id, SortSpec sort)
    {
        if (Pane(id) is not { } pane) return false;
        pane.Sort = sort;
        return true;
    }

    public bool SetShowHidden(PaneId id, bool on)
    {
        if (Pane(id) is not { } pane) return false;
        pane.ShowHidden = on;
        return true;
    }
}
