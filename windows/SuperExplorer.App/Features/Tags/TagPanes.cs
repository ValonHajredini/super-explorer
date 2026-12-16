using System.Runtime.CompilerServices;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.Tags;

/// <summary>
/// One window's "Files tagged X" lists. The state is the pane's (<see cref="PaneState.TaggedFiles"/>); the files are the app's tag index
/// checked against each file's own tags, and they take the place of the folder's rows (<see cref="PaneEntries.SetOverrideAsync"/>) — so the
/// list, the icon view, selection, Open, Copy and the status bar work on them with no code of their own. A tag written in the app adds or
/// removes the file at once. A search takes the list's place and the other way round (one overlay at a time).
/// </summary>
internal sealed class TagPanes
{
    private static readonly ConditionalWeakTable<WindowContext, TagPanes> All = [];
    public static TagPanes For(WindowContext window) => All.GetValue(window, w => new TagPanes(w));

    private sealed class Session
    {
        public string Name = "";
        public CancellationTokenSource? Cts;
        public bool Shown, Loading;
        public int Count;
    }

    private readonly WindowContext window;
    private readonly TagStore store;
    private readonly Dictionary<PaneId, Session> sessions = [];
    private readonly DispatcherQueueTimer again;

    private TagPanes(WindowContext window)
    {
        this.window = window;
        store = TagStore.For(window.Services);
        again = window.Root?.DispatcherQueue.CreateTimer() ?? DispatcherQueue.GetForCurrentThread().CreateTimer();
        again.Interval = TimeSpan.FromMilliseconds(150);
        again.IsRepeating = false;
        again.Tick += (_, _) => Reload();
        window.Model.PaneChanged += Follow;
        store.Changed += OnStoreChanged;
        window.WhenClosed(() =>
        {
            window.Model.PaneChanged -= Follow;
            store.Changed -= OnStoreChanged;
            again.Stop();
            foreach (var session in sessions.Values) session.Cts?.Cancel();
            sessions.Clear();
        });
    }

    /// <summary>The list changed (rows, counts, loading).</summary>
    public event Action? Changed;

    public bool IsListing(PaneId id) => window.Model.State.Pane(id)?.TaggedFiles != null;

    /// <summary>"Files tagged X" for the pane: opens the list.</summary>
    public void Show(PaneId id, string name)
    {
        if (window.Model.State.Pane(id) is not { } pane || !pane.SetTaggedFiles(name)) return;
        window.Model.Announce(id);
    }

    /// <summary>Closes the list: the folder comes back with what is selected in it.</summary>
    public void Close(PaneId id)
    {
        if (window.Model.State.Pane(id) is not { } pane) return;
        var before = pane.Selection;
        if (!pane.CloseTaggedFiles()) return;
        window.Model.Announce(id);
        if (!ReferenceEquals(before, pane.Selection)) window.Model.AnnounceSelection(id);
    }

    /// <summary>What an empty list says; null when the pane shows no tag's list.</summary>
    public string? Notice(PaneId id) =>
        sessions.TryGetValue(id, out var session) && window.Model.State.Pane(id)?.TaggedFiles is { } name
            ? session.Loading ? $"Looking for files tagged “{name}”…" : TagListText.Nothing(name)
            : null;

    public string? Banner(PaneId id) =>
        sessions.TryGetValue(id, out var session) && window.Model.State.Pane(id)?.TaggedFiles is { } name
            ? session.Loading && session.Count == 0 ? $"Files tagged “{name}” · looking…" : TagListText.Banner(name, session.Count)
            : null;

    private void Follow(PaneId id)
    {
        if (window.Model.State.Pane(id) is not { TaggedFiles: { } name })
        {
            End(id);
            return;
        }
        if (sessions.TryGetValue(id, out var session) && TagNames.Same(session.Name, name)) return;
        Start(id, name);
    }

    private void End(PaneId id)
    {
        if (!sessions.Remove(id, out var session)) return;
        session.Cts?.Cancel();
        // a search that took the list's place has its own override; only a folder coming back clears it
        if (session.Shown && window.Model.State.Pane(id) is { Search: null }) _ = window.Model.Entries(id).SetOverrideAsync(null);
        Changed?.Invoke();
    }

