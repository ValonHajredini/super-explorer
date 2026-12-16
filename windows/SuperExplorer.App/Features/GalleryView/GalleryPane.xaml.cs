using System.Runtime.CompilerServices;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.DetailsList;
using SuperExplorer.App.Features.DragDrop;
using SuperExplorer.App.Features.FileOps;
using SuperExplorer.App.Features.IconView;
using SuperExplorer.App.Features.TypeSelect;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.Foundation;

namespace SuperExplorer.App.Features.GalleryView;

/// <summary>
/// The gallery (the Mac's V3): a big preview of the item on show, its name and "type · size" under it, and under that a strip of
/// thumbnails with the item on show in the middle. The model's selection is the truth; the preview shows the item last clicked or
/// stepped to (<see cref="GalleryFocus"/>), else the last selected one. A big picture is decoded at the size it is drawn at, off the
/// UI thread, the neighbours are prefetched and a load for an item the user already stepped past is cancelled.
/// </summary>
public sealed partial class GalleryPane : UserControl, IPaneView, IRenameableView
{
    private const double TileWidth = GalleryLayout.ItemSide + GalleryLayout.ItemSpacing;
    private static readonly ConditionalWeakTable<WindowContext, GalleryPane> current = [];

    private readonly PaneContext context;
    private readonly TileGridView strip;
    private readonly HashSet<TileItem> realized = [];
    private readonly List<TileItem> waiting = [];
    private readonly Dictionary<string, int> index = new(PathUtil.Comparer);
    private readonly TextBlock measure = new()
    {
        FontSize = 16, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, LineHeight = 22,
        LineStackingStrategy = LineStackingStrategy.BlockLineHeight, TextWrapping = TextWrapping.Wrap,
    };
    private readonly DispatcherQueueTimer centerTimer, resizeTimer;
    private TileList tiles = [];
    private IReadOnlyList<FileEntry> shown = [], requested = [];
    private IndexRanges selected = IndexRanges.Empty;
    private ScrollViewer? scroller;
    private string? folder, shownFolder, focusPath, shownPath, initialFor, iconFor;
    private FileEntry? shownEntry;
    private int? itemCount;
    private CancellationTokenSource? load, prefetch, counting;
    private (double Width, double Height) natural;
    private (int Width, int Height) loadedStep, pictureShown;
    private bool independent, applying, pushing, telling, shiftWasDown, wantsFocus, subscribed, mouseSelecting, unloaded;
    private string content = "none";
    private double inset = -1;
    private int ticket, prefetched, previews, centerings, lastAt;
    private string? lastPath;

