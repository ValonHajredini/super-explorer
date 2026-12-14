using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.DetailsList;

/// <summary>The details view of one pane: Name, Date modified, Type, Size.</summary>
public sealed partial class DetailsListView : UserControl, IPaneView
{
    private readonly PaneContext context;
    private List<RowItem> rows = [];
    private IReadOnlyList<FileEntry>? shown;
    private bool applying;
    private bool wantsFocus;

    public DetailsListView(PaneContext context)
    {
        this.context = context;
        InitializeComponent();
        List.ContainerContentChanging += OnContainer;
        List.SelectionChanged += OnSelectionChanged;
        List.DoubleTapped += OnDoubleTapped;
        List.Activated += Open;
        Loaded += (_, _) =>
        {
            context.Window.Model.PaneChanged += OnPaneChanged;
            Show();
            if (wantsFocus) FocusContent();
        };
        Unloaded += (_, _) => context.Window.Model.PaneChanged -= OnPaneChanged;
    }

    public FrameworkElement Element => this;

    public void FocusContent()
    {
        // with no rows (loading, or an empty folder) the view itself holds the keyboard: left alone, XAML hands it to the menu bar
        IsTabStop = rows.Count == 0;
        var taken = rows.Count == 0 ? Focus(FocusState.Programmatic) : List.Focus(FocusState.Programmatic);
        wantsFocus = !taken; // not up yet: when it is loaded
    }

    private void OnPaneChanged(PaneId id)
    {
        if (id == context.PaneId) Show();
    }

    private void Show()
    {
        var entries = context.Entries;
        Empty.Visibility = entries.State == LoadState.Loaded && entries.Entries.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        if (ReferenceEquals(shown, entries.Entries)) return;
        var takeFocus = wantsFocus || HasFocus();
        shown = entries.Entries;
        var next = entries.Entries.Select(e => new RowItem(e)).ToList();
        if (next.Count == 0 && takeFocus)
        {
            // move the keyboard off the rows BEFORE they go
            rows = next;
            FocusContent();
        }
        rows = next;
        applying = true;
        List.ItemsSource = rows;
        ApplySelection();
        applying = false;
        if (rows.Count == 0 || !takeFocus) return;
        List.UpdateLayout(); // a ListView takes the keyboard only once its rows have containers
        FocusContent();
    }

    private void ApplySelection()
    {
        var selection = context.Pane.Selection;
        if (selection.Count == 0) return;
        var selected = new HashSet<string>(selection, PathUtil.Comparer);
        var first = -1;
        for (var i = 0; i < rows.Count; i++)
        {
            if (!selected.Contains(rows[i].Entry.Path)) continue;
            if (first < 0) first = i;
            List.SelectRange(new Microsoft.UI.Xaml.Data.ItemIndexRange(i, 1));
        }
        if (first >= 0) List.ScrollIntoView(rows[first]);
    }

    private bool HasFocus()
    {
        if (XamlRoot == null) return false;
        for (var at = FocusManager.GetFocusedElement(XamlRoot) as DependencyObject; at != null; at = VisualTreeHelper.GetParent(at))
            if (ReferenceEquals(at, this)) return true;
        return false;
    }

    private void OnContainer(ListViewBase sender, ContainerContentChangingEventArgs args)
    {
        if (args.InRecycleQueue || args.Item is not RowItem row) return;
        AutomationProperties.SetAutomationId(args.ItemContainer, "entry:" + row.Entry.Path);
        AutomationProperties.SetName(args.ItemContainer, row.Name);
        if (row.IconRequested) return;
        row.IconRequested = true;
        var icons = context.Window.Services.Icons;
        if (icons.TryCached(row.Entry.Path, row.Entry.IsDirectory, out var image, row.Entry.IsLink)) row.Icon = image;
        else _ = LoadIconAsync(row);
    }

    private async Task LoadIconAsync(RowItem row) =>
        row.Icon = await context.Window.Services.Icons.LoadAsync(row.Entry.Path, row.Entry.IsDirectory, row.Entry.IsLink);

    private void OnSelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (applying) return;
        context.Window.Model.SetSelection(context.PaneId, List.SelectedItems.Cast<RowItem>().Select(r => r.Entry.Path));
    }

    private void Open(RowItem row)
    {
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
}
