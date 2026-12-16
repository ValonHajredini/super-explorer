using System.Diagnostics;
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
using SuperExplorer.App.Features.FileOps;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.Foundation;
using Windows.System;
using Windows.UI.Core;

namespace SuperExplorer.App.Features.DetailsList;

/// <summary>
/// The details view of one pane. The rows mirror the pane's entries and are changed in place when the folder changes; how they are
/// sorted and which columns show is remembered per folder (<see cref="ListPreferences"/>).
/// </summary>
public sealed partial class DetailsListView : UserControl, IRenameableView, IScrollStateful, IMarqueeHost
{
    /// <summary>Above this many rows the comparison of two listings runs off the UI thread.</summary>
    private const int BackgroundThreshold = 3_000;

    private readonly PaneContext context;
    private readonly ListHeader header;
    private readonly Marquee marquee;
    private readonly ConditionalWeakTable<TextBlock, object> watched = [];
    private readonly Stopwatch arrived = new();

    private RowList rows = [];
    private bool telling, shiftWasDown;
    /// <summary>The entries the rows stand for, and the ones last asked for (they differ while a comparison is running).</summary>
    private IReadOnlyList<FileEntry> shown = [], requested = [];
    private ListColumnLayout layout = ListColumnLayout.Default;
    private SortSpec shownSort;
    private string? folder, shownFolder;
    private IndexRanges selected = IndexRanges.Empty;
    private ScrollViewer? scroller;
    private ScrollState? pendingScroll;
    private int ticket;
    private bool applying, pushing, wantsFocus, subscribed;
    /// <summary>The pane is showing search results: the Folder column is on and the match is drawn in bold.</summary>
    private SearchSpec? search;
    private string? searchRoot;
    /// <summary>The pane lists the files wearing a tag (w_40), not its folder.</summary>
    private bool tagged;
    private Tags.TagStore TagStore => Tags.TagStore.For(context.Window.Services);
    private readonly ConditionalWeakTable<TextBlock, object> marked = [];
    private static readonly Dictionary<PaneId, WeakReference<DetailsListView>> Live = [];

    public DetailsListView(PaneContext context)
    {
        this.context = context;
        Live[context.PaneId] = new WeakReference<DetailsListView>(this);
        InitializeComponent();
        header = new ListHeader(Header, Insertion);
        header.SortRequested += column => _ = ListPreferences.SortByAsync(context.Window, context.PaneId, column.SortKey());
        header.Resizing += (column, width) => ApplyLayout(layout.WithWidth(width, column));
        header.Resized += (column, width) => Remember(layout.WithWidth(width, column));
        header.MoveRequested += (column, index) => Remember(layout.MovedVisible(column, index));
        header.ToggleRequested += column => Remember(layout.WithVisible(!layout.IsVisible(column), column));
        header.FitRequested += column => _ = FitAsync(column);
        // before the marquee's own handler (the rectangle still says it is being drawn), and though the row has handled the event
        List.AddHandler(PointerReleasedEvent, new PointerEventHandler(OnShiftClick), true);
        marquee = new Marquee(List, Band, this);
        Features.DragDrop.ViewDrops.Attach(context, List, marquee, item => (item as RowItem)?.Entry);

        List.ContainerContentChanging += OnContainer;
        List.SelectionChanged += OnSelectionChanged;
        List.DoubleTapped += OnDoubleTapped;
        List.Activated += Open;
        List.PreviewKeyDown += OnKeyDown;
        Features.TypeSelect.TypeSelector.Attach(List, context.Window, new Features.TypeSelect.TypeSelectHost(
            () => rows.Count, i => rows[i].Name, () => System.Runtime.CompilerServices.RuntimeHelpers.GetHashCode(shown), SelectOnly));
        List.Loaded += (_, _) => _ = Scroller;
        List.SizeChanged += (_, _) => NotifyVisible();
        HeaderHost.SizeChanged += (_, args) =>
            HeaderHost.Clip = new RectangleGeometry { Rect = new Rect(0, 0, args.NewSize.Width, args.NewSize.Height) };
        if (context.Window.Services.Environment.IsE2E)
        {
            StallMonitor.Start(DispatcherQueue, context.Window.Services.Log);
            AddTestSeam();
        }

        // now, not only when loaded: the folder's remembered sort must be there before its listing is in
        Subscribe();
        Loaded += (_, _) =>
        {
            Subscribe();
            Show();
            if (wantsFocus) FocusContent();
        };
        Unloaded += (_, _) => Unsubscribe();
        Show();
    }

    public FrameworkElement Element => this;

