using System.Runtime.CompilerServices;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Chrome;
using SuperExplorer.App.Model;
using SuperExplorer.Core;


namespace SuperExplorer.App.Features.Preview;

/// <summary>
/// The preview pane of one window (and so of one tab): docked at the right of the panes, it follows the ACTIVE pane's selection.
/// One item: the best renderer for the file, else the pane's own card (thumbnail or big icon); several: a count and a total; nothing:
/// the folder itself. It owns the renderer's lifetime (<see cref="PreviewRendererLifetime"/>), keeps ONE width that no selection
/// changes, steps aside in a window too narrow for it and holds no renderer while it is away.
/// </summary>
internal sealed class PreviewPane
{
    private const double SplitterWidth = 6;
    private static readonly ConditionalWeakTable<WindowContext, PreviewPane> All = [];

    public static PreviewPane? For(WindowContext window) => All.TryGetValue(window, out var found) ? found : null;

    private readonly WindowContext window;
    private readonly Grid dock;
    private readonly Splitter splitter = new(vertical: true) { Width = SplitterWidth };
    private readonly Grid pane = new();
    private readonly ContentHost content = new();
    private readonly TextBlock title = new();
    private readonly TextBlock subtitle = new();
    private readonly StackPanel headerButtons = new() { Orientation = Orientation.Horizontal, Spacing = 2 };
    private readonly StackPanel rows = new() { Spacing = 4 };
    private readonly StackPanel sections = new() { Spacing = 8 };
    private readonly StackPanel buttons = new() { Orientation = Orientation.Horizontal, Spacing = 8 };
    private readonly ScrollViewer details = new();
    private readonly Dictionary<string, int?> counts = new(PathUtil.Comparer);
    private readonly DispatcherQueue queue = DispatcherQueue.GetForCurrentThread();

    private bool shown, queued, hadRoom = true, disposed;
    private double width;
    private int generation;
    private IPreviewRenderer? renderer;
    private string? rendererId;
    private FileEntry? rendererEntry;
    private PreviewTargetKind target = PreviewTargetKind.Folder;
    private FileEntry? subject;
    private IReadOnlyList<FileEntry> selection = [];
    private FileEntry? folderEntry;
    private string? folderEntryPath;
    private string rowsSignature = "", buttonsSignature = "", sectionsSignature = "";
    private List<(string Label, string Value)> rowTexts = [];
    private int syncs;
    // dragging the pane's edge
    private bool dragging;
    private double dragStartX, dragStartWidth;
    private double? dragWidth;

    public PreviewPane(WindowContext window)
    {
        this.window = window;
        dock = window.PreviewDock!;
        All.Add(window, this);
        Build();
        var model = window.Model;
        void Queue(PaneId _) => Request();
        void QueueLayout() => Request();
        model.SelectionChanged += Queue;
        model.PaneChanged += Queue;
        model.ActivePaneChanged += Queue;
        model.LayoutChanged += QueueLayout;
        PreviewStore.Changed += Request;
        PreviewHub.RowsChanged += RowsInvalidated;
        window.ContentArea!.SizeChanged += OnAreaSizeChanged;
        window.WhenClosed(() =>
        {
            disposed = true;
            model.SelectionChanged -= Queue;
            model.PaneChanged -= Queue;
            model.ActivePaneChanged -= Queue;
            model.LayoutChanged -= QueueLayout;
            PreviewStore.Changed -= Request;
            PreviewHub.RowsChanged -= RowsInvalidated;
            window.ContentArea.SizeChanged -= OnAreaSizeChanged;
            Release();
        });
        Request();
    }

    public bool IsShown => shown;
    /// <summary>Looks again whether the pane is wanted.</summary>
    public void Refresh() => Request();
    public IPreviewRenderer? Renderer => renderer;
    public string? RendererId => rendererId;
    public FileEntry? Subject => subject;

    // MARK: building the pane