    public GalleryPane(PaneContext context)
    {
        this.context = context;
        InitializeComponent();
        strip = Strip;
        Root.Tag = new Features.ContextMenu.ItemMenuTarget(PreviewPath); // a right-click on the picture or beside the tiles is about the item on show
        centerTimer = DispatcherQueue.GetForCurrentThread().CreateTimer();
        centerTimer.IsRepeating = false;
        centerTimer.Tick += (_, _) =>
        {
            mouseSelecting = false;
            CenterNow();
        };
        resizeTimer = DispatcherQueue.GetForCurrentThread().CreateTimer();
        resizeTimer.IsRepeating = false;
        resizeTimer.Interval = TimeSpan.FromMilliseconds(250);
        resizeTimer.Tick += (_, _) => UpdatePreview(force: true);

        // tiles drag out and take drops; the strip draws no selection rectangle (a press beside the tiles keeps the selection)
        ViewDrops.Attach(context, strip, new Marquee(strip, new Border(), new InertMarqueeHost()), item => (item as TileItem)?.Entry);
        DropTargets.Attach(context.Window, PreviewArea, _ => new DropSite(context.PaneId, context.Pane.Path, "background"));

        strip.ContainerContentChanging += OnContainer;
        strip.SelectionChanged += (_, _) => OnSelectionAsked();
        strip.DoubleTapped += OnDoubleTapped;
        strip.Activated += Open;
        strip.PreviewKeyDown += OnKeyDown;
        strip.AddHandler(PointerPressedEvent, new PointerEventHandler(OnStripPressed), true);
        strip.PointerWheelChanged += OnStripWheel;
        strip.SizeChanged += (_, _) => OnStripSize();
        PreviewArea.SizeChanged += (_, _) => OnAreaSize();
        Big.DoubleTapped += (_, e) =>
        {
            if (shownEntry != null) Open(shownEntry.Path);
            e.Handled = true;
        };
        TypeSelector.Attach(strip, context.Window, new TypeSelectHost(
            () => tiles.Count, i => tiles[i].ShownName, () => RuntimeHelpers.GetHashCode(shown), TypeSelectTile));
        current.AddOrUpdate(context.Window, this);
        if (context.Window.Services.Environment.IsE2E)
        {
            if (int.TryParse(Environment.GetEnvironmentVariable("SE_GALLERY_DELAY_MS"), out var delay)) GalleryPreviewLoader.SetTestDelay(delay);
            StallMonitor.Start(DispatcherQueue, context.Window.Services.Log);
            AddTestSeam();
        }

        Subscribe();
        Loaded += (_, _) =>
        {
            Subscribe();
            if (unloaded)
            {
                unloaded = false;
                requested = [];
            }
            Show();
            if (wantsFocus) FocusContent();
        };
        Unloaded += (_, _) =>
        {
            Unsubscribe();
            unloaded = true;
            load?.Cancel();
            prefetch?.Cancel();
            counting?.Cancel();
            centerTimer.Stop();
            resizeTimer.Stop();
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
        CutMarks.Changed += OnCutChanged;
        Tags.TagStore.For(context.Window.Services).Changed += OnTagsChanged;
        Services.PreferencesStore.NamesChanged += OnNamesChanged;
        RenameViews.Register(context, this);
    }

    private void Unsubscribe()
    {
        if (!subscribed) return;
        subscribed = false;
        context.Window.Model.PaneChanged -= OnPaneChanged;
        context.Window.Model.SelectionChanged -= OnModelSelection;
        CutMarks.Changed -= OnCutChanged;
        Tags.TagStore.For(context.Window.Services).Changed -= OnTagsChanged;
        Services.PreferencesStore.NamesChanged -= OnNamesChanged;
        RenameViews.Unregister(context, this);
    }

    public void FocusContent()
    {
        IsTabStop = tiles.Count == 0;
        var taken = tiles.Count == 0 ? Focus(FocusState.Programmatic) : strip.Focus(FocusState.Programmatic);
        wantsFocus = !taken;
    }

    private bool HasFocus()
    {
        if (XamlRoot == null) return false;
        for (var at = Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(XamlRoot) as DependencyObject; at != null; at = VisualTreeHelper.GetParent(at))
            if (ReferenceEquals(at, this)) return true;
        return false;
    }

    private double ScreenScale => XamlRoot?.RasterizationScale ?? 1;

    // MARK: following the model

    private void OnPaneChanged(PaneId id)
    {
        if (id == context.PaneId && context.Pane.ViewMode == "gallery") Show();
    }

    private void Show()
    {
        var pane = context.Pane;
        if (folder == null || !PathUtil.Same(folder, pane.Path))
        {
            folder = pane.Path;
            focusPath = null;
            ListPreferences.Arrive(context.Window, context.PaneId); // the folder's remembered sort
        }
        var entries = context.Entries;
        Empty.Visibility = entries.State == LoadState.Loaded && entries.Entries.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        if (!ReferenceEquals(requested, entries.Entries)) Rebuild(entries.Entries);
        else RefreshPreview();
    }

    /// <summary>The entries as a list of paths, without copying them.</summary>
    private sealed class PathList(IReadOnlyList<FileEntry> entries) : IReadOnlyList<string>
    {
        public string this[int i] => entries[i].Path;
        public int Count => entries.Count;
        public IEnumerator<string> GetEnumerator() => entries.Select(e => e.Path).GetEnumerator();
        System.Collections.IEnumerator System.Collections.IEnumerable.GetEnumerator() => GetEnumerator();
    }

    private void Rebuild(IReadOnlyList<FileEntry> next)
    {
        requested = next;
        var mine = ++ticket;
        var takeFocus = wantsFocus || HasFocus();

        foreach (var tile in realized) tile.Release();
        realized.Clear();
        waiting.Clear();
        index.Clear();
        for (var i = 0; i < next.Count; i++) index[next[i].Path] = i;

        var made = new TileList(next.Select(e => new TileItem(e)));
        applying = true;
        tiles.SelectionAsked -= OnSelectionAsked;
        tiles = made;
        tiles.SelectionAsked += OnSelectionAsked;
        shown = next;
        shownFolder = folder;
        tiles.Preselect(ModelTiles());
        strip.ItemsSource = tiles;
        applying = false;
        selected = ReadSelection();

        EnsureItemOnShow();
        if (mine != ticket) return;
        strip.UpdateLayout();
        OnStripSize();
        shownPath = null; // the tiles are new: the picture is looked at again (it comes from the cache)
        RefreshPreview();
        if (takeFocus) FocusContent();
    }

    /// <summary>
    /// The gallery always has an item selected: the first one when a folder is entered with nothing selected (once per folder), the
    /// one that took the place of the item on show when that one went. A selection the user emptied himself is left alone.
    /// </summary>
    private void EnsureItemOnShow()
    {
        if (context.Entries.State != LoadState.Loaded || tiles.Count == 0) return;
        var selection = context.Pane.Selection;
        if (selection.Count > 0)
        {
            initialFor = folder;
            return;
        }
        var paths = new PathList(shown);
        if (lastPath != null && !index.ContainsKey(lastPath))
        {
            var gone = lastAt;
            lastPath = null;
            if (GalleryFocus.Replacement(gone, paths) is { } replacement) Choose(replacement);
        }
        else if (!PathUtil.Same(initialFor, folder) && GalleryFocus.InitialSelection(selection, paths) is { } first)
        {
            initialFor = folder;
            Choose(first);
        }
    }

    /// <summary>Selects exactly this path in the model (before the tiles know), and makes it the item on show.</summary>
    private void Choose(string path)
    {
        focusPath = path;
        context.Window.Model.SetSelection(context.PaneId, [path]);
    }

    // MARK: the item on show

    private string? PreviewPath() => GalleryFocus.PreviewItem(context.Pane.Selection, focusPath ?? context.Pane.Anchor);

    private int PreviewIndex() => PreviewPath() is { } path && index.TryGetValue(path, out var at) ? at : -1;

    private (double Width, double Height) Box =>
        (Math.Max(0, PreviewArea.ActualWidth - 32), Math.Max(0, PreviewArea.ActualHeight - 16));

    private void RefreshPreview()
    {
        UpdatePreview(force: false);
        if (mouseSelecting) CenterSoon();
        else CenterNow();
    }

    /// <summary>Shows the item on show: caption at once, the picture when it is there. A step passes the one before it.</summary>
    private void UpdatePreview(bool force)
    {
        var path = PreviewPath();
        var box = Box;
        if (!force && PathUtil.Comparer.Equals(path, shownPath) && (path == null || shownEntry != null)) return;
        if (box.Width <= 0 || box.Height <= 0) return; // not laid out yet: the size arriving asks again
        FileEntry? entry = path != null && index.TryGetValue(path, out var at) && at < shown.Count ? shown[at] : null;
        if (path != null && entry == null) return; // selected but not listed yet (just renamed, just made): what is shown stays until it is
        load?.Cancel();
        prefetch?.Cancel();
        counting?.Cancel();
        shownPath = path;
        itemCount = null;
        shownEntry = entry;
        if (entry != null)
        {
            lastPath = entry.Path;
            lastAt = index[entry.Path];
        }
        previews++;
        ShowCaption(entry);
        if (entry == null)
        {
            Big.Source = null;
            content = "none";
            natural = default;
            AutomationProperties.SetName(Big, "");
            return;
        }
        AutomationProperties.SetName(Big, entry.Name);
        Big.Opacity = CutMarks.Contains(entry.Path) ? 0.5 : 1;
        var cts = load = new CancellationTokenSource();
        _ = LoadBigAsync(entry, box, ScreenScale, cts.Token);
        if (entry.IsDirectory)
        {
            var counter = counting = new CancellationTokenSource();
            _ = CountAsync(entry, counter.Token);
        }
    }

    private void ShowCaption(FileEntry? entry)
    {
        if (entry == null)
        {
            NameText.Text = DetailText.Text = "";
            return;
        }
        var width = Math.Max(120, PreviewArea.ActualWidth - 48);
        NameText.MaxWidth = width;
        NameText.Text = NameFitting.Fit(NameDisplay.Shown(entry), 1, text =>
        {
            measure.Text = text;
            measure.Measure(new Size(width, double.PositiveInfinity));
            return (int)Math.Round(measure.DesiredSize.Height / measure.LineHeight);
        });
        DetailText.Text = GalleryCaption.Detail(entry.Kind, entry.IsDirectory, entry.Size, itemCount);
    }

    private async Task CountAsync(FileEntry entry, CancellationToken cancellation)
    {
        try
        {
            var count = await IconViewState.CountAsync(entry.Path, cancellation);
            if (cancellation.IsCancellationRequested || count == null) return;
            itemCount = count;
            ShowCaption(entry);
        }
        catch (OperationCanceledException) { }
    }

    private async Task LoadBigAsync(FileEntry entry, (double Width, double Height) box, double scale, CancellationToken token)
    {
        try
        {
            var loading = GalleryPreviewLoader.LoadAsync(context.Window, entry, box, scale, token);
            // the picture before stays up for a moment; if this one takes longer, its big icon stands in
            if (await Task.WhenAny(loading, Task.Delay(140, token)) != loading && !token.IsCancellationRequested)
                await ShowIconAsync(entry, scale, token);
            var picture = await loading;
            if (token.IsCancellationRequested) return;
            if (picture != null) ShowPicture(picture);
            else if (iconFor != entry.Path || content != "icon") await ShowIconAsync(entry, scale, token);
            loadedStep = GalleryPreviewLoader.Step(box);
            Prefetch(entry, box, scale);
        }
        catch (OperationCanceledException) { }
        catch (Exception error)
        {
            context.Window.Services.Log.Write($"no gallery picture for {entry.Path}: {error.Message}");
            if (!token.IsCancellationRequested && iconFor != entry.Path) await ShowIconAsync(entry, scale, token);
        }
    }

    private async Task ShowIconAsync(FileEntry entry, double scale, CancellationToken token)
    {
        try
        {
            var icon = await IconViewState.IconAsync(context.Window, entry, 256, token);
            if (token.IsCancellationRequested || icon == null) return;
            Big.Source = icon;
            natural = (256 / scale, 256 / scale);
            independent = false;
            content = "icon";
            iconFor = entry.Path;
            pictureShown = (256, 256);
            Layout();
        }
        catch (OperationCanceledException) { }
    }

    private void ShowPicture(GalleryPicture picture)
    {
        Big.Source = IconViewState.Bitmap(picture.Pixels);
        natural = (picture.NaturalWidth, picture.NaturalHeight);
        independent = picture.Independent;
        content = picture.Independent ? "shell" : "picture";
        iconFor = null;
        pictureShown = (picture.Pixels.Width, picture.Pixels.Height);
        Layout();
    }

    /// <summary>The picture at the size it is drawn at: its own proportions, as large as the room allows, never past one point per pixel.</summary>
    private void Layout()
    {
        if (natural.Width <= 0) return;
        var frame = GalleryLayout.Fit(natural, Box, independent ? double.PositiveInfinity : GalleryLayout.MaxPointsPerPixel);
        Big.Width = frame.Width;
        Big.Height = frame.Height;
    }

    /// <summary>The items beside the one on show are made while it is looked at: the next one first, then the previous one.</summary>
    private void Prefetch(FileEntry entry, (double Width, double Height) box, double scale)
    {
        if (!index.TryGetValue(entry.Path, out var at)) return;
        var cts = prefetch = new CancellationTokenSource();
        // the newest request goes first: ask for the previous one before the next one
        foreach (var neighbour in GalleryLayout.Neighbours(at, shown.Count).Reverse())
            _ = PrefetchAsync(shown[neighbour], box, scale, cts.Token);
    }

    private async Task PrefetchAsync(FileEntry entry, (double Width, double Height) box, double scale, CancellationToken token)
    {
        try
        {
            await GalleryPreviewLoader.LoadAsync(context.Window, entry, box, scale, token);
            Interlocked.Increment(ref prefetched);
        }
        catch (Exception) { } // a prefetch that fails is asked for again when the item is on show
    }

    private void OnAreaSize()
    {
        Layout();
        if (shownEntry != null) ShowCaption(shownEntry);
        else UpdatePreview(force: false);
        Scrolled?.Invoke();
        // the picture is decoded again only when the room crossed a step
        if (shownEntry != null && GalleryPreviewLoader.Step(Box) != loadedStep) resizeTimer.Start();
    }

    private void OnStripSize()
    {
        var wanted = GalleryLayout.CenteringInset(strip.ActualWidth, TileWidth);
        if (wanted != inset)
        {
            inset = wanted;
            strip.Padding = new Thickness(wanted, GalleryLayout.StripPadding, wanted, GalleryLayout.StripPadding);
        }
        DispatcherQueue.TryEnqueue(CenterNow);
    }

    /// <summary>The strip draws no selection rectangle: this stands in for the list the rectangle would be drawn on.</summary>
    private sealed class InertMarqueeHost : IMarqueeHost
    {
        public ScrollViewer? Scroller => null;
        public int RowCount => 0;
        public double RowHeight => 1;
        public double RowRight => 0;
        public IndexRanges ReadSelection() => IndexRanges.Empty;
        public void ShowSelection(IndexRanges rows) { }
        public void Selecting(bool on) { }
    }
}
