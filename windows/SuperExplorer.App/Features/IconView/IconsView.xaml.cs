using System.Diagnostics;
using System.Globalization;
using System.Runtime.CompilerServices;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Data;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.DetailsList;
using SuperExplorer.App.Features.FileOps;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.Foundation;
using Windows.System;
using Windows.UI.Core;

namespace SuperExplorer.App.Features.IconView;

/// <summary>
/// The icons of one pane, with thumbnails. The tiles mirror the pane's entries; only those on screen have pictures, and a tile that
/// scrolls away cancels what it asked for. The order is the folder's remembered sort, the same as the details view's.
/// </summary>
public sealed partial class IconsView : UserControl, IRenameableView, IScrollStateful, IMarqueeHost
{
    private const int BackgroundThreshold = 3_000;
    private static readonly ConditionalWeakTable<WindowContext, IconsView> current = [];

    private readonly PaneContext context;
    private readonly Marquee marquee;
    private readonly TileGridView grid;
    /// <summary>The tiles a container shows now.</summary>
    private readonly HashSet<TileItem> realized = [];
    private readonly TextBlock measure = new()
    {
        FontSize = 12, LineHeight = 16, LineStackingStrategy = LineStackingStrategy.BlockLineHeight, TextWrapping = TextWrapping.Wrap,
    };

    /// <summary>Tiles that got a container and have not asked for their pictures yet.</summary>
    private readonly List<TileItem> waiting = [];
    private IconGridMetrics metrics;
    private TileList tiles = [];
    private IReadOnlyList<FileEntry> shown = [], requested = [];
    private IndexRanges selected = IndexRanges.Empty;
    private ScrollViewer? scroller;
    private ScrollState? pendingScroll;
    private string? folder, shownFolder;
    private SortSpec shownSort;
    private int ticket;
    private bool applying, pushing, telling, shiftWasDown, wantsFocus, subscribed;

    public IconsView(PaneContext context)
    {
        this.context = context;
        InitializeComponent();
        grid = Grid_;
        metrics = new IconGridMetrics(IconViewState.IconSize(context.Window));
        grid.AddHandler(PointerReleasedEvent, new PointerEventHandler(OnShiftClick), true);
        marquee = new Marquee(grid, Band, this);
        Features.DragDrop.ViewDrops.Attach(context, grid, marquee, item => (item as TileItem)?.Entry);
        grid.ContainerContentChanging += OnContainer;
        grid.SelectionChanged += (_, _) => OnSelectionAsked();
        grid.DoubleTapped += OnDoubleTapped;
        grid.Activated += Open;
        grid.PreviewKeyDown += OnKeyDown;
        Features.TypeSelect.TypeSelector.Attach(grid, context.Window, new Features.TypeSelect.TypeSelectHost(
            () => tiles.Count, i => tiles[i].ShownName, () => System.Runtime.CompilerServices.RuntimeHelpers.GetHashCode(shown), TypeSelectTile));
        // the tiles flow anew: a name being edited follows its tile
        grid.SizeChanged += (_, _) => DispatcherQueue.TryEnqueue(() => Scrolled?.Invoke());
        current.AddOrUpdate(context.Window, this);
        if (context.Window.Services.Environment.IsE2E)
        {
            StallMonitor.Start(DispatcherQueue, context.Window.Services.Log);
            AddTestSeam();
        }

        Subscribe();
        Loaded += (_, _) =>
        {
            Subscribe();
            Show();
            if (wantsFocus) FocusContent();
        };
        Unloaded += (_, _) =>
        {
            Unsubscribe();
            foreach (var tile in realized) tile.Release();
            realized.Clear();
        };
        Show();
    }

    public FrameworkElement Element => this;

    private void Subscribe()
    {
        if (subscribed) return;
        subscribed = true;
        context.Window.Model.PaneChanged += OnPaneChanged;
        context.Window.Model.SelectionChanged += OnModelSelection;
        IconViewState.IconSizeChanged += OnIconSize;
        CutMarks.Changed += OnCutChanged;
        Services.PreferencesStore.NamesChanged += OnNamesChanged;
        Tags.TagStore.For(context.Window.Services).Changed += OnTagsChanged;
        RenameViews.Register(context, this);
    }

    /// <summary>The way names are written changed: the tiles on screen write theirs again.</summary>
    private void OnNamesChanged()
    {
        foreach (var tile in realized.ToList())
            if (grid.ContainerFromItem(tile) is SelectorItem container) Configure(container, tile);
    }