    private void Subscribe()
    {
        if (subscribed) return;
        subscribed = true;
        context.Window.Model.PaneChanged += OnPaneChanged;
        context.Window.Model.SelectionChanged += OnModelSelection;
        ListPreferences.FitRequested += OnFitRequested;
        CutMarks.Changed += OnCutChanged;
        Services.PreferencesStore.NamesChanged += OnNamesChanged;
        ListSizeSeam.CellsChanged += OnSizeCells;
        TagStore.Changed += OnTagsChanged;
        RenameViews.Register(context, this);
    }

    private void OnNamesChanged()
    {
        foreach (var row in rows) row.RefreshName();
    }

    private void Unsubscribe()
    {
        if (!subscribed) return;
        subscribed = false;
        context.Window.Model.PaneChanged -= OnPaneChanged;
        context.Window.Model.SelectionChanged -= OnModelSelection;
        ListPreferences.FitRequested -= OnFitRequested;
        CutMarks.Changed -= OnCutChanged;
        Services.PreferencesStore.NamesChanged -= OnNamesChanged;
        ListSizeSeam.CellsChanged -= OnSizeCells;
        TagStore.Changed -= OnTagsChanged;
        RenameViews.Unregister(context, this);
    }

    public void FocusContent()
    {
        // with no rows (loading, or an empty folder) the view itself holds the keyboard: left alone, XAML hands it to the menu bar
        IsTabStop = rows.Count == 0;
        var taken = rows.Count == 0 ? Focus(FocusState.Programmatic) : List.Focus(FocusState.Programmatic);
        wantsFocus = !taken; // not up yet: when it is loaded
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
        if (id == context.PaneId) Show();
    }

    private void Show()
    {
        var pane = context.Pane;
        var nowTagged = pane.TaggedFiles != null;
        if ((!Equals(search, pane.Search) && (search == null) != (pane.Search == null)) || nowTagged != tagged)
        {
            // results take the place of the folder's rows, and the folder's take theirs back: a new list, not a few changes
            shownFolder = null;
            pendingScroll = null;
        }
        tagged = nowTagged;
        search = pane.Search;
        searchRoot = pane.Search == null ? null : pane.Path;
        if (folder == null || !PathUtil.Same(folder, pane.Path))
        {
            folder = pane.Path;
            pendingScroll = null;
            arrived.Restart();
            ListPreferences.Arrive(context.Window, context.PaneId);
        }
        ApplyLayout(Effective(ListPreferences.Columns(context.Window, context.PaneId)));

        var entries = context.Entries;
        Empty.Text = search != null ? context.Window.PaneNotice?.Invoke(context.PaneId) ?? "No results."
            : tagged ? Tags.TagPanes.For(context.Window).Notice(context.PaneId) ?? "No files are tagged." : "This folder is empty.";
        Empty.Visibility = entries.State == LoadState.Loaded && entries.Entries.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        if (!ReferenceEquals(requested, entries.Entries)) _ = ShowRowsAsync(entries.Entries);
        else TryRestoreScroll();
    }

    private async Task ShowRowsAsync(IReadOnlyList<FileEntry> next)
    {
        requested = next;
        var mine = ++ticket;
        if (rows.Count == 0 || next.Count == 0 || !PathUtil.Same(shownFolder, folder))
        {
            Reset(next);
            return;
        }
        var old = shown;
        var diff = old.Count + next.Count <= BackgroundThreshold
            ? ListDiff.Between(old, next)
            : await Task.Run(() => ListDiff.Between(old, next));
        if (mine != ticket) return; // a newer listing is on its way: it compares with the rows still on screen
        if (diff == null) Reset(next);
        else Apply(next, diff);
    }

    /// <summary>Starts over: another folder, a new sort, or too much changed to say what.</summary>
    private void Reset(IReadOnlyList<FileEntry> next)
    {
        var takeFocus = wantsFocus || HasFocus();
        var sameFolder = PathUtil.Same(shownFolder, folder);
        // a click the model has not heard of yet: it counts in the folder it was made in, and nowhere else
        if (telling && sameFolder)
        {
            telling = false;
            Tell();
        }
        telling = false;
        // the same folder in the same order (a great many files came or went): stay where the user was
        var stay = sameFolder && shownSort == context.Pane.Sort && pendingScroll == null ? SaveScrollState() : null;
        var clock = Stopwatch.StartNew();
        var made = new RowList(next.Select(MakeRow));
        if (made.Count == 0 && takeFocus)
        {
            // move the keyboard off the rows BEFORE they go
            rows = made;
            FocusContent();
        }
        applying = true;
        rows.SelectionAsked -= OnSelectionAsked;
        rows = made;
        rows.SelectionAsked += OnSelectionAsked;
        shown = next;
        shownFolder = folder;
        shownSort = context.Pane.Sort;
        rows.Preselect(ModelRows()); // before the list sees them: rows made for the screen ask whether they are selected
        List.ItemsSource = rows;
        applying = false;
        selected = ReadSelection();
        if (rows.Count == 0) return;

        List.UpdateLayout(); // a ListView takes the keyboard only once its rows have containers
        AlignHeader();
        if (pendingScroll != null) TryRestoreScroll();
        else if (stay != null) Scroll(stay);
        else if (!selected.IsEmpty) List.ScrollIntoView(rows[selected.Ranges[0].First]);
        else Scroller?.ChangeView(null, 0, null, true);
        if (takeFocus) FocusContent();
        LogShown(clock.ElapsedMilliseconds);
        NotifyVisible();
    }

