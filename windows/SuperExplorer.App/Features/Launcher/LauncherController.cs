using System.Runtime.CompilerServices;
using Microsoft.UI.Dispatching;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Launcher;

/// <summary>
/// What one pane's bar shows: the target (the one selected folder, else the pane's folder), the set that applies to the pane's folder,
/// and which of its items fit the target — the folder's names are read and matched ONCE off the UI thread, and only the patterns that
/// matched come back. The bar, the Alt+N commands and the menu lines all read this.
/// </summary>
internal sealed class LauncherController
{
    private static readonly ConditionalWeakTable<WindowContext, Dictionary<PaneId, LauncherController>> All = [];

    public static LauncherController? Of(WindowContext window, PaneId pane) =>
        All.TryGetValue(window, out var panes) && panes.TryGetValue(pane, out var found) ? found : null;

    private readonly PaneContext context;
    private readonly LauncherStore store;
    private readonly DispatcherQueue queue = DispatcherQueue.GetForCurrentThread();
    private int generation;
    private bool pending;

    public LauncherController(PaneContext context)
    {
        this.context = context;
        store = LauncherStore.For(context.Window.Services);
        var panes = All.GetValue(context.Window, _ => []);
        panes[context.PaneId] = this;

        var window = context.Window;
        void OnPane(PaneId id) { if (id == context.PaneId) Refresh(); }
        void OnSelection(PaneId id) { if (id == context.PaneId) Refresh(); }
        window.Model.PaneChanged += OnPane;
        window.Model.SelectionChanged += OnSelection;
        store.Changed += Refresh;
        var entries = window.Model.Entries(context.PaneId);
        entries.Changed += Refresh; // a solution file made in this folder, a folder deleted
        window.WhenClosed(() =>
        {
            window.Model.PaneChanged -= OnPane;
            window.Model.SelectionChanged -= OnSelection;
            store.Changed -= Refresh;
            entries.Changed -= Refresh;
            generation++;
            if (panes.TryGetValue(context.PaneId, out var mine) && ReferenceEquals(mine, this)) panes.Remove(context.PaneId);
        });
        store.EnsureDetected();
        Refresh();
    }

    public LauncherStore Store => store;
    /// <summary>The strip that shows this controller (for the test state).</summary>
    public LauncherBar? Bar { get; set; }
    public PaneContext Context => context;

    public string Folder => context.Pane.Path;
    public bool IsSearching => context.Pane.HasOverlay; // a search, or the files of a tag (w_40)
    public string Target { get; private set; } = "";
    public LauncherResolved Resolved { get; private set; } = new("", [], true, true);
    public LauncherOrigin Origin { get; private set; } = new("", "");
    /// <summary>The items that fit the target and whose app is there, in order: Alt+1 is the first.</summary>
    public IReadOnlyList<LauncherItem> Shown { get; private set; } = [];
    /// <summary>The folder's names have been matched for the current target (before that the conditional items wait).</summary>
    public bool Settled { get; private set; }
    public int Refreshes { get; private set; }
    public event Action? Changed;

    /// <summary>Resolves again: now for the set, then, when the target's names are needed, as soon as they are read.</summary>
    public void Refresh()
    {
        if (pending) return;
        pending = true;
        // one turn later: a selection that changes five times in a burst is looked at once
        queue.TryEnqueue(DispatcherQueuePriority.Low, Run);
    }

    private void Run()
    {
        pending = false;
        if (context.Window.Model.State.Pane(context.PaneId) == null) return;
        var window = context.Window;
        var folder = context.Pane.Path;
        var target = LauncherRules.LaunchTarget(folder, window.Model.SelectedEntries(context.PaneId));
        var resolved = store.Resolve(folder);
        var origin = LauncherOrigin.Label(folder, resolved);
        var ticket = ++generation;
        Refreshes++;
        Target = target;
        Resolved = resolved;
        Origin = origin;
        var items = resolved.Items;
        var patterns = LauncherRules.Patterns(items);
        // the program of each app item (is it still installed?) and, for conditional items, the target's names: read together, off the UI thread
        var apps = items.Where(i => !i.IsCommand).Select(i => (i.Id, Path: i.AppPath!)).ToList();
        Task.Run(() => Read(target, patterns, apps)).ContinueWith(task =>
        {
            queue.TryEnqueue(() =>
            {
                if (ticket != generation) return; // something newer was asked: its answer counts
                var (matched, missing) = task.IsCompletedSuccessfully ? task.Result : ((IReadOnlySet<string>)new HashSet<string>(), (IReadOnlySet<string>)new HashSet<string>());
                Shown = LauncherRules.Visible(items.Where(i => !missing.Contains(i.Id)), matched);
                Settled = true;
                Changed?.Invoke();
                context.Window.RaiseCommandStateChanged();
            });
        });
        Settled = false;
        Changed?.Invoke();
    }

    private static (IReadOnlySet<string> Matched, IReadOnlySet<string> Missing) Read(string target, IReadOnlySet<string> patterns, List<(string Id, string Path)> apps)
    {
        var missing = apps.Where(a => !File.Exists(a.Path)).Select(a => a.Id).ToHashSet(StringComparer.Ordinal);
        if (patterns.Count == 0) return (new HashSet<string>(), missing);
        try
        {
            // hidden ones too: a .git-less folder with a hidden project file still has a project
            var names = Directory.EnumerateFileSystemEntries(PathUtil.ForApi(target)).Select(Path.GetFileName).OfType<string>();
            return (LauncherGlob.Matched(patterns, names), missing);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return (new HashSet<string>(), missing); }
    }

    /// <summary>The Nth shown item (1-based), or null.</summary>
    public LauncherItem? Nth(int n) => n >= 1 && n <= Shown.Count && n <= LauncherRules.ShortcutCount ? Shown[n - 1] : null;

    public Task LaunchAsync(LauncherItem item) => store.LaunchAsync(item, Target, context.Window);
}
