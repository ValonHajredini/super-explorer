using System.Runtime.CompilerServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.ContextMenu;
using SuperExplorer.App.Features.DetailsList;
using SuperExplorer.App.Features.DragDrop;
using SuperExplorer.App.Features.FileOps;
using SuperExplorer.App.Features.IconView;
using SuperExplorer.App.Features.TypeSelect;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.Foundation;
using Windows.System;

namespace SuperExplorer.App.Features.ColumnView;

/// <summary>
/// Miller columns: the folder you opened, then one column more for every folder you select, and a preview column for a file. The
/// model stays the truth — the pane is in the folder of the deepest column that has a selection — and the columns are drawn from a
/// <see cref="ColumnPlan"/> (Core), which is also how the view tells what the model now says. See README (w_38).
/// </summary>
public sealed partial class ColumnsView : UserControl, IRenameableView
{
    private static readonly ConditionalWeakTable<WindowContext, ColumnsView> Current = [];

    private readonly PaneContext context;
    private readonly List<ColumnFolder> columns = [];
    private readonly ScrollViewer scroller;
    private PreviewColumn? preview;
    private string? root, arrivedIn;
    private ColumnPlan? plan;
    /// <summary>The view changes the selection of its own lists (or runs the model's change into them).</summary>
    private bool applying;
    private bool subscribed, wantsFocus, userChange;
    private Task navigating = Task.CompletedTask;
    private int focusedDepth;
    private int arrows;