    /// <summary>The folder changed on disk: only the rows that differ are touched, so scroll, selection and focus stay.</summary>
    private void Apply(IReadOnlyList<FileEntry> next, ListDiff diff)
    {
        var clock = Stopwatch.StartNew();
        var takeFocus = HasFocus();
        var atTop = Scroller is { VerticalOffset: 0 };
        // a click the model has not heard of yet is newer than its selection: keep the list's (the rows carry it), and tell after
        var unheard = telling;
        telling = false;
        applying = true;
        for (var i = diff.Removed.Count - 1; i >= 0; i--) rows.RemoveAt(diff.Removed[i]);
        foreach (var i in diff.Inserted) rows.Insert(i, MakeRow(next[i]));
        foreach (var i in diff.Changed)
            if (rows[i].Update(next[i])) _ = LoadIconAsync(rows[i]);
        shown = next;
        if (!unheard) ShowRanges(ModelRows());
        applying = false;
        selected = ReadSelection();
        if (unheard) Tell();
        NotifyVisible();
        if (!diff.IsEmpty)
        {
            if (takeFocus && rows.Count == 0) FocusContent();
            List.UpdateLayout();
            if (atTop) Scroller?.ChangeView(null, 0, null, true); // what arrives at the top is seen
            if (takeFocus && !HasFocus()) FocusContent();
            context.Window.Services.Log.Write(
                $"list updated -{diff.Removed.Count} +{diff.Inserted.Count} ~{diff.Changed.Count} in {clock.ElapsedMilliseconds} ms");
        }
        TryRestoreScroll();
    }

    // MARK: folder sizes (w_27)

    private bool visibleQueued;

    /// <summary>What is on screen changed: told once the layout has settled, so the panel knows its first and last row.</summary>
    private void NotifyVisible()
    {
        if (visibleQueued) return;
        visibleQueued = true;
        DispatcherQueue.TryEnqueue(() =>
        {
            visibleQueued = false;
            ListSizeSeam.RaiseVisible(context.PaneId);
        });
    }

    private void OnSizeCells()
    {
        if (List.ItemsPanelRoot == null) return;
        foreach (var container in List.ItemsPanelRoot.Children.OfType<SelectorItem>())
            if (List.ItemFromContainer(container) is RowItem { Entry.IsDirectory: true } row) row.RefreshSize();
    }

    /// <summary>The rows the pane lists and which of them are on screen (null: no list is up, or it shows search results).</summary>
    public static (IReadOnlyList<FileEntry> Listed, int First, int Last)? Visible(PaneId pane)
    {
        if (!Live.TryGetValue(pane, out var weak) || !weak.TryGetTarget(out var view) || view.search != null) return null;
        if (view.List.ItemsPanelRoot is not ItemsStackPanel panel || panel.FirstVisibleIndex < 0) return (view.shown, 0, -1);
        return (view.shown, panel.FirstVisibleIndex, Math.Min(panel.LastVisibleIndex, view.shown.Count - 1));
    }

    private RowItem MakeRow(FileEntry entry) =>
        new(entry) { SearchRoot = searchRoot, SearchScope = search?.Scope ?? SearchScope.Subfolders, Note = search == null ? null : SearchNotes.For(context.PaneId, entry.Path) };

    private void LogShown(long rowsMilliseconds)
    {
        var count = rows.Count;
        var log = context.Window.Services.Log;
        void Painted(object? sender, object args)
        {
            CompositionTarget.Rendering -= Painted;
            log.Write($"list shown {count} rows, {arrived.ElapsedMilliseconds} ms after the folder was asked, rows in {rowsMilliseconds} ms");
        }
        CompositionTarget.Rendering += Painted;
    }

    // MARK: rows

