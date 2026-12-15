using System.Diagnostics;
using Microsoft.UI.Dispatching;
using SuperExplorer.App.Features.DetailsList;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.FolderSize;

/// <summary>
/// What one window wants measured (nobody calls "measure this"): the selected folders and the folder the disk card names; with
/// View ▸ Show folder sizes on, the folders of each details list that are on screen — and, while a list is sorted by Size, all of its
/// folders. It also re-sorts such a list as answers come in, in steps (<see cref="FolderSizePolicy.SortInterval"/>), and says which
/// folders to watch. Everything is withdrawn when the window closes.
/// </summary>
internal sealed class FolderSizeDemand
{
    private static int counter;

    private readonly WindowContext window;
    private readonly FolderSizeStore store;
    private readonly string owner = "w" + Interlocked.Increment(ref counter);
    private readonly DispatcherQueue queue = DispatcherQueue.GetForCurrentThread();
    private readonly HashSet<string> panesAsked = [];
    private readonly Stopwatch sortClock = Stopwatch.StartNew();
    private DispatcherQueueTimer? debounce, resortTimer;
    private bool pending, resortPending;
    private int resorts;

    public FolderSizeDemand(WindowContext window, FolderSizeStore store)
    {
        this.window = window;
        this.store = store;
        window.Model.FolderSizes = path => store.ShowInList ? store.Bytes(path) : null;

        void Follow(PaneId _) => Schedule();
        void Settled() => Schedule();
        window.Model.PaneChanged += Follow;
        window.Model.SelectionChanged += Follow;
        window.Model.ActivePaneChanged += Follow;
        ListSizeSeam.VisibleRowsChanged += Follow;
        store.ShowChanged += Shown;
        store.Changed += Answered;
        window.WhenClosed(() =>
        {
            window.Model.PaneChanged -= Follow;
            window.Model.SelectionChanged -= Follow;
            window.Model.ActivePaneChanged -= Follow;
            ListSizeSeam.VisibleRowsChanged -= Follow;
            store.ShowChanged -= Shown;
            store.Changed -= Answered;
            debounce?.Stop();
            resortTimer?.Stop();
            store.RemoveOwner(owner);
            foreach (var pane in panesAsked) store.RemoveOwner(owner + ":" + pane);
        });
        Schedule();
    }

    public int Resorts => resorts;

    private void Shown()
    {
        // the list's order changes with the setting, and its cells say something else
        _ = window.Model.ResortBySizeAsync();
        Schedule();
    }

    /// <summary>An answer came in: a list sorted by Size is re-sorted at most once per interval.</summary>
    private void Answered()
    {
        if (!store.ShowInList || window.IsClosed) return;
        var anySorted = window.Model.State.ActiveTab.Panes.Any(p => p.Sort.Key == SortKey.Size);
        if (!anySorted || resortPending) return;
        var count = window.Model.State.ActiveTab.Panes.Max(p => window.Model.Entries(p.Id).Entries.Count);
        var wait = FolderSizePolicy.SortInterval(count) - sortClock.Elapsed.TotalSeconds;
        if (wait <= 0)
        {
            Resort();
            return;
        }
        resortPending = true;
        resortTimer ??= queue.CreateTimer();
        resortTimer.IsRepeating = false;
        resortTimer.Interval = TimeSpan.FromSeconds(wait);
        resortTimer.Tick -= OnResort;
        resortTimer.Tick += OnResort;
        resortTimer.Start();
    }

    private void OnResort(DispatcherQueueTimer timer, object args)
    {
        resortPending = false;
        if (!window.IsClosed) Resort();
    }

    private void Resort()
    {
        sortClock.Restart();
        resorts++;
        _ = window.Model.ResortBySizeAsync();
    }

    private void Schedule()
    {
        if (pending || window.IsClosed) return;
        pending = true;
        debounce ??= queue.CreateTimer();
        debounce.IsRepeating = false;
        debounce.Interval = TimeSpan.FromMilliseconds(40);
        debounce.Tick -= OnDebounce;
        debounce.Tick += OnDebounce;
        debounce.Start();
    }

    private void OnDebounce(DispatcherQueueTimer timer, object args)
    {
        pending = false;
        if (!window.IsClosed) Update();
    }

    private void Update()
    {
        var model = window.Model;
        var mounts = store.Mounts();
        var panes = model.State.ActiveTab.Panes;
        var active = model.ActivePane;
        var watch = new List<string>();

        // the selection, and the folder the disk card names
        var entries = model.Entries(active.Id);
        FileEntry? one = null;
        var selectedFolders = new List<string>();
        if (entries.State == LoadState.Loaded && active.Selection.Count > 0)
        {
            var wanted = new HashSet<string>(active.Selection.Take(4_000), PathUtil.Comparer);
            foreach (var entry in entries.Entries)
            {
                if (!wanted.Contains(entry.Path)) continue;
                if (active.Selection.Count == 1) one = entry;
                if (entry.HasMeasurableSize) selectedFolders.Add(entry.Path);
                if (selectedFolders.Count >= FolderSizePolicy.SelectionLimit || (one != null && active.Selection.Count == 1)) break;
            }
        }
        var target = FolderSizePolicy.TargetOf(active.Path, one);
        var demand = FolderSizePolicy.SelectionDemand(target.Path, selectedFolders, mounts);
        // a drive's root somebody asked for ("Calculate")
        foreach (var path in store.Requested)
            if (!demand.Contains(path, PathUtil.Comparer)) demand.Add(path);
        store.SetSelected(owner, demand);
        watch.AddRange(demand);

        // the lists
        var asked = new HashSet<string>();
        foreach (var pane in panes)
        {
            var key = owner + ":" + pane.Id.Raw;
            var shows = store.ShowInList && pane.ViewMode == "list" && pane.Search == null;
            var view = shows ? DetailsListView.Visible(pane.Id) : null;
            if (view is not { } v || window.Model.Entries(pane.Id).State != LoadState.Loaded)
            {
                if (panesAsked.Remove(pane.Id.Raw)) store.RemoveOwner(key);
                continue;
            }
            var visible = new List<string>();
            for (var i = Math.Max(0, v.First); i <= v.Last && i < v.Listed.Count; i++)
                if (v.Listed[i].HasMeasurableSize && !FolderSizePolicy.IsManualOnly(v.Listed[i].Path, mounts)) visible.Add(v.Listed[i].Path);
            var listed = new List<string>();
            var focus = 0;
            if (pane.Sort.Key == SortKey.Size)
            {
                for (var i = 0; i < v.Listed.Count; i++)
                {
                    var entry = v.Listed[i];
                    if (!entry.HasMeasurableSize || FolderSizePolicy.IsManualOnly(entry.Path, mounts)) continue;
                    if (i < v.First) focus++; // the folders above the visible rows
                    listed.Add(entry.Path);
                }
            }
            panesAsked.Add(pane.Id.Raw);
            store.SetPane(key, visible, listed, focus);
            if (visible.Count > 0 || listed.Count > 0) watch.Add(pane.Path);
            asked.Add(pane.Id.Raw);
        }
        foreach (var gone in panesAsked.Where(p => !asked.Contains(p)).ToList())
        {
            panesAsked.Remove(gone);
            store.RemoveOwner(owner + ":" + gone);
        }
        store.SetWatched(owner, watch.Where(p => !FolderSizePolicy.IsManualOnly(p, mounts)).Distinct(PathUtil.Comparer).ToList());
    }
}