    public ColumnsView(PaneContext context)
    {
        this.context = context;
        InitializeComponent();
        scroller = Scroller;
        Current.AddOrUpdate(context.Window, this);
        ContextRequested += OnContextRequested;
        scroller.ViewChanged += (_, _) => Scrolled?.Invoke();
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
            foreach (var column in columns) column.StopOwn();
        };
        Show();
    }

    public FrameworkElement Element => this;

    private WindowContext Window => context.Window;

    private void Subscribe()
    {
        if (subscribed) return;
        subscribed = true;
        Window.Model.PaneChanged += OnPaneChanged;
        Window.Model.SelectionChanged += OnModelSelection;
        CutMarks.Changed += OnCutChanged;
        Tags.TagStore.For(Window.Services).Changed += OnTagsChanged;
        Services.PreferencesStore.NamesChanged += OnNamesChanged;
        RenameViews.Register(context, this);
    }

    private void Unsubscribe()
    {
        if (!subscribed) return;
        subscribed = false;
        Window.Model.PaneChanged -= OnPaneChanged;
        Window.Model.SelectionChanged -= OnModelSelection;
        CutMarks.Changed -= OnCutChanged;
        Tags.TagStore.For(Window.Services).Changed -= OnTagsChanged;
        Services.PreferencesStore.NamesChanged -= OnNamesChanged;
        RenameViews.Unregister(context, this);
    }

    // MARK: the keyboard

    /// <summary>The keyboard goes to the column the pane is in (the deepest one that has a selection), else the last one.</summary>
    public void FocusContent()
    {
        var target = columns.FirstOrDefault(c => c.FollowsPane) ?? columns.LastOrDefault();
        if (target == null) { wantsFocus = true; return; }
        wantsFocus = !FocusColumn(target);
    }

    private static bool FocusColumn(ColumnFolder column)
    {
        var item = column.List.SelectedItems.OfType<ColumnItem>().FirstOrDefault();
        if (item != null && column.List.ContainerFromItem(item) is Control container) return container.Focus(FocusState.Programmatic);
        return column.List.Focus(FocusState.Programmatic);
    }

    private bool HasFocus() => FocusedIn(this);

    private bool FocusedIn(DependencyObject within)
    {
        if (XamlRoot == null) return false;
        for (var at = FocusManager.GetFocusedElement(XamlRoot) as DependencyObject; at != null; at = VisualTreeHelper.GetParent(at))
            if (ReferenceEquals(at, within)) return true;
        return false;
    }

    // MARK: following the model

    private void OnPaneChanged(PaneId id)
    {
        if (id == context.PaneId && context.Pane.ViewMode == ColumnViewFeature.Mode) Show();
    }

    private void OnModelSelection(PaneId id)
    {
        if (id == context.PaneId && !applying) Show();
    }

    private void OnCutChanged()
    {
        foreach (var column in columns)
            foreach (var item in column.Items) item.IsCut = CutMarks.Contains(item.Entry.Path);
    }

    private void OnNamesChanged()
    {
        foreach (var column in columns)
            foreach (var item in column.Items) item.Refresh();
    }

    /// <summary>Is this path a folder? Asked of the rows the columns hold, never of the disk.</summary>
    private bool IsFolder(string path)
    {
        var parent = PathUtil.Parent(path);
        foreach (var column in columns)
            if (PathUtil.Same(column.Folder, parent) && column.Find(path) is { } item) return item.Entry.IsDirectory;
        var entries = context.Entries;
        if (entries.State == LoadState.Loaded && PathUtil.Same(context.Pane.Path, parent))
            return entries.Entries.FirstOrDefault(e => PathUtil.Comparer.Equals(e.Path, path))?.IsDirectory == true;
        // not read yet: a column that already shows its contents says it is a folder
        return columns.Any(c => PathUtil.Same(c.Folder, path));
    }

    private FileEntry? EntryOf(string path)
    {
        var parent = PathUtil.Parent(path);
        foreach (var column in columns)
            if (PathUtil.Same(column.Folder, parent) && column.Find(path) is { } item) return item.Entry;
        return null;
    }

    /// <summary>Draws what the model says: the columns, what each has selected, and the preview.</summary>
    private void Show()
    {
        if (!subscribed) return;
        var pane = context.Pane;
        if (arrivedIn == null || !PathUtil.Same(arrivedIn, pane.Path))
        {
            arrivedIn = pane.Path;
            ListPreferences.Arrive(Window, context.PaneId); // the folder's remembered sort
        }
        root = ColumnLayout.Root(root, pane.Path);
        var selection = pane.Selection;
        var wanted = ColumnPlan.Make(root, pane.Path, selection, selection.Count == 1 && IsFolder(selection[0]));
        var takeFocus = wantsFocus || HasFocus();
        var before = columns.Count + (preview != null ? 1 : 0);
        Arrange(wanted);
        plan = wanted;
        var hasPreview = ShowPreview(pane);
        if (columns.Count + (hasPreview ? 1 : 0) > before) ScrollToEnd();
        if (takeFocus && !HasFocus()) FocusContent();
    }

    private void Arrange(ColumnPlan wanted)
    {
        var folders = wanted.Columns.Select(c => c.Folder).ToList();
        var keep = 0;
        while (keep < columns.Count && keep < folders.Count && PathUtil.Same(columns[keep].Folder, folders[keep])) keep++;
        for (var i = columns.Count - 1; i >= keep; i--)
        {
            Strip.Children.Remove(columns[i].Host);
            columns[i].Dispose();
            columns.RemoveAt(i);
        }
        var widths = ColumnViewState.Widths(Window);
        for (var i = keep; i < folders.Count; i++)
        {
            var column = Make(folders[i], i, widths.WidthAt(i));
            columns.Add(column);
            Strip.Children.Insert(Math.Min(i, Strip.Children.Count), column.Host); // the preview column, if any, stays last
        }
        var pane = context.Pane;
        for (var i = 0; i < columns.Count; i++)
        {
            var column = columns[i];
            column.Wanted = wanted.Columns[i].Selected;
            column.FollowsPane = PathUtil.Same(column.Folder, pane.Path);
            if (column.FollowsPane) Feed(column);
            else Own(column);
            SyncSelection(column);
        }
    }

    private ColumnFolder Make(string folder, int depth, double width)
    {
        var column = new ColumnFolder(folder, depth, width, (DataTemplate)Resources["ColumnItemTemplate"], (Style)Resources["ColumnItemStyle"]);
        var list = column.List;
        var divider = new ColumnDivider(depth, () => column.Host.Width);
        divider.Resizing += w => column.Host.Width = w;
        divider.Resized += w =>
        {
            column.Host.Width = w;
            ColumnViewState.Record(Window, columns.Select(c => c.Host.Width).ToList());
            Scrolled?.Invoke();
        };
        column.Host.Children.Add(divider);
        list.ContainerContentChanging += OnContainer;
        list.SelectionChanged += (_, _) => OnListSelection(column);
        list.DoubleTapped += (_, e) => OnDoubleTapped(column, e);
        list.Tapped += (_, e) => OnTapped(column, e);
        list.PreviewKeyDown += (_, e) => OnKeyDown(column, e);
        list.GotFocus += (_, _) => focusedDepth = column.Depth;
        list.Loaded += (_, _) =>
        {
            if (FindScroller(list) is { } inner) inner.ViewChanged += (_, _) => Scrolled?.Invoke();
        };
        // the files drag out of a column; what is dropped goes into the folder under the pointer, else this column's own folder
        FileDragSource.Attach(context, list, null, item => (item as ColumnItem)?.Entry);
        DropTargets.Attach(Window, list, args => SiteAt(column, DropTargets.Under(args, list)));
        TypeSelector.Attach(list, Window, new TypeSelectHost(
            () => column.Items.Count, i => column.Items[i].Name, () => RuntimeHelpers.GetHashCode(column.Shown), i => SelectOnly(column, i)));
        return column;
    }

    private DropSite SiteAt(ColumnFolder column, IEnumerable<DependencyObject> under)
    {
        foreach (var at in under)
        {
            if (at is not SelectorItem container) continue;
            if (column.List.ItemFromContainer(container) is ColumnItem { Entry.IsDirectory: true } item)
                return ViewDrops.Folder(context, item.Entry.Path, container);
            break;
        }
        return new DropSite(context.PaneId, column.Folder, "background", null, () => _ = Window.Model.NavigateAsync(context.PaneId, column.Folder));
    }

    // MARK: what a column lists

    /// <summary>The column of the pane's folder lists what the pane lists, so rename, new folder and the clipboard see the same rows.</summary>
    private void Feed(ColumnFolder column)
    {
        column.StopOwn();
        var entries = context.Entries;
        switch (entries.State)
        {
            case LoadState.Loaded: Replace(column, entries.Entries); break;
            case LoadState.Failed: column.Fail(entries.Error?.Message ?? "This folder can’t be shown."); break;
        }
    }

    /// <summary>Rows come and go under a list: its selection changing with them is no choice of the user's.</summary>
    private void Replace(ColumnFolder column, IReadOnlyList<FileEntry> rows)
    {
        var was = applying;
        applying = true;
        try { column.SetEntries(rows); }
        finally { applying = was; }
    }

    /// <summary>Any other column follows its folder itself: a change on disk reloads that column and no other.</summary>
    private void Own(ColumnFolder column)
    {
        var pane = context.Pane;
        if (column.Own == null)
        {
            var ticket = ++column.Ticket;
            column.Raw = null;
            column.Own = Window.Services.Directories.Subscribe(column.Folder, listing =>
                ticket == column.Ticket ? ListedAsync(column, listing, ticket) : Task.CompletedTask);
            if (column.Own.Cached is { } remembered) _ = ListedAsync(column, remembered, ticket);
            _ = column.Own.RefreshAsync();
        }
        else if (column.Raw != null && column.DisplayedAs != (pane.ShowHidden, pane.Sort))
            _ = ListedAsync(column, new DirectoryListing(column.Folder, column.Raw), column.Ticket);
    }

    private async Task ListedAsync(ColumnFolder column, DirectoryListing listing, int ticket)
    {
        if (listing.Failed)
        {
            if (ticket != column.Ticket || column.FollowsPane) return;
            column.Raw = null;
            column.Fail(FolderError.Describe(listing.Folder, listing.ErrorCode, listing.SystemMessage).Message);
            return;
        }
        var pane = context.Pane;
        var shown = (pane.ShowHidden, pane.Sort);
        var rows = listing.Entries;
        var filter = Window.Model.EntryFilter?.Invoke(pane);
        IEnumerable<FileEntry> Narrowed() => filter == null ? rows : filter(rows);
        var display = rows.Count < 3_000
            ? EntryPipeline.Display(Narrowed(), shown.ShowHidden, shown.Sort)
            : await Task.Run(() => EntryPipeline.Display(Narrowed(), shown.ShowHidden, shown.Sort));
        if (ticket != column.Ticket || column.FollowsPane) return;
        column.Raw = rows;
        column.DisplayedAs = shown;
        Replace(column, display);
        SyncSelection(column);
        // the folder this column shows may be the one the pane's selection sits in, now that its rows are known
        Show();
    }

    // MARK: rows

    private void OnContainer(ListViewBase sender, ContainerContentChangingEventArgs args)
    {
        if (args.Item is not ColumnItem item) return;
        if (args.InRecycleQueue)
        {
            item.Release();
            return;
        }
        AutomationProperties.SetAutomationId(args.ItemContainer, "entry:" + item.Entry.Path);
        AutomationProperties.SetName(args.ItemContainer, item.Name);
        item.IsCut = CutMarks.Contains(item.Entry.Path);
        ApplyTags(args.ItemContainer, item);
        if (item.Picture != null) return;
        item.Loading?.Cancel();
        var loading = item.Loading = new CancellationTokenSource();
        _ = LoadIconAsync(item, loading.Token);
    }

    /// <summary>The tag dots of a row: what the tag store knows now (it reads the rest and says when it has).</summary>
    private void ApplyTags(SelectorItem container, ColumnItem item)
    {
        var look = Tags.TagStore.For(Window.Services).Look(item.Entry.Path);
        if (container.ContentTemplateRoot is FrameworkElement root && root.FindName("TagDots") is Tags.TagDotsStrip dots) dots.Show(look);
        AutomationProperties.SetHelpText(container, Tags.TagLooks.Label(look) ?? "");
    }

    private void OnTagsChanged(IReadOnlyCollection<string> paths)
    {
        var some = paths.Count > 0 ? new HashSet<string>(paths, PathUtil.Comparer) : null;
        foreach (var column in columns)
            foreach (var item in column.Items)
                if ((some == null || some.Contains(PathUtil.Normalize(item.Entry.Path))) && column.List.ContainerFromItem(item) is SelectorItem container)
                    ApplyTags(container, item);
    }

    private async Task LoadIconAsync(ColumnItem item, CancellationToken cancellation)
    {
        try
        {
            var pixels = (int)Math.Round(16 * (XamlRoot?.RasterizationScale ?? 1));
            var icon = await IconViewState.IconAsync(Window, item.Entry, pixels, cancellation);
            if (!cancellation.IsCancellationRequested) item.Picture = icon;
        }
        catch (OperationCanceledException) { }
        catch (Exception error) { Window.Services.Log.Write($"no icon for {item.Entry.Path}: {error.Message}"); }
    }

    // MARK: selection

    /// <summary>Makes a column's list select what the model wants it to.</summary>
    private void SyncSelection(ColumnFolder column)
    {
        var list = column.List;
        var now = list.SelectedItems.OfType<ColumnItem>().Select(i => i.Entry.Path).ToHashSet(PathUtil.Comparer);
        var target = new HashSet<string>(column.Wanted.Where(w => column.Index.ContainsKey(w)), PathUtil.Comparer);
        if (now.SetEquals(target)) return;
        var was = applying;
        applying = true;
        try
        {
            if (target.Count == 0) list.SelectedItems.Clear();
            else if (target.Count == column.Items.Count && target.Count > 1) list.SelectAll();
            else
            {
                foreach (var item in list.SelectedItems.OfType<ColumnItem>().Where(i => !target.Contains(i.Entry.Path)).ToList())
                    list.SelectedItems.Remove(item);
                foreach (var path in target)
                    if (!now.Contains(path) && column.Find(path) is { } item) list.SelectedItems.Add(item);
            }
        }
        finally { applying = was; }
        if (!userChange && target.Count > 0 && column.Find(target.First()) is { } first) list.ScrollIntoView(first);
    }

    private void OnListSelection(ColumnFolder column)
    {
        if (applying || !columns.Contains(column)) return;
        var selected = column.List.SelectedItems.OfType<ColumnItem>().ToList();
        // in the order shown, as the model keeps it
        var paths = selected.OrderBy(i => column.Index.TryGetValue(i.Entry.Path, out var at) ? at : int.MaxValue)
            .Select(i => i.Entry.Path).ToList();
        Choose(column, paths, selected.Count == 1 && selected[0].Entry.IsDirectory);
    }

    /// <summary>
    /// The user selected <paramref name="paths"/> in a column: the pane goes to the folder of the deepest column that has a selection
    /// (<see cref="ColumnPlan.PaneTarget"/>), which closes the columns after this one.
    /// </summary>
    private void Choose(ColumnFolder column, IReadOnlyList<string> paths, bool isFolder)
    {
        var pane = context.Pane;
        var wanted = ColumnPlan.Make(root ?? column.Folder, column.Folder, paths, isFolder);
        var (path, selection) = wanted.PaneTarget;
        userChange = true;
        applying = true; // the model's answers to this are no news to the lists
        try
        {
            if (PathUtil.Same(path, pane.Path))
                Window.Model.SetListedSelection(context.PaneId, paths.Count == selection.Count ? paths : selection, null);
            else navigating = Window.Model.NavigateAsync(context.PaneId, path, selection);
        }
        finally { applying = false; }
        try { Show(); }
        finally { userChange = false; }
    }

    private void SelectOnly(ColumnFolder column, int index)
    {
        if (index < 0 || index >= column.Items.Count) return;
        var item = column.Items[index];
        column.List.SelectedItems.Clear();
        column.List.SelectedItems.Add(item);
        column.List.ScrollIntoView(item);
        column.List.UpdateLayout();
        (column.List.ContainerFromItem(item) as Control)?.Focus(FocusState.Keyboard);
    }

    // MARK: keys and opening

    private static bool IsDown(VirtualKey key) =>
        Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);

    private void OnKeyDown(ColumnFolder column, KeyRoutedEventArgs args)
    {
        if (args.Key is not (VirtualKey.Left or VirtualKey.Right) || IsDown(VirtualKey.Control) || IsDown(VirtualKey.Menu) || IsDown(VirtualKey.Shift))
            return;
        args.Handled = true;
        arrows++;
        if (args.Key == VirtualKey.Left) Leave(column);
        else Enter(column);
    }

    /// <summary>Right on a selected folder: the keyboard goes into its column, on its first row.</summary>
    private void Enter(ColumnFolder column)
    {
        var at = columns.IndexOf(column);
        if (at < 0 || at + 1 >= columns.Count) return;
        var selected = column.List.SelectedItems.OfType<ColumnItem>().ToList();
        if (selected.Count != 1 || !selected[0].Entry.IsDirectory) return;
        var next = columns[at + 1];
        if (next.Items.Count == 0) { next.List.Focus(FocusState.Keyboard); return; }
        SelectOnly(next, 0);
    }

    /// <summary>Left: the keyboard goes back to the column on the left, which keeps its selected folder (its contents stay shown).</summary>
    private void Leave(ColumnFolder column)
    {
        var at = columns.IndexOf(column);
        if (at <= 0) return; // the first column has nowhere to go
        var previous = columns[at - 1];
        var selected = previous.List.SelectedItems.OfType<ColumnItem>().ToList();
        if (selected.Count == 1) Choose(previous, [selected[0].Entry.Path], selected[0].Entry.IsDirectory);
        FocusColumn(previous);
    }

    /// <summary>A click on the folder that is already selected brings the pane back to it (its own column becomes the last one).</summary>
    private void OnTapped(ColumnFolder column, TappedRoutedEventArgs args)
    {
        var at = args.OriginalSource as DependencyObject;
        while (at != null && at is not SelectorItem) at = VisualTreeHelper.GetParent(at);
        if (at is not SelectorItem container || column.List.ItemFromContainer(container) is not ColumnItem { Entry.IsDirectory: true } item) return;
        if (column.List.SelectedItems.Count != 1 || !column.List.SelectedItems.Contains(item) || PathUtil.Same(context.Pane.Path, column.Folder)) return;
        Choose(column, [item.Entry.Path], true);
    }

    private void OnDoubleTapped(ColumnFolder column, DoubleTappedRoutedEventArgs args)
    {
        var at = args.OriginalSource as DependencyObject;
        while (at != null && at is not SelectorItem) at = VisualTreeHelper.GetParent(at);
        if (at is not SelectorItem container || column.List.ItemFromContainer(container) is not ColumnItem item) return;
        args.Handled = true;
        if (!column.FollowsPane || !column.List.SelectedItems.Contains(item)) Choose(column, [item.Entry.Path], item.Entry.IsDirectory);
        _ = Window.RunAsync("file.open", context.PaneId);
    }

    // MARK: the right-click

    /// <summary>
    /// A right-click in a column first makes that column the pane's (the item under the pointer becomes the selection, empty space
    /// makes the column's folder the pane's folder), then asks for the menu as the other views do.
    /// </summary>
    private void OnContextRequested(UIElement sender, ContextRequestedEventArgs args)
    {
        if (args.Handled) return;
        ColumnFolder? column = null;
        ColumnItem? item = null;
        FrameworkElement? element = null;
        for (var at = args.OriginalSource as DependencyObject; at != null && !ReferenceEquals(at, this); at = VisualTreeHelper.GetParent(at))
        {
            if (at is TextBox) return;
            if (column != null) continue;
            if (at is SelectorItem container)
            {
                column = columns.FirstOrDefault(c => ReferenceEquals(container.FindAncestor<ListView>(), c.List));
                item = (container as ListViewItem)?.Content as ColumnItem;
                element = container;
            }
            else if (at is ListView list)
            {
                column = columns.FirstOrDefault(c => ReferenceEquals(c.List, list));
                element = list;
            }
        }
        if (column == null || element == null) return; // the preview column and the rest are the pane's own
        args.Handled = true;
        var pointed = args.TryGetPosition(this, out _);
        _ = ContextAsync(column, item, pointed, element);
    }

    private async Task ContextAsync(ColumnFolder column, ColumnItem? item, bool pointed, FrameworkElement element)
    {
        navigating = Task.CompletedTask;
        if (item != null)
        {
            // one of several selected in the pane's own column keeps them all; anything else becomes the selection
            if (!column.FollowsPane || !column.List.SelectedItems.Contains(item))
                Choose(column, [item.Entry.Path], item.Entry.IsDirectory);
        }
        else if (!PathUtil.Same(column.Folder, context.Pane.Path))
        {
            // empty space of another column: that folder is the one the menu is about
            navigating = Window.Model.NavigateAsync(context.PaneId, column.Folder);
            Show();
        }
        await navigating;
        await ContextMenus.RightClickAsync(Window, item?.Entry.Path, pointed, element);
    }

    // MARK: the preview column

    private bool ShowPreview(PaneState pane)
    {
        FileEntry? file = null;
        if (pane.Selection.Count == 1 && !IsFolder(pane.Selection[0])) file = EntryOf(pane.Selection[0]);
        if (file == null)
        {
            if (preview != null)
            {
                Strip.Children.Remove(preview);
                preview.Release();
                preview = null;
            }
            return false;
        }
        if (preview == null)
        {
            preview = new PreviewColumn(Window);
            Strip.Children.Add(preview);
        }
        preview.Show(file);
        return true;
    }

    private void ScrollToEnd() => DispatcherQueue.TryEnqueue(() =>
    {
        scroller.UpdateLayout();
        scroller.ChangeView(scroller.ScrollableWidth, null, null, true);
    });

    private static ScrollViewer? FindScroller(DependencyObject under)
    {
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(under); i++)
        {
            var child = VisualTreeHelper.GetChild(under, i);
            if (child is ScrollViewer found) return found;
            if (FindScroller(child) is { } deeper) return deeper;
        }
        return null;
    }

    // MARK: renaming in place (the Features/FileOps seam)

    public Canvas RenameLayer => Renaming;

    public event Action? Scrolled;

    private (ColumnFolder Column, ColumnItem Item)? Locate(string path)
    {
        var parent = PathUtil.Parent(path);
        foreach (var column in columns)
            if (PathUtil.Same(column.Folder, parent) && column.Find(path) is { } item) return (column, item);
        return null;
    }

    public Rect? LocateName(string path)
    {
        if (Locate(path) is not { } found) return null;
        // the column may be off to the right: bring it into view, then its row
        var at = found.Column.Host.TransformToVisual(scroller).TransformPoint(new Point(0, 0));
        if (at.X < 0 || at.X + found.Column.Host.ActualWidth > scroller.ViewportWidth)
        {
            scroller.ChangeView(Math.Max(0, scroller.HorizontalOffset + at.X), null, null, true);
            scroller.UpdateLayout();
        }
        found.Column.List.ScrollIntoView(found.Item);
        found.Column.List.UpdateLayout();
        return NameRect(path);
    }

    public Rect? NameRect(string path)
    {
        if (Locate(path) is not { } found || found.Column.List.ContainerFromItem(found.Item) is not ListViewItem container
            || container.ContentTemplateRoot is not Grid cell || cell.FindName("NameText") is not TextBlock name || name.ActualHeight == 0)
            return null;
        var where = name.TransformToVisual(Renaming).TransformBounds(new Rect(0, 0, name.ActualWidth, name.ActualHeight));
        return where.Y + where.Height < 0 || where.Y > Renaming.ActualHeight || where.X < 0 || where.X > Renaming.ActualWidth ? null : where;
    }

    public FileEntry? Neighbour(string path, int step)
    {
        if (Locate(path) is not { } found) return null;
        var at = found.Column.Index[found.Item.Entry.Path] + step;
        return at >= 0 && at < found.Column.Shown.Count ? found.Column.Shown[at] : null;
    }

    public void FocusItem(string path)
    {
        if (Locate(path) is not { } found) return;
        found.Column.List.ScrollIntoView(found.Item);
        found.Column.List.UpdateLayout();
        (found.Column.List.ContainerFromItem(found.Item) as Control)?.Focus(FocusState.Programmatic);
    }

    // MARK: tests

    /// <summary>What <c>state.features.column-view</c> says.</summary>
    public static object? TestState(WindowContext window)
    {
        if (!Current.TryGetValue(window, out var view) || window.Model.ActivePane.ViewMode != ColumnViewFeature.Mode) return new { shown = false };
        return view.Describe();
    }

    private object Describe()
    {
        var pane = context.Pane;
        var shownPreview = preview?.Describe();
        return new
        {
            shown = true,
            hidesPreviewPane = Window.Registry.Views[ColumnViewFeature.Mode]?.HidesPreviewPane == true,
            root,
            pane = new { path = pane.Path, selection = pane.Selection.Select(PathUtil.Name).ToList() },
            plan = plan?.Columns.Select(c => new { folder = c.Folder, selected = c.Selected.Select(PathUtil.Name).ToList() }).ToList(),
            focusedDepth,
            arrows,
            scrollX = scroller.HorizontalOffset,
            scrollWidth = scroller.ScrollableWidth,
            savedWidths = ColumnViewState.Widths(Window).Widths,
            widthsSaved = ColumnViewState.Saved,
            columns = columns.Select(c => new
            {
                depth = c.Depth, folder = c.Folder, followsPane = c.FollowsPane, loaded = c.Loaded, count = c.Items.Count, reloads = c.Reloads,
                width = c.Host.Width, message = c.Message.Visibility == Visibility.Visible ? c.Message.Text : null,
                names = c.Shown.Take(300).Select(e => e.Name).ToList(),
                selected = c.List.SelectedItems.OfType<ColumnItem>().Select(i => i.Entry.Name).ToList(),
                hasFocus = FocusedIn(c.List),
            }).ToList(),
            preview = preview == null ? null : new
            {
                path = preview.Entry?.Path, name = shownPreview?.Name, kind = shownPreview?.Kind, size = shownPreview?.Size,
                created = shownPreview?.Created, modified = shownPreview?.Modified, hasPicture = preview.HasPicture, hasThumbnail = preview.HasThumbnail,
            },
        };
    }
}

internal static class ColumnTreeExtensions
{
    public static T? FindAncestor<T>(this DependencyObject from) where T : DependencyObject
    {
        for (var at = VisualTreeHelper.GetParent(from); at != null; at = VisualTreeHelper.GetParent(at))
            if (at is T found) return found;
        return null;
    }
}