    private void OnContainer(ListViewBase sender, ContainerContentChangingEventArgs args)
    {
        if (args.InRecycleQueue || args.Item is not RowItem row) return;
        row.IsCut = CutMarks.Contains(row.Entry.Path);
        AutomationProperties.SetAutomationId(args.ItemContainer, "entry:" + row.Entry.Path);
        AutomationProperties.SetName(args.ItemContainer, row.Entry.Name); // whole, whatever the list shows
        if (args.ItemContainer.ContentTemplateRoot is ColumnsPanel panel)
        {
            panel.Layout = layout;
            var name = panel.FindName("NameText") as TextBlock;
            var snippet = panel.FindName("SnippetText") as TextBlock;
            if (name != null) Watch(name);
            ApplyTags(panel, row, args.ItemContainer);
            // after the x:Bind has set the plain text (it would take the bold runs away again); one callback per phase
            args.RegisterUpdateCallback(1, (_, a) =>
            {
                if (a.Item is not RowItem current) return;
                if (name != null) MarkMatch(name, current.Name);
                // set here, not x:Bind-ed: a folder's rows (no snippet) then cost nothing for it while scrolling
                if (snippet != null && (current.Snippet.Length > 0 || snippet.Text.Length > 0 || snippet.Inlines.Count > 0))
                {
                    if (snippet.Text != current.Snippet) snippet.Text = current.Snippet;
                    ToolTipService.SetToolTip(snippet, current.Note == null ? null : current.SnippetTip);
                    MarkMatch(snippet, current.Snippet);
                }
            });
        }
        if (row.IconRequested) return;
        row.IconRequested = true;
        var icons = context.Window.Services.Icons;
        if (icons.TryCached(row.Entry.Path, row.Entry.IsDirectory, out var image, row.Entry.IsLink)) row.Icon = image;
        else _ = LoadIconAsync(row);
    }

    /// <summary>The dots and the Tags column of a row: what the tag store knows now (it reads the rest, and says when it has).</summary>
    private void ApplyTags(ColumnsPanel panel, RowItem row, UIElement container)
    {
        var look = TagStore.Look(row.Entry.Path);
        if (panel.FindName("TagDots") is Tags.TagDotsStrip dots) dots.Show(look);
        if (panel.FindName("TagsText") is TextBlock text && text.Text != Tags.TagLooks.Names(look)) text.Text = Tags.TagLooks.Names(look);
        AutomationProperties.SetHelpText(container, Tags.TagLooks.Label(look) ?? "");
    }

    private void OnTagsChanged(IReadOnlyCollection<string> paths)
    {
        if (List.ItemsPanelRoot == null) return;
        var some = paths.Count > 0 ? new HashSet<string>(paths, PathUtil.Comparer) : null;
        foreach (var container in List.ItemsPanelRoot.Children.OfType<SelectorItem>())
            if (container.ContentTemplateRoot is ColumnsPanel panel && List.ItemFromContainer(container) is RowItem row
                && (some == null || some.Contains(PathUtil.Normalize(row.Entry.Path))))
                ApplyTags(panel, row, container);
    }

    private async Task LoadIconAsync(RowItem row) =>
        row.Icon = await context.Window.Services.Icons.LoadAsync(row.Entry.Path, row.Entry.IsDirectory, row.Entry.IsLink);

    /// <summary>A name that is cut off has the whole of it as a tooltip (and for Narrator, as the row's help text).</summary>
    private void Watch(TextBlock name)
    {
        if (watched.TryGetValue(name, out _))
        {
            Tip(name);
            return;
        }
        watched.Add(name, name);
        name.IsTextTrimmedChanged += (sender, _) => Tip(sender);
        name.RegisterPropertyChangedCallback(TextBlock.TextProperty, (sender, _) => Tip((TextBlock)sender));
        Tip(name);
    }

    private static void Tip(TextBlock name)
    {
        var full = name.IsTextTrimmed ? name.Text : null;
        ToolTipService.SetToolTip(name, full);
        for (var at = VisualTreeHelper.GetParent(name); at != null; at = VisualTreeHelper.GetParent(at))
            if (at is ListViewItem container)
            {
                AutomationProperties.SetHelpText(container, full ?? "");
                return;
            }
    }