    /// <summary>Tags were read or written: the tiles on screen draw their dots again.</summary>
    private void OnTagsChanged(IReadOnlyCollection<string> paths)
    {
        var some = paths.Count > 0 ? new HashSet<string>(paths, PathUtil.Comparer) : null;
        foreach (var tile in realized.ToList())
            if ((some == null || some.Contains(PathUtil.Normalize(tile.Entry.Path))) && grid.ContainerFromItem(tile) is SelectorItem container)
                Configure(container, tile);
    }

    private void Unsubscribe()
    {
        if (!subscribed) return;
        subscribed = false;
        context.Window.Model.PaneChanged -= OnPaneChanged;
        context.Window.Model.SelectionChanged -= OnModelSelection;
        IconViewState.IconSizeChanged -= OnIconSize;
        CutMarks.Changed -= OnCutChanged;
        Services.PreferencesStore.NamesChanged -= OnNamesChanged;
        Tags.TagStore.For(context.Window.Services).Changed -= OnTagsChanged;
        RenameViews.Unregister(context, this);
    }

    public void FocusContent()
    {
        IsTabStop = tiles.Count == 0;
        var taken = tiles.Count == 0 ? Focus(FocusState.Programmatic) : grid.Focus(FocusState.Programmatic);
        wantsFocus = !taken;
    }

    private bool HasFocus()
    {
        if (XamlRoot == null) return false;
        for (var at = FocusManager.GetFocusedElement(XamlRoot) as DependencyObject; at != null; at = VisualTreeHelper.GetParent(at))
            if (ReferenceEquals(at, this)) return true;
        return false;
    }

    // MARK: following the model

    private void OnPaneChanged(PaneId id)
    {
        if (id == context.PaneId && context.Pane.ViewMode == "icon") Show();
    }

    private void Show()
    {
        var pane = context.Pane;
        if (folder == null || !PathUtil.Same(folder, pane.Path))
        {
            folder = pane.Path;
            pendingScroll = null;
            ListPreferences.Arrive(context.Window, context.PaneId); // the folder's remembered sort
        }
        var entries = context.Entries;
        Empty.Visibility = entries.State == LoadState.Loaded && entries.Entries.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        if (pane.TaggedFiles != null) Empty.Text = Tags.TagPanes.For(context.Window).Notice(context.PaneId) ?? "No files are tagged.";
        else if (pane.Search == null) Empty.Text = "This folder is empty.";
        if (!ReferenceEquals(requested, entries.Entries)) _ = ShowTilesAsync(entries.Entries);
        else TryRestoreScroll();
    }

    private async Task ShowTilesAsync(IReadOnlyList<FileEntry> next)
    {
        requested = next;
        var mine = ++ticket;
        if (tiles.Count == 0 || next.Count == 0 || !PathUtil.Same(shownFolder, folder))
        {
            Reset(next);
            return;
        }
        var old = shown;
        var diff = old.Count + next.Count <= BackgroundThreshold
            ? ListDiff.Between(old, next)
            : await Task.Run(() => ListDiff.Between(old, next));
        if (mine != ticket) return;
        if (diff == null) Reset(next);
        else Apply(next, diff);
    }

    private void Reset(IReadOnlyList<FileEntry> next)
    {
        var takeFocus = wantsFocus || HasFocus();
        var sameFolder = PathUtil.Same(shownFolder, folder);
        if (telling && sameFolder)
        {
            telling = false;
            Tell();
        }
        telling = false;
        var stay = sameFolder && shownSort == context.Pane.Sort && pendingScroll == null ? SaveScrollState() : null;
        var clock = Stopwatch.StartNew();
        var made = new TileList(next.Select(e => new TileItem(e)));
        if (made.Count == 0 && takeFocus)
        {
            tiles = made;
            FocusContent();
        }
        foreach (var tile in realized) tile.Release();
        realized.Clear();
        waiting.Clear();
        applying = true;
        tiles.SelectionAsked -= OnSelectionAsked;
        tiles = made;
        tiles.SelectionAsked += OnSelectionAsked;
        shown = next;
        shownFolder = folder;
        shownSort = context.Pane.Sort;
        tiles.Preselect(ModelTiles());
        grid.ItemsSource = tiles;
        applying = false;
        selected = ReadSelection();
        if (tiles.Count == 0) return;

        grid.UpdateLayout();
        SizePanel();
        if (pendingScroll != null) TryRestoreScroll();
        else if (stay != null) Scroll(stay);
        else if (!selected.IsEmpty) grid.ScrollIntoView(tiles[selected.Ranges[0].First]);
        else Scroller?.ChangeView(null, 0, null, true);
        if (takeFocus) FocusContent();
        context.Window.Services.Log.Write($"icons shown {tiles.Count} tiles in {clock.ElapsedMilliseconds} ms");
    }