    private void Start(PaneId id, string name)
    {
        var session = sessions.TryGetValue(id, out var existing) ? existing : sessions[id] = new Session();
        session.Cts?.Cancel();
        session.Name = name;
        session.Loading = true;
        session.Count = 0;
        if (!session.Shown)
        {
            session.Shown = true;
            _ = window.Model.Entries(id).SetOverrideAsync([]);
        }
        Changed?.Invoke();
        _ = LoadAsync(id, session);
    }

    private async Task LoadAsync(PaneId id, Session session)
    {
        var cts = session.Cts = new CancellationTokenSource();
        var token = cts.Token;
        var name = session.Name;
        try
        {
            var paths = await store.FilesTaggedAsync(name, token);
            var rows = await Task.Run(() => paths.Select(p => TagEntries.Make(p, ShellTypeNames.For)).OfType<FileEntry>().ToList(), token);
            if (token.IsCancellationRequested) return;
            session.Count = rows.Count;
            session.Loading = false;
            await window.Model.Entries(id).SetOverrideAsync(rows.ToArray());
            Changed?.Invoke();
            window.Model.Announce(id);
        }
        catch (OperationCanceledException) { }
    }

    private void OnStoreChanged(IReadOnlyCollection<string> paths)
    {
        if (sessions.Count > 0 && paths.Count > 0) again.Start();
    }

    private void Reload()
    {
        foreach (var (id, session) in sessions.ToList())
            if (window.Model.State.Pane(id)?.TaggedFiles != null && !session.Loading)
            {
                session.Loading = true;
                _ = LoadAsync(id, session);
            }
    }

    public object Describe(PaneId id)
    {
        var pane = window.Model.State.Pane(id);
        sessions.TryGetValue(id, out var session);
        return new
        {
            tag = pane?.TaggedFiles,
            count = session?.Count ?? 0,
            loading = session?.Loading ?? false,
            canGoBack = pane?.CanGoBack ?? false,
            banner = Banner(id),
            overridden = window.Model.Entries(id).IsOverridden,
        };
    }
}

/// <summary>The strip above a pane's list while it shows a tag's files: "Files tagged “Urgent” · 2 items" and a button that closes it.</summary>
internal sealed class TagBanner
{
    private readonly PaneContext context;
    private readonly TagPanes panes;
    private readonly Border root = new();
    private readonly TextBlock text = new() { VerticalAlignment = VerticalAlignment.Center, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold };

    public TagBanner(PaneContext context)
    {
        this.context = context;
        panes = TagPanes.For(context.Window);
        root.Visibility = Visibility.Collapsed;
        root.Padding = new Thickness(12, 4, 12, 4);
        AutomationProperties.SetAutomationId(root, "tags.banner");
        AutomationProperties.SetName(root, "Files tagged");
        AutomationProperties.SetAutomationId(text, "tags.banner.text");
        var close = new Button
        {
            Content = new FontIcon { Glyph = "", FontSize = 12 }, Padding = new Thickness(6, 2, 6, 2), VerticalAlignment = VerticalAlignment.Center,
            Background = new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.Transparent), BorderThickness = new Thickness(0),
        };
        AutomationProperties.SetAutomationId(close, "tags.banner.close");
        AutomationProperties.SetName(close, "Close the list of tagged files");
        ToolTipService.SetToolTip(close, "Back to the folder (Esc)");
        close.Click += (_, _) => panes.Close(context.PaneId);
        var row = new Grid { ColumnSpacing = 8 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.Children.Add(text);
        Grid.SetColumn(close, 1);
        row.Children.Add(close);
        root.Child = row;

        void Update()
        {
            var banner = panes.Banner(context.PaneId);
            root.Visibility = banner == null ? Visibility.Collapsed : Visibility.Visible;
            if (banner != null) text.Text = banner;
        }
        void PaneChanged(PaneId id)
        {
            if (id == context.PaneId) Update();
        }
        context.Window.Model.PaneChanged += PaneChanged;
        panes.Changed += Update;
        context.Window.WhenClosed(() =>
        {
            context.Window.Model.PaneChanged -= PaneChanged;
            panes.Changed -= Update;
        });
        Update();
    }

    public FrameworkElement Element => root;
}