    /// <summary>A search result shows the part of its name that matched in bold; a row of a folder shows plain text again.</summary>
    private void MarkMatch(TextBlock name, string text)
    {
        var wanted = search?.Text.Trim();
        var ranges = string.IsNullOrEmpty(wanted) ? [] : NameFolding.MatchRanges(wanted, text);
        if (ranges.Count == 0)
        {
            if (marked.TryGetValue(name, out _))
            {
                marked.Remove(name);
                name.Inlines.Clear();
                name.Text = text;
            }
            return;
        }
        marked.AddOrUpdate(name, name);
        name.Inlines.Clear();
        var at = 0;
        foreach (var range in ranges)
        {
            if (range.Start > at) name.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = text[at..range.Start] });
            name.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run
            {
                Text = text.Substring(range.Start, range.Length), FontWeight = Microsoft.UI.Text.FontWeights.Bold,
            });
            at = range.End;
        }
        if (at < text.Length) name.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = text[at..] });
    }

    /// <summary>For the tests: the names on screen with the stretches drawn in bold, and the Folder column's texts.</summary>
    public static object? Describe(PaneId pane)
    {
        if (!Live.TryGetValue(pane, out var weak) || !weak.TryGetTarget(out var view) || view.List.ItemsPanelRoot == null) return null;
        var rows = new List<object>();
        foreach (var container in view.List.ItemsPanelRoot.Children.OfType<SelectorItem>())
        {
            if (container.ContentTemplateRoot is not ColumnsPanel panel || panel.FindName("NameText") is not TextBlock name
                || view.List.ItemFromContainer(container) is not RowItem row) continue;
            var bold = name.Inlines.OfType<Microsoft.UI.Xaml.Documents.Run>()
                .Where(r => r.FontWeight.Weight >= 700).Select(r => r.Text).ToList();
            var snippetBold = panel.FindName("SnippetText") is TextBlock snippet
                ? snippet.Inlines.OfType<Microsoft.UI.Xaml.Documents.Run>().Where(r => r.FontWeight.Weight >= 700).Select(r => r.Text).ToList()
                : [];
            var dots = panel.FindName("TagDots") as Tags.TagDotsStrip;
            rows.Add(new
            {
                name = row.Name, text = name.Text, bold, where = row.Where, found = row.Snippet, foundBold = snippetBold, foundTip = row.SnippetTip,
                dots = dots?.Colors.Select(c => c.ToString().ToLowerInvariant()).ToList(),
                tags = panel.FindName("TagsText") is TextBlock tagsText ? tagsText.Text : "",
            });
        }
        return new
        {
            searching = view.search != null,
            tagged = view.tagged,
            folderColumn = view.layout.IsVisible(ListColumnId.Folder),
            order = view.layout.Visible.Select(c => c.Key()).ToList(),
            rows,
        };
    }

    // MARK: cut items and renaming (the Features/FileOps seam)

    private void OnCutChanged()
    {
        foreach (var row in rows) row.IsCut = CutMarks.Contains(row.Entry.Path);
    }

    public Canvas RenameLayer => Renaming;

    public event Action? Scrolled;

    private int IndexOf(string path)
    {
        for (var i = 0; i < shown.Count && i < rows.Count; i++)
            if (PathUtil.Comparer.Equals(shown[i].Path, path)) return i;
        return -1;
    }

    public Rect? LocateName(string path)
    {
        var at = IndexOf(path);
        if (at < 0) return null;
        List.ScrollIntoView(rows[at]);
        List.UpdateLayout();
        return NameRect(path);
    }

    public Rect? NameRect(string path)
    {
        var at = IndexOf(path);
        if (at < 0 || List.ContainerFromIndex(at) is not ListViewItem { ContentTemplateRoot: ColumnsPanel panel }
            || panel.FindName("NameText") is not TextBlock name || name.ActualHeight == 0) return null;
        var where = name.TransformToVisual(Renaming).TransformBounds(new Rect(0, 0, name.ActualWidth, name.ActualHeight));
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
        if (at >= 0) FocusRow(at);
    }

    // MARK: selection

    public IndexRanges ReadSelection() => rows.Selected;

    private void ShowRanges(IndexRanges target)
    {
        var now = ReadSelection();
        foreach (var range in now.Except(target).Ranges) List.DeselectRange(new ItemIndexRange(range.First, (uint)range.Length));
        foreach (var range in target.Except(now).Ranges) List.SelectRange(new ItemIndexRange(range.First, (uint)range.Length));
    }

    /// <summary>The rows the model's selection names.</summary>
    private IndexRanges ModelRows()
    {
        var selection = context.Pane.Selection;
        if (selection.Count == 0 || shown.Count == 0) return IndexRanges.Empty;
        var wanted = new HashSet<string>(selection, PathUtil.Comparer);
        var ranges = new List<RowRange>();
        var first = -1;
        for (var i = 0; i < shown.Count; i++)
        {
            if (wanted.Contains(shown[i].Path))
            {
                if (first < 0) first = i;
            }
            else if (first >= 0)
            {
                ranges.Add(new RowRange(first, i - 1));
                first = -1;
            }
        }
        if (first >= 0) ranges.Add(new RowRange(first, shown.Count - 1));
        return IndexRanges.Of(ranges);
    }

    private void OnSelectionChanged(object sender, SelectionChangedEventArgs e) => OnSelectionAsked();

    /// <summary>
    /// One click is several changes (let go of everything, then select the row): the model hears once, when they are all made.
    /// </summary>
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

    /// <summary>The list's selection is the user's: the model hears of it.</summary>
    private void Tell()
    {
        var now = ReadSelection();
        var paths = new string[now.Count];
        var at = 0;
        foreach (var row in now.Indices()) paths[at++] = rows[row].Entry.Path;

        int? previous = null;
        if (context.Pane.Anchor is { } anchored)
            for (var i = 0; i < shown.Count && previous == null; i++)
                if (PathUtil.Comparer.Equals(shown[i].Path, anchored)) previous = i;
        var anchor = RowSelection.Anchor(selected, now, previous, shiftWasDown);
        selected = now;

        pushing = true;
        context.Window.Model.SetListedSelection(context.PaneId, paths, anchor is { } a ? rows[a].Entry.Path : null);
        pushing = false;
    }

    private void OnModelSelection(PaneId id)
    {
        if (id != context.PaneId || pushing || applying) return;
        telling = false; // the model's word is newer than a change of the list's that it has not heard of yet
        applying = true;
        ShowRanges(ModelRows());
        applying = false;
        selected = ReadSelection();
    }

    // MARK: Shift

    // The stock list ADDS a Shift+click's range to what is selected, and Shift+arrows never give a row back. In Explorer (and on
    // the Mac) both select exactly the rows from the anchor to where the user went; only Ctrl+Shift adds.

    private void OnShiftClick(object sender, PointerRoutedEventArgs args)
    {
        if (!IsDown(VirtualKey.Shift) || IsDown(VirtualKey.Control) || marquee?.IsActive == true
            || args.GetCurrentPoint(List).Properties.PointerUpdateKind != Microsoft.UI.Input.PointerUpdateKind.LeftButtonReleased) return;
        if (RowOf(args.OriginalSource as DependencyObject) is not { } row) return;
        var anchor = AnchorRow(); // as it was before the list's own change is told
        DispatcherQueue.TryEnqueue(() => SelectFrom(anchor, row)); // and after the list has made that change
    }

    private int? RowOf(DependencyObject? element)
    {
        for (var at = element; at != null && !ReferenceEquals(at, List); at = VisualTreeHelper.GetParent(at))
            if (at is ListViewItem container) return List.IndexFromContainer(container) is var i && i >= 0 ? i : null;
        return null;
    }

    private int? AnchorRow()
    {
        if (context.Pane.Anchor is not { } anchor) return null;
        for (var i = 0; i < shown.Count; i++)
            if (PathUtil.Comparer.Equals(shown[i].Path, anchor)) return i;
        return null;
    }

    private void SelectFrom(int? anchor, int target)
    {
        if (target >= rows.Count) return;
        var from = anchor is { } a && a < rows.Count ? a : target;
        applying = true;
        ShowRanges(IndexRanges.Span(Math.Min(from, target), Math.Max(from, target)));
        applying = false;
        shiftWasDown = true;
        telling = false;
        Tell();
    }

    /// <summary>Shift+Up / Down / Home / End / Page Up / Page Down, from the row that has the keyboard.</summary>
    private bool ShiftKey(VirtualKey key)
    {
        if (XamlRoot == null || RowOf(FocusManager.GetFocusedElement(XamlRoot) as DependencyObject) is not { } at) return false;
        var page = Math.Max(1, (int)((Scroller?.ViewportHeight ?? 0) / RowHeight) - 1);
        int? to = key switch
        {
            VirtualKey.Up => at - 1,
            VirtualKey.Down => at + 1,
            VirtualKey.PageUp => at - page,
            VirtualKey.PageDown => at + page,
            VirtualKey.Home => 0,
            VirtualKey.End => rows.Count - 1,
            _ => null,
        };
        if (to is not { } wanted) return false;
        var target = Math.Clamp(wanted, 0, rows.Count - 1);
        SelectFrom(AnchorRow() ?? at, target);
        FocusRow(target);
        return true;
    }

    private void FocusRow(int row)
    {
        List.ScrollIntoView(rows[row]);
        List.UpdateLayout();
        (List.ContainerFromIndex(row) as Control)?.Focus(FocusState.Keyboard);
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
        if (IsDown(VirtualKey.Shift) && !IsDown(VirtualKey.Control) && !IsDown(VirtualKey.Menu))
        {
            if (ShiftKey(args.Key)) args.Handled = true;
            return;
        }
        // Home and End select, also when the keyboard is already on that row (where the stock list does nothing)
        if (args.Key is not (VirtualKey.Home or VirtualKey.End) || rows.Count == 0) return;
        if (IsDown(VirtualKey.Control) || IsDown(VirtualKey.Shift) || IsDown(VirtualKey.Menu)) return;
        args.Handled = true;
        SelectOnly(args.Key == VirtualKey.Home ? 0 : rows.Count - 1);
    }

    private void SelectOnly(int row)
    {
        if (row < 0 || row >= rows.Count) return;
        applying = true;
        ShowRanges(IndexRanges.Rows(row));
        applying = false;
        shiftWasDown = false;
        Tell();
        FocusRow(row);
    }

    private void Open(RowItem row)
    {
        telling = false;
        context.Window.Model.SetSelection(context.PaneId, [row.Entry.Path]);
        _ = context.Window.RunAsync("file.open", context.PaneId);
    }

    private void OnDoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        // a double-click on a row opens it; on empty space or the scroll bar it does nothing
        for (var at = e.OriginalSource as DependencyObject; at != null && !ReferenceEquals(at, List); at = VisualTreeHelper.GetParent(at))
        {
            if (at is not ListViewItem container) continue;
            if (List.ItemFromContainer(container) is RowItem row)
            {
                Open(row);
                e.Handled = true;
            }
            return;
        }
    }

    // MARK: columns

    private void ApplyLayout(ListColumnLayout next)
    {
        var changed = !layout.Equals(next);
        layout = next;
        header.Show(next, context.Pane.Sort);
        if (!changed) return;
        if (List.ItemsPanelRoot is { } panel)
            foreach (var container in panel.Children.OfType<SelectorItem>())
                if (container.ContentTemplateRoot is ColumnsPanel line) line.Layout = next;
    }

    private ListColumnLayout Effective(ListColumnLayout saved)
    {
        var next = search == null ? saved.WithVisible(false, ListColumnId.Folder) : saved.WithVisible(true, ListColumnId.Folder).MovedVisible(ListColumnId.Folder, 1);
        // a search of the text inside files adds what it found, right after the folder
        return search?.Match == SearchMatch.NameAndContents
            ? next.WithVisible(true, ListColumnId.Match).MovedVisible(ListColumnId.Match, 2)
            : next.WithVisible(false, ListColumnId.Match);
    }

    private void Remember(ListColumnLayout next)
    {
        ApplyLayout(next);
        // the Folder column belongs to the results: the folder's remembered columns do not keep it
        ListPreferences.SetColumns(context.Window, context.PaneId, next.WithVisible(false, ListColumnId.Folder).WithVisible(false, ListColumnId.Match));
    }

    /// <summary>The header starts where the rows' columns do (the list style decides that).</summary>
    private void AlignHeader()
    {
        if (Scroller is not { } viewer || List.ItemsPanelRoot?.Children.OfType<SelectorItem>().FirstOrDefault()?.ContentTemplateRoot
                is not FrameworkElement line) return;
        var left = line.TransformToVisual(List).TransformPoint(new Point(0, 0)).X + viewer.HorizontalOffset;
        if (left >= 0) HeaderSlide.Margin = new Thickness(left, 0, 0, 0);
    }

    private void OnFitRequested(PaneId id, ListColumnId? column)
    {
        if (id == context.PaneId) _ = FitAsync(column);
    }

    private async Task FitAsync(ListColumnId? only)
    {
        var entries = shown;
        var columns = only is { } one ? [one] : layout.Visible;
        // the longest few texts of each column, found off the UI thread; only those are measured
        var widest = await Task.Run(() => columns.Select(column => (column, texts: ColumnFit.Widest(entries.Select(e => Text(e, column))))).ToList());
        var next = layout;
        foreach (var (column, texts) in widest)
        {
            var width = Measure(column.Title(), "CaptionTextBlockStyle") + 16; // and the sort arrow
            foreach (var text in texts)
                width = Math.Max(width, Measure(text, null) + (column == ListColumnId.Name ? 24 : 0)); // and the icon
            next = next.WithWidth(Math.Ceiling(width) + ColumnsPanel.Gap + 2, column);
        }
        Remember(next);
    }

    private string Text(FileEntry entry, ListColumnId column) => column switch
    {
        ListColumnId.Name => entry.Name,
        ListColumnId.Date => Formatting.DateText(entry),
        ListColumnId.Created => entry.Created is { } utc ? Formatting.FormatDate(utc.ToLocalTime()) : "",
        ListColumnId.Kind => entry.Kind,
        ListColumnId.Match => SearchNotes.For(context.PaneId, entry.Path)?.Snippet ?? "",
        ListColumnId.Folder => searchRoot == null ? "" : SearchText.FolderOf(searchRoot, entry.Path, search?.Scope ?? SearchScope.Subfolders),
        ListColumnId.Tags => Tags.TagLooks.Names(TagStore.Look(entry.Path)),
        _ => Formatting.SizeText(entry),
    };

    private static double Measure(string text, string? style)
    {
        var block = new TextBlock { Text = text };
        if (style != null) block.Style = (Style)Application.Current.Resources[style];
        block.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        return block.DesiredSize.Width;
    }

    // MARK: scrolling

    public ScrollViewer? Scroller
    {
        get
        {
            if (scroller != null) return scroller;
            scroller = Find<ScrollViewer>(List);
            if (scroller != null) scroller.ViewChanged += (_, _) =>
            {
                Slide.X = -scroller.HorizontalOffset;
                Scrolled?.Invoke();
                NotifyVisible();
            };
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

    public int RowCount => rows.Count;

    public double RowHeight =>
        List.ItemsPanelRoot?.Children.OfType<SelectorItem>().FirstOrDefault(c => c.ActualHeight > 0)?.ActualHeight ?? 28;

    public double RowRight => HeaderSlide.Margin.Left + layout.TotalWidth;

    void IMarqueeHost.ShowSelection(IndexRanges target) => ShowRanges(target);

    void IMarqueeHost.Selecting(bool on)
    {
        applying = on;
        if (!on) Tell();
    }

    public ScrollState? SaveScrollState()
    {
        if (Scroller is not { } viewer || rows.Count == 0) return null;
        var height = RowHeight;
        var top = Math.Clamp((int)(viewer.VerticalOffset / height), 0, rows.Count - 1);
        return new ScrollState("list", rows[top].Entry.Path, viewer.VerticalOffset - top * height, viewer.VerticalOffset);
    }

    public void RestoreScrollState(ScrollState state)
    {
        if (state.ViewMode != "list") return;
        pendingScroll = state;
        TryRestoreScroll();
    }

    /// <summary>Once the rows of the folder are in.</summary>
    private void TryRestoreScroll()
    {
        if (pendingScroll is not { } state || rows.Count == 0 || context.Entries.State != LoadState.Loaded
            || !ReferenceEquals(shown, context.Entries.Entries)) return;
        pendingScroll = null;
        List.UpdateLayout();
        Scroll(state);
    }

    private void Scroll(ScrollState state)
    {
        var top = -1;
        for (var i = 0; i < shown.Count && top < 0; i++)
            if (PathUtil.Comparer.Equals(shown[i].Path, state.TopPath)) top = i;
        Scroller?.ChangeView(null, top >= 0 ? top * RowHeight + state.Delta : state.Offset, null, true);
    }

    // MARK: the test seam

    /// <summary>
    /// Under test only: a test cannot drag without moving the real mouse, so it writes the gesture's steps into this box
    /// ("press x y file row replace", "move x y", "release", "cancel", "home", "end", "header-menu size", "save-scroll",
    /// "restore-scroll", "select-all", "refresh", "bench-scroll"), points in the list's own coordinates.
    /// </summary>
    private void AddTestSeam()
    {
        var box = new TextBox
        {
            Width = 1, Height = 1, MinWidth = 0, MinHeight = 0, Opacity = 0, IsTabStop = false,
            HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Bottom,
        };
        AutomationProperties.SetAutomationId(box, "list.test");
        Grid.SetRow(box, 1);
        Root.Children.Add(box);
        ScrollState? saved = null;
        box.TextChanged += (_, _) =>
        {
            var words = box.Text.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            if (words.Length == 0) return;
            Point At() => new(double.Parse(words[1], System.Globalization.CultureInfo.InvariantCulture),
                double.Parse(words[2], System.Globalization.CultureInfo.InvariantCulture));
            switch (words[0])
            {
                case "press": marquee.Press(At(), words[3] == "file", words[4] == "row", Enum.Parse<MarqueeMode>(words[5], true)); break;
                case "move": marquee.Move(At()); break;
                case "release": marquee.Finish(); break;
                case "cancel": marquee.Cancel(); break;
                case "home": SelectOnly(0); break;
                case "end": SelectOnly(rows.Count - 1); break;
                case "header-menu": header.ShowMenu(ListColumns.FromKey(words[1])!.Value); break;
                case "select-all": _ = context.Window.RunAsync("edit.select-all", context.PaneId); break;
                case "refresh": _ = context.Window.RunAsync("view.refresh", context.PaneId); break;
                case "bench-scroll": BenchScroll(); break;
                case "save-scroll": saved = SaveScrollState(); break;
                case "restore-scroll": if (saved != null) RestoreScrollState(saved); break;
            }
            context.Window.Services.Log.Write($"test {box.Text} -> selected {ReadSelection()} offset {Scroller?.VerticalOffset:0} row {RowHeight:0} right {RowRight:0}");
        };
    }

    /// <summary>
    /// Under test only: scrolls by itself, a frame at a time, and logs how long the frames took — so the benchmark measures the
    /// list and not the test's own calls. First 3 s of steady scrolling, then 40 jumps across the whole folder.
    /// </summary>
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
            context.Window.Services.Log.Write(string.Create(System.Globalization.CultureInfo.InvariantCulture,
                $"bench {phase} frames={sorted.Count} p50={sorted[sorted.Count / 2]:0} p95={sorted[sorted.Count * 95 / 100]:0} max={sorted[^1]:0} over50={sorted.Count(g => g > 50)} offset={viewer.VerticalOffset:0} height={viewer.ScrollableHeight:0}"));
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