    private void Apply(IReadOnlyList<FileEntry> next, ListDiff diff)
    {
        var takeFocus = HasFocus();
        var unheard = telling;
        telling = false;
        applying = true;
        for (var i = diff.Removed.Count - 1; i >= 0; i--)
        {
            tiles[diff.Removed[i]].Release();
            realized.Remove(tiles[diff.Removed[i]]);
            tiles.RemoveAt(diff.Removed[i]);
        }
        foreach (var i in diff.Inserted) tiles.Insert(i, new TileItem(next[i]));
        foreach (var i in diff.Changed)
        {
            tiles[i].Update(next[i]);
            if (realized.Contains(tiles[i])) Load(tiles[i]);
        }
        shown = next;
        if (!unheard) ShowRanges(ModelTiles());
        applying = false;
        selected = ReadSelection();
        if (unheard) Tell();
        if (!diff.IsEmpty)
        {
            if (takeFocus && tiles.Count == 0) FocusContent();
            grid.UpdateLayout();
            if (takeFocus && !HasFocus()) FocusContent();
        }
        TryRestoreScroll();
    }

    // MARK: tiles

    private void OnContainer(ListViewBase sender, ContainerContentChangingEventArgs args)
    {
        if (args.Item is not TileItem tile) return;
        if (args.InRecycleQueue)
        {
            tile.Release();
            realized.Remove(tile);
            return;
        }
        realized.Add(tile);
        tile.IsCut = CutMarks.Contains(tile.Entry.Path);
        Configure((SelectorItem)args.ItemContainer, tile);
        if (waiting.Count == 0) DispatcherQueue.TryEnqueue(LoadWaiting);
        waiting.Add(tile);
    }

    /// <summary>
    /// The newest request is served first, and the grid makes tiles beyond the screen after those on it: ask for those first, then
    /// for the ones the user sees, the top left one last of all.
    /// </summary>
    private void LoadWaiting()
    {
        var panel = grid.ItemsPanelRoot as ItemsWrapGrid;
        int first = panel?.FirstVisibleIndex ?? 0, last = panel?.LastVisibleIndex ?? -1;
        var batch = waiting.Where(realized.Contains).Distinct()
            .Select(tile => (Tile: tile, Index: grid.ContainerFromItem(tile) is { } container ? grid.IndexFromContainer(container) : -1))
            .Where(t => t.Index >= 0)
            .OrderBy(t => t.Index >= first && t.Index <= last).ThenByDescending(t => t.Index).ToList();
        waiting.Clear();
        foreach (var (tile, _) in batch) Load(tile);
    }

    /// <summary>Gives a container the size of a cell and the tile its name cut to fit.</summary>
    private void Configure(SelectorItem container, TileItem tile)
    {
        AutomationProperties.SetAutomationId(container, "entry:" + tile.Entry.Path);
        AutomationProperties.SetName(container, tile.Name);
        if (container.ContentTemplateRoot is not StackPanel cell) return;
        cell.Width = metrics.TileWidth;
        cell.Height = metrics.TileHeight;
        if (cell.FindName("Box") is Grid box) box.Width = box.Height = metrics.IconSize;
        if (cell.FindName("InfoText") is TextBlock info)
        {
            // the dots take their place from the width of the size
            var dots = cell.FindName("TagDots") as Tags.TagDotsStrip;
            dots?.Show(Tags.TagStore.For(context.Window.Services).Look(tile.Entry.Path));
            var taken = dots is { Visibility: Visibility.Visible } ? dots.Width + 4 : 0;
            info.Width = Math.Max(16, metrics.LabelWidth - taken);
            if (cell.FindName("InfoRow") is StackPanel infoRow) infoRow.Width = metrics.LabelWidth;
        }
        var width = metrics.LabelWidth;
        if (cell.FindName("NameText") is TextBlock name) name.Width = width;
        tile.DisplayName = NameFitting.Fit(tile.ShownName, 2, text =>
        {
            measure.Text = text;
            measure.Measure(new Size(width, double.PositiveInfinity));
            return (int)Math.Round(measure.DesiredSize.Height / measure.LineHeight);
        });
        // the whole name, for one that is cut
        ToolTipService.SetToolTip(container, tile.DisplayName == tile.Name ? null : tile.Name); // the whole name, with its extension
        AutomationProperties.SetHelpText(container, tile.Info);
    }

    private double ScreenScale => XamlRoot?.RasterizationScale ?? 1;