    private void Build()
    {
        splitter.Margin = new Thickness(0);
        AutomationProperties.SetAutomationId(splitter, "preview.splitter");
        AutomationProperties.SetName(splitter, "Preview pane width");
        WireSplitter();

        pane.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star), MinHeight = 140 });
        pane.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        pane.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        pane.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        pane.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        pane.Padding = new Thickness(12, 8, 12, 12);
        pane.RowSpacing = 6;
        AutomationProperties.SetAutomationId(pane, "preview.pane");
        AutomationProperties.SetName(pane, "Preview");

        pane.Children.Add(content);

        var titleRow = new Grid { ColumnSpacing = 4 };
        titleRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        titleRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        title.FontSize = 16;
        title.FontWeight = Microsoft.UI.Text.FontWeights.SemiBold;
        title.TextTrimming = TextTrimming.CharacterEllipsis;
        title.MaxLines = 2;
        title.TextWrapping = TextWrapping.Wrap;
        title.IsTextSelectionEnabled = true;
        AutomationProperties.SetAutomationId(title, "preview.title");
        titleRow.Children.Add(title);
        Grid.SetColumn(headerButtons, 1);
        titleRow.Children.Add(headerButtons);
        Grid.SetRow(titleRow, 1);
        pane.Children.Add(titleRow);

        subtitle.Opacity = 0.7;
        subtitle.TextTrimming = TextTrimming.CharacterEllipsis;
        AutomationProperties.SetAutomationId(subtitle, "preview.subtitle");
        Grid.SetRow(subtitle, 2);
        pane.Children.Add(subtitle);

        var stack = new StackPanel { Spacing = 10 };
        stack.Children.Add(rows);
        stack.Children.Add(sections);
        details.Content = stack;
        details.VerticalScrollBarVisibility = ScrollBarVisibility.Auto;
        details.HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled;
        Grid.SetRow(details, 3);
        pane.Children.Add(details);
        pane.SizeChanged += (_, e) => details.MaxHeight = Math.Max(80, e.NewSize.Height * 0.45);

        Grid.SetRow(buttons, 4);
        pane.Children.Add(buttons);

        dock.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        dock.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        dock.Children.Add(splitter);
        Grid.SetColumn(pane, 1);
        dock.Children.Add(pane);
    }

    // MARK: following the window

    private void OnAreaSizeChanged(object sender, SizeChangedEventArgs e) => Request();

    private void RowsInvalidated()
    {
        queue.TryEnqueue(() => { rowsSignature = ""; if (!disposed && !window.IsClosed) Request(); });
    }

    /// <summary>Looks again at everything on the next turn (once, however many things changed).</summary>
    public void Request()
    {
        if (queued || disposed) return;
        queued = true;
        queue.TryEnqueue(DispatcherQueuePriority.Normal, () =>
        {
            queued = false;
            if (!disposed && !window.IsClosed) Sync();
        });
    }

    private double AreaWidth => window.ContentArea?.ActualWidth ?? 0;

    private double ContentMinimum()
    {
        var tab = window.Model.ActiveTab;
        var panes = tab.Panes.Count <= 1 ? 0 : SplitMetrics.MinimumSize(tab.Shape, SplitPanel.Divider).Width;
        return Math.Max(PreviewWidth.ContentMinimum, panes);
    }

    private (bool Hides, bool Overridden) ViewFacts()
    {
        var active = window.Model.ActivePane;
        var hides = active.IsSuperDrop || window.Registry.Views[active.ViewMode]?.HidesPreviewPane == true; // the map has no selection to describe
        var context = new PaneContext(window, active.Id);
        return (hides, window.Registry.PaneOverrides.Items.Any(o => o.Matches(context)));
    }

    /// <summary>Is there room beside the panes? Before the first layout (no width yet) the answer is yes.</summary>
    public bool HasRoom => AreaWidth <= 0 || PreviewWidth.HasRoom(AreaWidth, PreviewWidth.RoomNeeded(ContentMinimum()), paneIsOut: !hadRoom);

    private bool ComputeShown(PreviewSettings settings)
    {
        var (hides, overridden) = ViewFacts();
        var room = HasRoom;
        hadRoom = room;
        if (AreaWidth <= 0 && !shown) return false; // not laid out (a tab nobody sees): no work until it is
        // a tab with a terminal: the pane stays away unless it was asked for here
        var wished = window.Model.ActiveTab.HasTerminal ? window.PreviewWithTerminal : settings.Visible;
        return PreviewPaneRules.IsShown(wished, hides, overridden, room);
    }

    // MARK: the pane follows its selection

    private void Sync()
    {
        syncs++;
        var settings = PreviewStore.Get(window.Services);
        var now = ComputeShown(settings);
        if (now != shown)
        {
            shown = now;
            dock.Visibility = shown ? Visibility.Visible : Visibility.Collapsed;
            if (!shown)
            {
                HandBackKeyboard(() => Release());
                return;
            }
        }
        if (!shown) return;
        ApplyWidth(settings);

        var active = window.Model.ActivePane;
        selection = window.Model.SelectedEntries(active.Id);
        target = PreviewTarget.For(selection.Count);
        switch (target)
        {
            case PreviewTargetKind.Single:
                subject = selection[0];
                ShowFile(subject);
                break;
            case PreviewTargetKind.Multiple:
                subject = null;
                Show("multiple", null, _ => new CardRenderer(window, selection.Take(3).ToList()));
                break;
            default:
                ShowFolder(active);
                break;
        }
        RefreshText();
    }

    private void ShowFile(FileEntry entry)
    {
        var contributions = window.Registry.PreviewRenderers.Items;
        var scores = contributions.Select(c => Safe(() => c.Match(entry))).ToList();
        var best = PreviewMatch.Best(scores);
        var id = best is { } i ? contributions[i].Id : "card";
        var step = PreviewRendererLifetime.Decide(renderer != null && rendererId == id && rendererEntry?.Path == entry.Path, rendererEntry, entry);
        switch (step)
        {
            case PreviewRendererLifetime.Step.Keep:
                return;
            case PreviewRendererLifetime.Step.Refresh when renderer != null && Safe(() => renderer.Update(entry) ? 1 : 0) == 1:
                rendererEntry = entry;
                return;
        }
        Show(id, entry, _ =>
        {
            if (best is { } index)
            {
                try { return contributions[index].Make(new PreviewRendererContext(window, entry)); }
                catch (Exception error) { window.Services.Log.Write($"preview renderer {id} failed: {error.Message}"); }
            }
            return new CardRenderer(window, [entry]);
        });
    }

    private void ShowFolder(PaneState active)
    {
        subject = folderEntry != null && folderEntryPath == active.Path ? folderEntry : FolderStandIn(active.Path);
        if (folderEntryPath != active.Path)
        {
            folderEntryPath = active.Path;
            folderEntry = null;
            var asked = ++generation;
            var path = active.Path;
            _ = Task.Run(() => ReadFolder(path)).ContinueWith(done =>
            {
                queue.TryEnqueue(() =>
                {
                    if (disposed || window.IsClosed || asked != generation || folderEntryPath != path) return;
                    folderEntry = done.Result;
                    rowsSignature = "";
                    Request();
                });
            }, TaskScheduler.Default);
        }
        var current = subject;
        if (renderer == null || rendererId != "folder" || rendererEntry?.Path != current.Path)
            Show("folder", current, _ => new CardRenderer(window, [current]));
        else rendererEntry = current;
    }

    private static FileEntry FolderStandIn(string path) => new()
    {
        Path = path, Name = NameOf(path), IsDirectory = true, Kind = PathUtil.IsRoot(path) ? "Local Disk" : "File folder",
    };

    private static string NameOf(string path) => PathUtil.IsRoot(path) ? path : PathUtil.Name(path);

    private static FileEntry ReadFolder(string path)
    {
        var plain = FolderStandIn(path);
        try
        {
            var info = new DirectoryInfo(PathUtil.ForApi(path));
            return plain with { Created = info.CreationTimeUtc, Modified = info.LastWriteTimeUtc };
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException) { return plain; }
    }

    private void Show(string id, FileEntry? entry, Func<FileEntry?, IPreviewRenderer> make)
    {
        Release();
        var created = make(entry);
        renderer = created;
        rendererId = id;
        rendererEntry = entry;
        content.Children.Add(created.Element);
    }

    private void Release()
    {
        if (renderer == null) return;
        var old = renderer;
        renderer = null;
        rendererId = null;
        rendererEntry = null;
        content.Children.Clear();
        try { old.Dispose(); }
        catch (Exception error) { window.Services.Log.Write($"preview renderer dispose failed: {error.Message}"); }
    }

    private static T Safe<T>(Func<T> ask) where T : struct
    {
        try { return ask(); }
        catch (Exception) { return default; }
    }

    /// <summary>What had the keyboard in the pane goes away: the active pane's view gets it (the keyboard is never left with nobody).</summary>
    private void HandBackKeyboard(Action thenRelease)
    {
        var had = window.Root?.XamlRoot is { } root && FocusManager.GetFocusedElement(root) is DependencyObject focused && IsInside(focused);
        thenRelease();
        if (had) window.FocusActivePane?.Invoke();
    }

    private bool IsInside(DependencyObject element)
    {
        for (var at = element; at != null; at = VisualTreeHelper.GetParent(at))
            if (ReferenceEquals(at, dock)) return true;
        return false;
    }

    // MARK: the title, rows, sections and buttons

    private int? CountOf(FileEntry entry)
    {
        var active = window.Model.ActivePane;
        if (target == PreviewTargetKind.Folder && active.Search == null && PathUtil.Same(entry.Path, active.Path))
            return window.Model.Entries(active.Id).Entries.Count; // live, from the pane's own listing
        if (counts.TryGetValue(entry.Path, out var known)) return known;
        counts[entry.Path] = null;
        var path = entry.Path;
        _ = Task.Run(() => FolderItemCounter.Count(path)).ContinueWith(done =>
            queue.TryEnqueue(() =>
            {
                if (disposed || window.IsClosed) return;
                counts[path] = done.Result;
                rowsSignature = "";
                Request();
            }), TaskScheduler.Default);
        return null;
    }

    private void RefreshText()
    {
        if (target == PreviewTargetKind.Multiple)
        {
            var sum = PreviewSelectionSize.Of(selection);
            var (name, detail) = PreviewText.Multiple(selection.Count, sum.FilesSize, sum.HasFolders);
            SetText(name, detail);
            SetRows([]);
            SetSections(null);
            SetButtons();
            return;
        }
        var entry = subject!;
        var count = entry.IsDirectory ? CountOf(entry) : null;
        SetText(entry.Name.Length > 0 ? entry.Name : entry.Path, PreviewText.Subtitle(entry.Kind, entry.IsDirectory, entry.Size, count));
        var merged = InfoRowMerge.Merge(window.Registry.PreviewInfoRows.Items
            .Select(r => new InfoRowCandidate<PreviewRowValue>(r.Label, r.Order, r.Priority, Safe(r, entry))).ToList());
        SetRows(merged);
        SetSections(entry);
        SetButtons();
    }

    private static PreviewRowValue? Safe(PreviewInfoRowContribution row, FileEntry entry)
    {
        try { return row.Value(entry); }
        catch (Exception) { return null; }
    }

    private void SetText(string name, string detail)
    {
        if (title.Text != name) title.Text = name;
        if (subtitle.Text != detail) subtitle.Text = detail;
    }

    private void SetRows(IReadOnlyList<(string Label, PreviewRowValue Value)> merged)
    {
        var signature = string.Join("\n", merged.Select(r => r.Label + "\t" + r.Value));
        if (signature == rowsSignature) return;
        rowsSignature = signature;
        rows.Children.Clear();
        rowTexts = [];
        foreach (var (label, value) in merged)
        {
            var row = new Grid { ColumnSpacing = 8 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(76) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var name = new TextBlock { Text = label, Opacity = 0.7 };
            row.Children.Add(name);
            FrameworkElement shownValue;
            string text;
            switch (value)
            {
                case PreviewRowValue.FolderLink link:
                    text = link.Folder;
                    var button = new HyperlinkButton
                    {
                        Content = new TextBlock { Text = text, TextTrimming = TextTrimming.CharacterEllipsis },
                        Padding = new Thickness(0), MinHeight = 0, HorizontalAlignment = HorizontalAlignment.Left,
                    };
                    ToolTipService.SetToolTip(button, "Show this folder");
                    button.Click += (_, _) => _ = window.Model.NavigateAsync(window.Model.ActivePane.Id, link.Folder, link.Select == null ? null : [link.Select]);
                    shownValue = button;
                    break;
                case PreviewRowValue.Text plain:
                    text = plain.Value;
                    shownValue = new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
                    break;
                default:
                    continue;
            }
            Grid.SetColumn(shownValue, 1);
            row.Children.Add(shownValue);
            AutomationProperties.SetAutomationId(shownValue, "preview.row:" + label);
            AutomationProperties.SetName(shownValue, text);
            rows.Children.Add(row);
            rowTexts.Add((label, text));
        }
    }

    private void SetSections(FileEntry? entry)
    {
        var wanted = entry == null ? [] : window.Registry.PreviewSections.Items.Where(s => s.When?.Invoke(entry) ?? true).ToList();
        var signature = entry?.Path + "|" + string.Join(",", wanted.Select(s => s.Id));
        if (signature == sectionsSignature) return;
        sectionsSignature = signature;
        sections.Children.Clear();
        foreach (var section in wanted)
        {
            try { sections.Children.Add(section.Create(window, entry!)); }
            catch (Exception error) { window.Services.Log.Write($"preview section {section.Id} failed: {error.Message}"); }
        }
    }

    private PreviewActionContext ActionContext() =>
        new(window, window.Model.ActivePane.Id, target == PreviewTargetKind.Folder ? [] : selection, subject);

    private IReadOnlyList<PreviewActionContribution> ActionsOf(PreviewActionPlacement placement)
    {
        var context = ActionContext();
        return window.Registry.PreviewActions.Items.Where(a => a.Placement == placement && (a.When?.Invoke(context) ?? true)).ToList();
    }

    private void SetButtons()
    {
        var bar = ActionsOf(PreviewActionPlacement.Button);
        var more = ActionsOf(PreviewActionPlacement.More);
        var header = ActionsOf(PreviewActionPlacement.Header);
        var signature = string.Join(",", bar.Concat(more).Concat(header).Select(a => a.Id)) + "|" + target;
        if (signature == buttonsSignature) return;
        buttonsSignature = signature;
        buttons.Children.Clear();
        headerButtons.Children.Clear();
        foreach (var action in bar)
        {
            var button = new Button { Content = action.Title };
            AutomationProperties.SetAutomationId(button, "preview.action:" + action.Id);
            AutomationProperties.SetName(button, action.Title);
            button.Click += (_, _) => _ = RunAsync(action);
            buttons.Children.Add(button);
        }
        if (more.Count > 0)
        {
            var flyout = new MenuFlyout();
            foreach (var action in more)
            {
                var item = new MenuFlyoutItem { Text = action.Title };
                AutomationProperties.SetAutomationId(item, "preview.more:" + action.Id);
                item.Click += (_, _) => _ = RunAsync(action);
                flyout.Items.Add(item);
            }
            var button = new Button { Content = "More…", Flyout = flyout };
            AutomationProperties.SetAutomationId(button, "preview.more");
            AutomationProperties.SetName(button, "More…");
            buttons.Children.Add(button);
        }
        foreach (var action in header)
        {
            var button = new Button
            {
                Content = new FontIcon { Glyph = action.Glyph ?? "\uE712", FontSize = 14 },
                Padding = new Thickness(6), Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), BorderThickness = new Thickness(0),
            };
            ToolTipService.SetToolTip(button, action.Title);
            AutomationProperties.SetAutomationId(button, "preview.header:" + action.Id);
            AutomationProperties.SetName(button, action.Title);
            button.Click += (_, _) => _ = RunAsync(action);
            headerButtons.Children.Add(button);
        }
    }

    /// <summary>Runs a pane action by id (the buttons, and the driver).</summary>
    public async Task RunAsync(PreviewActionContribution action)
    {
        try { await action.Run(ActionContext()); }
        catch (Exception error) { window.Services.Log.Write($"preview action {action.Id} failed: {error.Message}"); }
    }

    // MARK: width

    private void ApplyWidth(PreviewSettings settings)
    {
        var area = AreaWidth;
        var available = area > 0 ? area - ContentMinimum() - SplitterWidth : PreviewWidth.Maximum;
        var next = dragWidth ?? PreviewWidth.Resolved(settings.Width, area > 0 ? area : 1400, window.Model.ActiveTab.Panes.Count, available);
        width = next;
        if (Math.Abs(pane.Width - next) > 0.5 || double.IsNaN(pane.Width)) pane.Width = next;
    }

    private void WireSplitter()
    {
        splitter.PointerPressed += (_, e) =>
        {
            if (!e.GetCurrentPoint(splitter).Properties.IsLeftButtonPressed) return;
            splitter.CapturePointer(e.Pointer);
            dragging = true;
            dragStartX = e.GetCurrentPoint(window.ContentArea).Position.X;
            dragStartWidth = width;
            e.Handled = true;
        };
        splitter.PointerMoved += (_, e) =>
        {
            if (!dragging) return;
            var proposed = dragStartWidth - (e.GetCurrentPoint(window.ContentArea).Position.X - dragStartX);
            var available = AreaWidth - ContentMinimum() - SplitterWidth;
            dragWidth = PreviewWidth.Clamp(proposed, available);
            ApplyWidth(PreviewStore.Get(window.Services));
            closing = proposed < PreviewWidth.Minimum - PreviewWidth.CloseDrag;
            pane.Opacity = closing ? 0.5 : 1;
        };
        splitter.PointerReleased += (_, e) => EndDrag(e.Pointer);
        splitter.PointerCaptureLost += (_, _) => EndDrag(null);
        splitter.DoubleTapped += (_, e) =>
        {
            var settings = PreviewStore.Get(window.Services);
            PreviewStore.Set(window.Services, settings with { Width = null });
            e.Handled = true;
        };
        splitter.KeyDown += (_, e) =>
        {
            var step = e.Key switch { Windows.System.VirtualKey.Left => 12.0, Windows.System.VirtualKey.Right => -12.0, _ => 0 };
            if (step == 0) return;
            e.Handled = true;
            var settings = PreviewStore.Get(window.Services);
            PreviewStore.Set(window.Services, settings with { Width = PreviewWidth.Clamp(width + step, AreaWidth - ContentMinimum() - SplitterWidth) });
        };
    }

    private bool closing;

    private void EndDrag(Pointer? pointer)
    {
        if (!dragging) return;
        dragging = false;
        if (pointer != null) splitter.ReleasePointerCapture(pointer);
        pane.Opacity = 1;
        var chosen = dragWidth;
        dragWidth = null;
        var settings = PreviewStore.Get(window.Services);
        // dragging the edge past the minimum closes the pane, as Alt+P does; a drag that closes it saves no width
        if (closing) PreviewStore.Set(window.Services, settings with { Visible = false });
        else if (chosen is { } w) PreviewStore.Set(window.Services, settings with { Width = w });
        closing = false;
    }

    // MARK: for the test driver

    public object Describe()
    {
        var settings = PreviewStore.Get(window.Services);
        var (hides, overridden) = ViewFacts();
        return new
        {
            shown,
            userWants = settings.Visible,
            savedWidth = settings.Width,
            width = shown ? Math.Round(pane.ActualWidth, 1) : 0,
            target = shown ? target.ToString().ToLowerInvariant() : "none",
            title = shown ? title.Text : null,
            subtitle = shown ? subtitle.Text : null,
            rows = shown ? rowTexts.Select(r => new { label = r.Label, value = r.Value }).ToList() : [],
            renderer = shown ? rendererId : null,
            rendererState = shown ? renderer?.TestState : null,
            actions = shown ? new[] { PreviewActionPlacement.Button, PreviewActionPlacement.More, PreviewActionPlacement.Header }
                .SelectMany(p => ActionsOf(p).Select(a => new { id = a.Id, placement = p.ToString().ToLowerInvariant(), title = a.Title })).ToList() : [],
            hasRoom = HasRoom,
            roomNeeded = PreviewWidth.RoomNeeded(ContentMinimum()),
            areaWidth = Math.Round(AreaWidth, 1),
            viewHidesPreview = hides,
            overridden,
            syncs,
            dockLeft = shown ? Math.Round(dock.TransformToVisual(window.ContentArea).TransformPoint(new Windows.Foundation.Point(0, 0)).X, 1) : (double?)null,
        };
    }

    public Task RunActionAsync(string id) =>
        window.Registry.PreviewActions[id] is { } action ? RunAsync(action) : Task.CompletedTask;
}
