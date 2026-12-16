using System.Diagnostics;
using System.Globalization;
using System.Runtime.InteropServices;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Data;
using SuperExplorer.App.Features.FileOps;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Features.IconView;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.Foundation;
using Windows.System;
using Windows.UI.Core;

namespace SuperExplorer.App.Features.GalleryView;

// The strip: centring, the tiles and their pictures, selection, keys, renaming on the caption, and what tests read.
public sealed partial class GalleryPane
{
    [DllImport("user32.dll")]
    private static extern uint GetDoubleClickTime();

    // MARK: centring the strip

    private ScrollViewer? Scroller
    {
        get
        {
            if (scroller == null && (scroller = Find<ScrollViewer>(strip)) != null) scroller.ViewChanged += (_, _) => Scrolled?.Invoke();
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

    /// <summary>
    /// A click centres its tile only once the double-click time has passed: moving the strip under the pointer would send the second
    /// click of a double-click to another tile. The keyboard and the model centre at once.
    /// </summary>
    private void CenterSoon()
    {
        centerTimer.Stop();
        centerTimer.Interval = TimeSpan.FromMilliseconds(Math.Max(200, GetDoubleClickTime()));
        centerTimer.Start();
    }

    private void CenterNow()
    {
        centerTimer.Stop();
        var at = PreviewIndex();
        if (at < 0 || Scroller is not { } viewer || tiles.Count == 0 || strip.ActualWidth <= 0) return;
        var offset = GalleryLayout.CenteredOffset(at, tiles.Count, viewer.ViewportWidth, TileWidth, 0);
        centerings++;
        if (Math.Abs(viewer.HorizontalOffset - offset) < 0.5) return;
        viewer.ChangeView(offset, null, null, disableAnimation: true);
    }

    private void OnStripWheel(object sender, PointerRoutedEventArgs args)
    {
        var point = args.GetCurrentPoint(strip);
        if (Scroller is not { } viewer) return;
        // a vertical wheel scrolls the strip sideways
        viewer.ChangeView(viewer.HorizontalOffset - point.Properties.MouseWheelDelta, null, null, disableAnimation: true);
        args.Handled = true;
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
        var container = (SelectorItem)args.ItemContainer;
        ApplyTags(container, tile);
        AutomationProperties.SetAutomationId(container, "entry:" + tile.Entry.Path);
        AutomationProperties.SetName(container, tile.Name);
        if (waiting.Count == 0) DispatcherQueue.TryEnqueue(LoadWaiting);
        waiting.Add(tile);
    }

    /// <summary>The tiles that got a container ask for their pictures, the ones nearest the middle last (the newest request goes first).</summary>
    private void LoadWaiting()
    {
        var middle = Math.Max(0, PreviewIndex());
        var batch = waiting.Where(realized.Contains).Distinct()
            .Select(tile => (Tile: tile, Index: index.GetValueOrDefault(tile.Entry.Path, -1)))
            .Where(t => t.Index >= 0)
            .OrderByDescending(t => Math.Abs(t.Index - middle)).ToList();
        waiting.Clear();
        foreach (var (tile, _) in batch) Load(tile);
    }

    private int Pixels => (int)Math.Round(ThumbnailSizing.Bucket(GalleryLayout.ThumbnailSide) * ScreenScale);

    private void Load(TileItem tile)
    {
        tile.Loading?.Cancel();
        var loading = tile.Loading = new CancellationTokenSource();
        _ = LoadPictureAsync(tile, Pixels, loading.Token);
    }

    private async Task LoadPictureAsync(TileItem tile, int pixels, CancellationToken cancellation)
    {
        try
        {
            var entry = tile.Entry;
            var scale = ScreenScale;
            var service = IconViewState.Thumbnails(context.Window);
            var thumbnail = service.ThumbnailAsync(entry, pixels, cancellation);
            // the icon stands in until the thumbnail is there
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

    /// <summary>The tag dots of a tile: what the tag store knows now (it reads the rest and says when it has).</summary>
    private void ApplyTags(SelectorItem container, TileItem tile)
    {
        if (container.ContentTemplateRoot is FrameworkElement root && root.FindName("TagDots") is Tags.TagDotsStrip dots)
            dots.Show(Tags.TagStore.For(context.Window.Services).Look(tile.Entry.Path));
    }

    private void OnTagsChanged(IReadOnlyCollection<string> paths)
    {
        var some = paths.Count > 0 ? new HashSet<string>(paths, PathUtil.Comparer) : null;
        foreach (var tile in realized.ToList())
            if ((some == null || some.Contains(PathUtil.Normalize(tile.Entry.Path))) && strip.ContainerFromItem(tile) is SelectorItem container)
                ApplyTags(container, tile);
    }

    private void OnCutChanged()
    {
        foreach (var tile in tiles) tile.IsCut = CutMarks.Contains(tile.Entry.Path);
        if (shownEntry != null) Big.Opacity = CutMarks.Contains(shownEntry.Path) ? 0.5 : 1;
    }

    private void OnNamesChanged() => ShowCaption(shownEntry);

    // MARK: selection (the model is the truth; the grid asks, the model hears once)

    public IndexRanges ReadSelection() => tiles.Selected;

    private void ShowRanges(IndexRanges target)
    {
        var now = ReadSelection();
        foreach (var range in now.Except(target).Ranges) strip.DeselectRange(new ItemIndexRange(range.First, (uint)range.Length));
        foreach (var range in target.Except(now).Ranges) strip.SelectRange(new ItemIndexRange(range.First, (uint)range.Length));
    }

    private IndexRanges ModelTiles()
    {
        var selection = context.Pane.Selection;
        if (selection.Count == 0 || shown.Count == 0) return IndexRanges.Empty;
        var ranges = new List<RowRange>();
        var wanted = new HashSet<string>(selection, PathUtil.Comparer);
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
        RefreshPreview();
    }

    private void OnModelSelection(PaneId id)
    {
        if (id != context.PaneId || pushing || applying) return;
        telling = false;
        applying = true;
        ShowRanges(ModelTiles());
        applying = false;
        selected = ReadSelection();
        if (focusPath != null && !context.Pane.Selection.Contains(focusPath, PathUtil.Comparer)) focusPath = null;
        EnsureItemOnShow();
        RefreshPreview();
    }

    private int? AnchorTile() =>
        context.Pane.Anchor is { } anchor && index.TryGetValue(anchor, out var at) ? at : null;

    private int? TileOf(DependencyObject? element)
    {
        for (var at = element; at != null && !ReferenceEquals(at, strip); at = VisualTreeHelper.GetParent(at))
            if (at is GridViewItem container) return strip.IndexFromContainer(container) is var i && i >= 0 ? i : null;
        return null;
    }

    private void OnStripPressed(object sender, PointerRoutedEventArgs args)
    {
        if (!args.GetCurrentPoint(strip).Properties.IsLeftButtonPressed || TileOf(args.OriginalSource as DependencyObject) is not { } tile
            || tile >= tiles.Count) return;
        focusPath = tiles[tile].Entry.Path; // the item last clicked is the one on show
        mouseSelecting = true;
        CenterSoon();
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
        if (IsDown(VirtualKey.Control) || IsDown(VirtualKey.Menu)) return;
        switch (args.Key)
        {
            case VirtualKey.Left or VirtualKey.Right or VirtualKey.Home or VirtualKey.End or VirtualKey.PageUp or VirtualKey.PageDown:
                args.Handled = true;
                Step(args.Key, IsDown(VirtualKey.Shift));
                break;
            case VirtualKey.Up or VirtualKey.Down: // a row of tiles has nowhere to go up or down; the item stays
                args.Handled = true;
                break;
        }
    }

    /// <summary>Left / Right step to the next item and the preview follows; with Shift the selection runs from the anchor to it.</summary>
    private void Step(VirtualKey key, bool extend)
    {
        if (tiles.Count == 0) return;
        var from = Math.Max(0, PreviewIndex());
        var page = Math.Max(1, (int)(strip.ActualWidth / TileWidth) - 1);
        var target = key switch
        {
            VirtualKey.Home => 0,
            VirtualKey.End => tiles.Count - 1,
            VirtualKey.PageUp => GalleryLayout.Step(from, -page, tiles.Count),
            VirtualKey.PageDown => GalleryLayout.Step(from, +page, tiles.Count),
            VirtualKey.Left => GalleryLayout.Step(from, -1, tiles.Count),
            _ => GalleryLayout.Step(from, +1, tiles.Count),
        };
        StepTo(target, extend);
    }

    private void StepTo(int target, bool extend)
    {
        focusPath = tiles[target].Entry.Path;
        mouseSelecting = false;
        if (extend) SelectFrom(AnchorTile() ?? Math.Max(0, PreviewIndex()), target);
        else SelectOnly(target);
        strip.UpdateLayout();
        (strip.ContainerFromIndex(target) as Control)?.Focus(FocusState.Keyboard);
    }

    /// <summary>Type to select: this tile alone is selected, on show, in the middle and with the keyboard.</summary>
    private void TypeSelectTile(int tile) => StepTo(tile, extend: false);

    private void Open(TileItem tile) => Open(tile.Entry.Path);

    private void Open(string path)
    {
        telling = false;
        context.Window.Model.SetSelection(context.PaneId, [path]);
        _ = context.Window.RunAsync("file.open", context.PaneId);
    }

    private void OnDoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        if (TileOf(e.OriginalSource as DependencyObject) is not { } tile || tile >= tiles.Count) return;
        Open(tiles[tile]);
        e.Handled = true;
    }

    // MARK: renaming on the caption (the Features/FileOps seam)

    public Canvas RenameLayer => Renaming;

    public bool NamesAreCentred => true;

    public event Action? Scrolled;

    public Rect? LocateName(string path)
    {
        if (!index.TryGetValue(path, out var at)) return null;
        // an item that is not on show is selected first: its caption is the one that is edited
        if (!PathUtil.Comparer.Equals(shownPath, path)) StepTo(at, extend: false);
        UpdateLayout();
        return NameRect(path);
    }

    public Rect? NameRect(string path)
    {
        if (!PathUtil.Comparer.Equals(shownPath, path) || NameText.ActualHeight == 0) return null;
        // the text block is as wide as its text and centred
        return NameText.TransformToVisual(Renaming).TransformBounds(new Rect(0, 0, NameText.ActualWidth, NameText.ActualHeight));
    }

    public FileEntry? Neighbour(string path, int step) =>
        index.TryGetValue(path, out var at) && at + step >= 0 && at + step < shown.Count ? shown[at + step] : null;

    public void FocusItem(string path)
    {
        if (!index.TryGetValue(path, out var at)) return;
        strip.UpdateLayout();
        (strip.ContainerFromIndex(at) as Control)?.Focus(FocusState.Programmatic);
    }

    // MARK: tests

    /// <summary>What <c>state.features.gallery</c> says.</summary>
    public static object? TestState(WindowContext window)
    {
        if (!current.TryGetValue(window, out var view) || window.Model.ActivePane.ViewMode != "gallery") return new { shown = false };
        return view.Describe();
    }

    private object Describe()
    {
        var stats = IconViewState.Thumbnails(context.Window).Stats;
        using var process = Process.GetCurrentProcess();
        var at = PreviewIndex();
        double? error = null;
        if (at >= 0 && strip.ContainerFromIndex(at) is SelectorItem container)
            error = container.TransformToVisual(strip).TransformPoint(new Point(0, 0)).X + container.ActualWidth / 2 - strip.ActualWidth / 2;
        var tilesNow = realized.Select(tile => (Tile: tile, Index: index.GetValueOrDefault(tile.Entry.Path, -1)))
            .Where(t => t.Index >= 0).OrderBy(t => t.Index).Select(t =>
            {
                var cell = strip.ContainerFromIndex(t.Index) as SelectorItem;
                var where = cell?.TransformToVisual(strip).TransformPoint(new Point(0, 0)) ?? new Point();
                return new
                {
                    index = t.Index, path = t.Tile.Entry.Path, name = t.Tile.Name, selected = tiles.IsSelected(t.Index),
                    hasThumbnail = t.Tile.HasThumbnail, hasPicture = t.Tile.Picture != null,
                    x = where.X, y = where.Y, width = cell?.ActualWidth ?? 0, height = cell?.ActualHeight ?? 0,
                };
            }).ToList();
        var frameWidth = double.IsNaN(Big.Width) ? 0 : Big.Width;
        var frameHeight = double.IsNaN(Big.Height) ? 0 : Big.Height;
        return new
        {
            shown = true,
            entries = tiles.Count,
            selection = context.Pane.Selection.Count,
            selected = ReadSelection().ToString(),
            visibleTiles = tilesNow.Count,
            tilesWithThumbnail = tilesNow.Count(t => t.hasThumbnail),
            stripOffset = Scroller?.HorizontalOffset ?? 0,
            stripWidth = strip.ActualWidth,
            stripHeight = strip.ActualHeight,
            contentWidth = Scroller?.ExtentWidth ?? 0,
            inset,
            centerError = error,
            centerings,
            previews,
            prefetched,
            workingSetMB = process.WorkingSet64 / 1024 / 1024,
            preview = new
            {
                content, path = shownPath, name = shownEntry?.Name,
                frameWidth, frameHeight,
                pixelWidth = pictureShown.Width, pixelHeight = pictureShown.Height,
                naturalWidth = natural.Width, naturalHeight = natural.Height,
                areaWidth = PreviewArea.ActualWidth, areaHeight = PreviewArea.ActualHeight,
                dimmed = Big.Opacity < 1,
            },
            caption = new { name = NameText.Text, detail = DetailText.Text },
            loader = GalleryPreviewLoader.Stats,
            thumbnails = stats,
            tiles = tilesNow,
        };
    }

    /// <summary>
    /// Under test only: the steps a test cannot make without the real keyboard, written into a hidden box
    /// ("step right [n]", "step left [n]", "bench-scroll", "scroll-to-end", "scroll-to-start", "select-all").
    /// </summary>
    private void AddTestSeam()
    {
        var box = new TextBox
        {
            Width = 1, Height = 1, MinWidth = 0, MinHeight = 0, Opacity = 0, IsTabStop = false,
            HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Bottom,
        };
        AutomationProperties.SetAutomationId(box, "gallery.test");
        Root.Children.Add(box);
        box.TextChanged += (_, _) =>
        {
            var words = box.Text.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            if (words.Length == 0) return;
            switch (words[0])
            {
                case "step":
                    for (var n = words.Length > 2 ? int.Parse(words[2], CultureInfo.InvariantCulture) : 1; n > 0; n--)
                        Step(Enum.Parse<VirtualKey>(words[1], true), false);
                    break;
                case "select-all": _ = context.Window.RunAsync("edit.select-all", context.PaneId); break;
                case "bench-scroll": BenchScroll(); break;
                case "scroll-to-end": Scroller?.ChangeView(Scroller.ScrollableWidth, null, null, true); break;
                case "scroll-to-start": Scroller?.ChangeView(0, null, null, true); break;
            }
            context.Window.Services.Log.Write($"test {box.Text} -> selected {ReadSelection()} on show {shownPath}");
        };
    }

    /// <summary>Under test only: scrolls the strip by itself, a frame at a time, and logs how long the frames took.</summary>
    private void BenchScroll()
    {
        if (Scroller is not { } viewer) return;
        var speed = double.TryParse(Environment.GetEnvironmentVariable("SE_GALLERY_BENCH_SPEED"), CultureInfo.InvariantCulture, out var s) ? s : 4_000;
        const double seconds = 3;
        const int jumps = 40, framesPerJump = 4;
        var clock = Stopwatch.StartNew();
        var gaps = new List<double>();
        double previous = 0;
        var frame = 0;
        var jumping = false;
        viewer.ChangeView(0, null, null, true);
        void Report(string phase)
        {
            var sorted = gaps.Order().ToList();
            var stats = IconViewState.Thumbnails(context.Window).Stats;
            using var process = Process.GetCurrentProcess();
            context.Window.Services.Log.Write(string.Create(CultureInfo.InvariantCulture,
                $"bench {phase} frames={sorted.Count} p50={sorted[sorted.Count / 2]:0} p95={sorted[sorted.Count * 95 / 100]:0} max={sorted[^1]:0} over50={sorted.Count(g => g > 50)} offset={viewer.HorizontalOffset:0} width={viewer.ScrollableWidth:0} requests={stats.Requests} generated={stats.Generated} cancelled={stats.Cancelled} peak={stats.PeakInFlight} cacheMB={stats.CacheBytes / 1024 / 1024} workingSetMB={process.WorkingSet64 / 1024 / 1024} realized={realized.Count}"));
            gaps.Clear();
        }
        void Frame(object? sender, object args)
        {
            var now = clock.Elapsed.TotalMilliseconds;
            if (previous > 0) gaps.Add(now - previous);
            previous = now;
            if (!jumping)
            {
                viewer.ChangeView(now / 1000 * speed, null, null, true);
                if (now < seconds * 1000) return;
                Report("steady");
                jumping = true;
            }
            else if (frame < jumps * framesPerJump)
            {
                if (frame % framesPerJump == 0)
                {
                    var jump = frame / framesPerJump;
                    viewer.ChangeView(viewer.ScrollableWidth * ((jump * 17 % jumps) + 1) / jumps, null, null, true);
                }
                frame++;
            }
            else
            {
                Report("jumps");
                CompositionTarget.Rendering -= Frame;
                context.Window.Services.Log.Write("bench done");
            }
        }
        CompositionTarget.Rendering += Frame;
    }
}