    /// <summary>The pixels a picture is asked for: the bucket of the icon size, on this screen.</summary>
    private int Pixels => (int)Math.Round(ThumbnailSizing.Bucket(metrics.IconSize) * ScreenScale);

    private void Load(TileItem tile)
    {
        tile.Loading?.Cancel();
        var loading = tile.Loading = new CancellationTokenSource();
        _ = LoadPictureAsync(tile, Pixels, loading.Token);
        if (tile.Entry.IsDirectory) _ = CountAsync(tile, loading.Token);
    }

    private async Task LoadPictureAsync(TileItem tile, int pixels, CancellationToken cancellation)
    {
        try
        {
            var entry = tile.Entry;
            var scale = ScreenScale;
            var service = IconViewState.Thumbnails(context.Window);
            var thumbnail = service.ThumbnailAsync(entry, pixels, cancellation);
            // the icon stands in until the thumbnail is there; one that is up already (another size) stays
            if (!thumbnail.IsCompleted && tile.Picture == null)
            {
                var icon = await IconViewState.IconAsync(context.Window, entry, pixels, cancellation);
                if (cancellation.IsCancellationRequested) return;
                if (tile.Picture == null) tile.Picture = icon;
            }
            var made = await thumbnail;
            if (cancellation.IsCancellationRequested) return;
            if (made != null)
            {
                tile.PictureLimit = Math.Max(made.Width, made.Height) / scale;
                tile.Picture = IconViewState.Bitmap(made);
                tile.PicturePixels = (made.Width, made.Height);
                tile.HasThumbnail = true;
                return;
            }
            var own = await IconViewState.IconAsync(context.Window, entry, pixels, cancellation);
            if (cancellation.IsCancellationRequested) return;
            tile.PictureLimit = double.PositiveInfinity;
            tile.Picture = own;
            tile.HasThumbnail = false;
        }
        catch (OperationCanceledException) { }
        catch (Exception error) { context.Window.Services.Log.Write($"no picture for {tile.Entry.Path}: {error.Message}"); }
    }

    private async Task CountAsync(TileItem tile, CancellationToken cancellation)
    {
        try
        {
            var count = await IconViewState.CountAsync(tile.Entry.Path, cancellation);
            if (cancellation.IsCancellationRequested) return;
            tile.Info = count is { } items ? Formatting.ItemCount(items) : "";
            if (grid.ContainerFromItem(tile) is SelectorItem container) AutomationProperties.SetHelpText(container, tile.Info);
        }
        catch (OperationCanceledException) { }
    }

    private void OnIconSize()
    {
        var next = new IconGridMetrics(IconViewState.IconSize(context.Window));
        if (next.IconSize == metrics.IconSize) return;
        var anchor = SaveScrollState();
        metrics = next;
        SizePanel();
        foreach (var tile in realized.ToList())
            if (grid.ContainerFromItem(tile) is SelectorItem container)
            {
                Configure(container, tile);
                Load(tile);
            }
        if (anchor != null)
        {
            grid.UpdateLayout();
            Scroll(anchor);
        }
        DispatcherQueue.TryEnqueue(() => Scrolled?.Invoke());
    }

    private void SizePanel()
    {
        if (grid.ItemsPanelRoot is not ItemsWrapGrid panel) return;
        panel.ItemWidth = metrics.CellWidth;
        panel.ItemHeight = metrics.CellHeight;
    }

    // MARK: where the tiles are

    private int Columns => metrics.Columns(grid.ItemsPanelRoot?.ActualWidth ?? grid.ActualWidth);

    /// <summary>Where the first cell is, in the grid's content coordinates (the scrolling undone).</summary>
    private Point Origin
    {
        get
        {
            if (grid.ItemsPanelRoot is not { } panel || Scroller is not { } viewer) return new Point(0, 0);
            var at = panel.TransformToVisual(grid).TransformPoint(new Point(0, 0));
            return new Point(at.X + viewer.HorizontalOffset, at.Y + viewer.VerticalOffset);
        }
    }

    // MARK: selection

    public IndexRanges ReadSelection() => tiles.Selected;

    private void ShowRanges(IndexRanges target)
    {
        var now = ReadSelection();
        foreach (var range in now.Except(target).Ranges) grid.DeselectRange(new ItemIndexRange(range.First, (uint)range.Length));
        foreach (var range in target.Except(now).Ranges) grid.SelectRange(new ItemIndexRange(range.First, (uint)range.Length));
    }

    private IndexRanges ModelTiles()
    {
        var selection = context.Pane.Selection;
        if (selection.Count == 0 || shown.Count == 0) return IndexRanges.Empty;
        var wanted = new HashSet<string>(selection, PathUtil.Comparer);
        var ranges = new List<RowRange>();
        for (var i = 0; i < shown.Count; i++)
        {
            if (!wanted.Contains(shown[i].Path)) continue;
            if (ranges.Count > 0 && ranges[^1].Last == i - 1) ranges[^1] = ranges[^1] with { Last = i };
            else ranges.Add(new RowRange(i, i));
        }
        return IndexRanges.Of(ranges);
    }

    /// <summary>One click is several changes: the model hears once, when they are all made.</summary>
    private void OnSelectionAsked()
    {
        if (applying) return;
        shiftWasDown = IsDown(VirtualKey.Shift);
        if (telling) return;
        telling = DispatcherQueue.TryEnqueue(() =>
        {
            if (!telling) return;
            telling = false;
            Tell();
        });
    }

    private void Tell()
    {
        var now = ReadSelection();
        var paths = new string[now.Count];
        var at = 0;
        foreach (var i in now.Indices()) paths[at++] = tiles[i].Entry.Path;
        var anchor = RowSelection.Anchor(selected, now, AnchorTile(), shiftWasDown);
        selected = now;
        pushing = true;
        context.Window.Model.SetListedSelection(context.PaneId, paths, anchor is { } a ? tiles[a].Entry.Path : null);
        pushing = false;
    }

    private void OnModelSelection(PaneId id)
    {
        if (id != context.PaneId || pushing || applying) return;
        telling = false;
        applying = true;
        ShowRanges(ModelTiles());
        applying = false;
        selected = ReadSelection();
    }

    private int? AnchorTile()
    {
        if (context.Pane.Anchor is not { } anchor) return null;
        for (var i = 0; i < shown.Count; i++)
            if (PathUtil.Comparer.Equals(shown[i].Path, anchor)) return i;
        return null;
    }

    private int? TileOf(DependencyObject? element)
    {
        for (var at = element; at != null && !ReferenceEquals(at, grid); at = VisualTreeHelper.GetParent(at))
            if (at is GridViewItem container) return grid.IndexFromContainer(container) is var i && i >= 0 ? i : null;
        return null;
    }

    // The stock grid ADDS a Shift+click's range to what is selected: Explorer (and the Mac) select exactly anchor to click.
    private void OnShiftClick(object sender, PointerRoutedEventArgs args)
    {
        if (!IsDown(VirtualKey.Shift) || IsDown(VirtualKey.Control) || marquee?.IsActive == true
            || args.GetCurrentPoint(grid).Properties.PointerUpdateKind != PointerUpdateKind.LeftButtonReleased) return;
        if (TileOf(args.OriginalSource as DependencyObject) is not { } tile) return;
        var anchor = AnchorTile();
        DispatcherQueue.TryEnqueue(() => SelectFrom(anchor, tile));
    }

    private void SelectFrom(int? anchor, int target)
    {
        if (target >= tiles.Count) return;
        var from = anchor is { } a && a < tiles.Count ? a : target;
        applying = true;
        ShowRanges(IndexRanges.Span(Math.Min(from, target), Math.Max(from, target)));
        applying = false;
        shiftWasDown = true;
        telling = false;
        Tell();
    }

    private void SelectOnly(int tile)
    {
        if (tile < 0 || tile >= tiles.Count) return;
        applying = true;
        ShowRanges(IndexRanges.Rows(tile));
        applying = false;
        shiftWasDown = false;
        telling = false;
        Tell();
    }

    // MARK: keys and opening

    private static bool IsDown(VirtualKey key) => InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down);

    private void OnKeyDown(object sender, KeyRoutedEventArgs args)
    {
        if (args.Key == VirtualKey.Escape && marquee.IsActive)
        {
            marquee.Cancel();
            args.Handled = true;
            return;
        }
        if (IsDown(VirtualKey.Control) || IsDown(VirtualKey.Menu)) return;
        if (args.Key is not (VirtualKey.Left or VirtualKey.Right or VirtualKey.Up or VirtualKey.Down
            or VirtualKey.Home or VirtualKey.End or VirtualKey.PageUp or VirtualKey.PageDown)) return;
        args.Handled = true;
        var focused = XamlRoot == null ? null : TileOf(FocusManager.GetFocusedElement(XamlRoot) as DependencyObject);
        Arrow(args.Key, IsDown(VirtualKey.Shift), focused);
    }

    /// <summary>Arrows move in two dimensions; with Shift the selection runs from the anchor to where they went.</summary>
    private void Arrow(VirtualKey key, bool extend, int? focused)
    {
        if (tiles.Count == 0) return;
        var from = focused ?? (selected.IsEmpty ? null : selected.Ranges[0].First);
        var page = Math.Max(1, (int)((Scroller?.ViewportHeight ?? 0) / metrics.CellHeight)) * Columns;
        var target = key switch
        {
            VirtualKey.Home => 0,
            VirtualKey.End => tiles.Count - 1,
            _ when from is null => 0, // nothing has the keyboard yet: any arrow takes the first tile
            VirtualKey.PageUp => Math.Max(0, from.Value - page),
            VirtualKey.PageDown => Math.Min(tiles.Count - 1, from.Value + page),
            VirtualKey.Left => GridSelection.Move(from.Value, GridDirection.Left, tiles.Count, Columns),
            VirtualKey.Right => GridSelection.Move(from.Value, GridDirection.Right, tiles.Count, Columns),
            VirtualKey.Up => GridSelection.Move(from.Value, GridDirection.Up, tiles.Count, Columns),
            _ => GridSelection.Move(from.Value, GridDirection.Down, tiles.Count, Columns),
        };
        if (extend) SelectFrom(AnchorTile() ?? from ?? target, target);
        else SelectOnly(target);
        grid.ScrollIntoView(tiles[target]);
        grid.UpdateLayout();
        (grid.ContainerFromIndex(target) as Control)?.Focus(FocusState.Keyboard);
    }

    /// <summary>Type to select: this tile alone is selected, in view and with the keyboard.</summary>
    private void TypeSelectTile(int tile)
    {
        SelectOnly(tile);
        grid.ScrollIntoView(tiles[tile]);
        grid.UpdateLayout();
        (grid.ContainerFromIndex(tile) as Control)?.Focus(FocusState.Keyboard);
    }

    private void Open(TileItem tile)
    {
        telling = false;
        context.Window.Model.SetSelection(context.PaneId, [tile.Entry.Path]);
        _ = context.Window.RunAsync("file.open", context.PaneId);
    }

    private void OnDoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        if (TileOf(e.OriginalSource as DependencyObject) is not { } tile || tile >= tiles.Count) return;
        Open(tiles[tile]);
        e.Handled = true;
    }

    // MARK: the selection rectangle

    public ScrollViewer? Scroller
    {
        get
        {
            if (scroller == null && (scroller = Find<ScrollViewer>(grid)) != null) scroller.ViewChanged += (_, _) => Scrolled?.Invoke();
            return scroller;
        }
    }

    private static T? Find<T>(DependencyObject under) where T : DependencyObject
    {
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(under); i++)
        {
            var child = VisualTreeHelper.GetChild(under, i);
            if (child is T found) return found;
            if (Find<T>(child) is { } deeper) return deeper;
        }
        return null;
    }

    int IMarqueeHost.RowCount => tiles.Count;
    double IMarqueeHost.RowHeight => metrics.CellHeight;
    double IMarqueeHost.RowRight => grid.ActualWidth;

    IndexRanges IMarqueeHost.Touched(double fromX, double fromY, double toX, double toY)
    {
        var origin = Origin;
        return metrics.Hits(GridRect.Between(fromX, fromY, toX, toY), tiles.Count, Columns, origin.X, origin.Y);
    }

    void IMarqueeHost.ShowSelection(IndexRanges target) => ShowRanges(target);

    void IMarqueeHost.Selecting(bool on)
    {
        applying = on;
        if (!on) Tell();
    }

    // MARK: cut items and renaming (the Features/FileOps seam)

    private void OnCutChanged()
    {
        foreach (var tile in tiles) tile.IsCut = CutMarks.Contains(tile.Entry.Path);
    }

    public Canvas RenameLayer => Renaming;

    public bool NamesAreCentred => true;

    public event Action? Scrolled;

    private int IndexOf(string path)
    {
        for (var i = 0; i < shown.Count && i < tiles.Count; i++)
            if (PathUtil.Comparer.Equals(shown[i].Path, path)) return i;
        return -1;
    }

    public Rect? LocateName(string path)
    {
        var at = IndexOf(path);
        if (at < 0) return null;
        grid.ScrollIntoView(tiles[at]);
        grid.UpdateLayout();
        _ = Scroller; // a name being edited follows the scrolling
        return NameRect(path);
    }

    public Rect? NameRect(string path)
    {
        var at = IndexOf(path);
        if (at < 0 || grid.ContainerFromIndex(at) is not GridViewItem { ContentTemplateRoot: StackPanel cell }
            || cell.FindName("NameText") is not TextBlock name || name.ActualHeight == 0) return null;
        // its set width, not ActualWidth: a text block reports the width of the text, which is centred in it
        var where = name.TransformToVisual(Renaming).TransformBounds(new Rect(0, 0, name.Width, name.ActualHeight));
        return where.Y + where.Height < 0 || where.Y > Renaming.ActualHeight ? null : where;
    }

    public FileEntry? Neighbour(string path, int step)
    {
        var at = IndexOf(path);
        return at >= 0 && at + step >= 0 && at + step < shown.Count ? shown[at + step] : null;
    }

    public void FocusItem(string path)
    {
        var at = IndexOf(path);
        if (at < 0) return;
        grid.ScrollIntoView(tiles[at]);
        grid.UpdateLayout();
        (grid.ContainerFromIndex(at) as Control)?.Focus(FocusState.Programmatic);
    }

    // MARK: scrolling

    public ScrollState? SaveScrollState()
    {
        if (Scroller is not { } viewer || tiles.Count == 0) return null;
        var row = (int)Math.Max(0, (viewer.VerticalOffset - Origin.Y) / metrics.CellHeight);
        var top = Math.Clamp(row * Columns, 0, tiles.Count - 1);
        var delta = viewer.VerticalOffset - (Origin.Y + row * metrics.CellHeight);
        return new ScrollState("icon", tiles[top].Entry.Path, delta, viewer.VerticalOffset);
    }

    public void RestoreScrollState(ScrollState state)
    {
        if (state.ViewMode != "icon") return;
        pendingScroll = state;
        TryRestoreScroll();
    }

    private void TryRestoreScroll()
    {
        if (pendingScroll is not { } state || tiles.Count == 0 || context.Entries.State != LoadState.Loaded
            || !ReferenceEquals(shown, context.Entries.Entries)) return;
        pendingScroll = null;
        grid.UpdateLayout();
        Scroll(state);
    }

    private void Scroll(ScrollState state)
    {
        var top = -1;
        for (var i = 0; i < shown.Count && top < 0; i++)
            if (PathUtil.Comparer.Equals(shown[i].Path, state.TopPath)) top = i;
        var offset = top >= 0 ? Origin.Y + top / Columns * metrics.CellHeight + state.Delta : state.Offset;
        Scroller?.ChangeView(null, Math.Max(0, offset), null, true);
    }

    // MARK: tests

    /// <summary>What <c>state.features.icon-view</c> says.</summary>
    public static object? TestState(WindowContext window)
    {
        if (!current.TryGetValue(window, out var view) || window.Model.ActivePane.ViewMode != "icon") return new { shown = false };
        return view.Describe();
    }

    private object Describe()
    {
        var stats = IconViewState.Thumbnails(context.Window).Stats;
        using var process = Process.GetCurrentProcess();
        return new
        {
            shown = true,
            iconSize = metrics.IconSize,
            columns = tiles.Count == 0 ? 0 : Columns,
            entries = tiles.Count,
            selected = ReadSelection().ToString(),
            scrollY = Scroller?.VerticalOffset ?? 0,
            workingSetMB = process.WorkingSet64 / 1024 / 1024,
            thumbnails = stats,
            tiles = realized.Select(tile => (Tile: tile, Index: grid.ContainerFromItem(tile) is { } c ? grid.IndexFromContainer(c) : -1))
                .Where(t => t.Index >= 0).OrderBy(t => t.Index).Select(t =>
                {
                    var cell = (grid.ContainerFromIndex(t.Index) as SelectorItem)!;
                    var at = cell.TransformToVisual(grid).TransformPoint(new Point(0, 0));
                    return new
                    {
                        index = t.Index, name = t.Tile.Name, label = t.Tile.DisplayName, info = t.Tile.Info, isCut = t.Tile.IsCut,
                        dots = cell.ContentTemplateRoot is StackPanel dotsRoot && dotsRoot.FindName("TagDots") is Tags.TagDotsStrip dotStrip
                            ? dotStrip.Colors.Select(c => c.ToString().ToLowerInvariant()).ToList() : null,
                        hasThumbnail = t.Tile.HasThumbnail, hasPicture = t.Tile.Picture != null,
                        pictureWidth = t.Tile.PicturePixels.Width, pictureHeight = t.Tile.PicturePixels.Height,
                        labelLines = cell.ContentTemplateRoot is StackPanel s && s.FindName("NameText") is TextBlock n
                            ? (int)Math.Round(n.ActualHeight / 16) : 0,
                        x = at.X, y = at.Y, width = cell.ActualWidth, height = cell.ActualHeight,
                    };
                }).ToList(),
        };
    }

    /// <summary>
    /// Under test only: a test cannot drag without moving the real mouse, so it writes the gesture's steps into this box
    /// ("press x y file tile replace", "move x y", "release", "cancel", "arrow down shift", "bench-scroll").
    /// </summary>
    private void AddTestSeam()
    {
        var box = new TextBox
        {
            Width = 1, Height = 1, MinWidth = 0, MinHeight = 0, Opacity = 0, IsTabStop = false,
            HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Bottom,
        };
        AutomationProperties.SetAutomationId(box, "icons.test");
        Root.Children.Add(box);
        box.TextChanged += (_, _) =>
        {
            var words = box.Text.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            if (words.Length == 0) return;
            Point At() => new(double.Parse(words[1], CultureInfo.InvariantCulture), double.Parse(words[2], CultureInfo.InvariantCulture));
            var clock = Stopwatch.StartNew();
            switch (words[0])
            {
                case "press": marquee.Press(At(), words[3] == "file", words[4] == "tile", Enum.Parse<MarqueeMode>(words[5], true)); break;
                case "move": marquee.Move(At()); break;
                case "release": marquee.Finish(); break;
                case "cancel": marquee.Cancel(); break;
                case "arrow": Arrow(Enum.Parse<VirtualKey>(words[1], true), words.Length > 2 && words[2] == "shift", AnchorFocus()); break;
                case "select-all": _ = context.Window.RunAsync("edit.select-all", context.PaneId); grid.UpdateLayout(); break;
                case "select-none": context.Window.Model.SetSelection(context.PaneId, []); grid.UpdateLayout(); break;
                case "bench-scroll": BenchScroll(); break;
            }
            context.Window.Services.Log.Write(
                $"test {box.Text} -> selected {ReadSelection()} in {clock.ElapsedMilliseconds} ms offset {Scroller?.VerticalOffset:0}");
        };
    }

    /// <summary>For the test seam, which has no keyboard: where the arrows are now is the selected tile that is not the anchor.</summary>
    private int? AnchorFocus()
    {
        if (selected.IsEmpty) return null;
        var first = selected.Ranges[0].First;
        var last = selected.Ranges[^1].Last;
        return AnchorTile() == last ? first : last;
    }

    /// <summary>Under test only: scrolls by itself, a frame at a time, and logs how long the frames took.</summary>
    private void BenchScroll()
    {
        if (Scroller is not { } viewer) return;
        const double speed = 4_000, seconds = 3;
        const int jumps = 40, framesPerJump = 4;
        var clock = Stopwatch.StartNew();
        var gaps = new List<double>();
        double previous = 0;
        var frame = 0;
        var jumping = false;
        viewer.ChangeView(null, 0, null, true);
        void Report(string phase)
        {
            var sorted = gaps.Order().ToList();
            var stats = IconViewState.Thumbnails(context.Window).Stats;
            using var process = Process.GetCurrentProcess();
            context.Window.Services.Log.Write(string.Create(CultureInfo.InvariantCulture,
                $"bench {phase} frames={sorted.Count} p50={sorted[sorted.Count / 2]:0} p95={sorted[sorted.Count * 95 / 100]:0} max={sorted[^1]:0} over50={sorted.Count(g => g > 50)} offset={viewer.VerticalOffset:0} height={viewer.ScrollableHeight:0} requests={stats.Requests} generated={stats.Generated} cancelled={stats.Cancelled} peak={stats.PeakInFlight} cacheMB={stats.CacheBytes / 1024 / 1024} workingSetMB={process.WorkingSet64 / 1024 / 1024} realized={realized.Count}"));
            gaps.Clear();
        }
        void Step(object? sender, object args)
        {
            var now = clock.Elapsed.TotalMilliseconds;
            if (previous > 0) gaps.Add(now - previous);
            previous = now;
            if (!jumping)
            {
                viewer.ChangeView(null, now / 1000 * speed, null, true);
                if (now < seconds * 1000) return;
                Report("steady");
                jumping = true;
            }
            else if (frame < jumps * framesPerJump)
            {
                if (frame % framesPerJump == 0)
                {
                    var jump = frame / framesPerJump;
                    viewer.ChangeView(null, viewer.ScrollableHeight * ((jump * 17 % jumps) + 1) / jumps, null, true);
                }
                frame++;
            }
            else
            {
                Report("jumps");
                CompositionTarget.Rendering -= Step;
                context.Window.Services.Log.Write("bench done");
            }
        }
        CompositionTarget.Rendering += Step;
    }
}
