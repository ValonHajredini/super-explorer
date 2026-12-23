using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using SuperExplorer.App.Model;
using SuperExplorer.Core.SuperDrop;
using Windows.System;

namespace SuperExplorer.App.Features.SuperDrop;

/// <summary>
/// The same computers as a table (§17.5): picture and name with its check, system, short ID, road, status. Never a second list: the rows are made
/// from <see cref="SuperDropService.Peers"/> and only sorted. A click on a heading sorts; Enter sends; the right-click menu is the map's.
/// </summary>
internal sealed class SuperDropListView
{
    private static readonly (SuperDropListColumn Column, string Title, double Width)[] Columns =
    [
        (SuperDropListColumn.Name, "Name", 3), (SuperDropListColumn.System, "System", 1.2), (SuperDropListColumn.Id, "ID", 1.4),
        (SuperDropListColumn.Road, "Road", 1), (SuperDropListColumn.Status, "Status", 2),
    ];

    private readonly WindowContext window;
    private readonly SuperDropService service;
    private readonly Grid header = new() { Margin = new Thickness(16, 6, 16, 2), ColumnSpacing = 8 };
    private readonly ListView rows = new() { SelectionMode = ListViewSelectionMode.Single, Margin = new Thickness(8, 0, 8, 0) };
    private SuperDropListColumn sortColumn = SuperDropListColumn.Name;
    private bool ascending = true;

    public Grid Element { get; } = new() { Visibility = Visibility.Collapsed };

    public SuperDropListView(WindowContext window, SuperDropService service)
    {
        this.window = window;
        this.service = service;
        Element.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        Element.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        foreach (var (column, title, width) in Columns)
        {
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(width, GridUnitType.Star) });
            var button = new Button
            {
                Content = title, Padding = new Thickness(4, 2, 4, 2), HorizontalAlignment = HorizontalAlignment.Left,
                Background = new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.Transparent), BorderThickness = new Thickness(0),
            };
            AutomationProperties.SetAutomationId(button, "superdrop.list.header:" + title.ToLowerInvariant());
            AutomationProperties.SetName(button, "Sort by " + title);
            var chosen = column;
            button.Click += (_, _) =>
            {
                if (sortColumn == chosen) ascending = !ascending;
                else { sortColumn = chosen; ascending = true; }
                Render();
            };
            Grid.SetColumn(button, header.ColumnDefinitions.Count - 1);
            header.Children.Add(button);
        }
        AutomationProperties.SetAutomationId(rows, "superdrop.list");
        AutomationProperties.SetName(rows, "Computers");
        Element.Children.Add(header);
        Grid.SetRow(rows, 1);
        Element.Children.Add(rows);
        rows.KeyDown += OnKeyDown;
    }

    public SuperDropListColumn SortColumn => sortColumn;
    public bool Ascending => ascending;

    public void Focus() => rows.Focus(FocusState.Programmatic);

    /// <summary>The rows the service's computers make (the list's and the test state's).</summary>
    public IReadOnlyList<SuperDropListRow> Rows() => SuperDropListSort.Sorted(service.Peers.Select(Row), sortColumn, ascending);

    internal static SuperDropListRow Row(SuperDropPeerView peer) => new(peer.Id, peer.Name, SuperDropMapText.SystemWord(peer.Hello.OS), peer.Id.Short,
        peer.Road is { } road ? SuperDropRoads.Word(road) ?? "" : "", Status(peer), peer.Offline, peer.Trusted);

    private static string Status(SuperDropPeerView peer) =>
        peer.Blocked ? SuperDropMapText.Blocked : peer.AnotherNetwork ? SuperDropMapText.OnAnotherNetwork : peer.LastSeenText ?? peer.Incompatible?.Subtitle
        ?? (peer.LookalikeOf is { } twin ? SuperDropTrustText.LookalikeWarning(twin) : "");

    public void Render()
    {
        var selected = (rows.SelectedItem as ListViewItem)?.Tag as SuperDropId ?? service.Selected;
        rows.Items.Clear();
        var views = service.Peers.ToDictionary(p => p.Id);
        foreach (var row in Rows())
        {
            var peer = views[row.Id];
            var item = new ListViewItem { Tag = row.Id, Content = Content(peer, row) };
            AutomationProperties.SetAutomationId(item, "superdrop.list.row:" + row.Id.Text);
            AutomationProperties.SetName(item, peer.Label);
            item.ContextFlyout = SuperDropMenus.ForPeer(window, service, peer);
            rows.Items.Add(item);
            if (row.Id == selected) rows.SelectedItem = item;
        }
        rows.SelectionChanged -= OnSelected;
        rows.SelectionChanged += OnSelected;
    }

    private void OnSelected(object sender, SelectionChangedEventArgs args)
    {
        if ((rows.SelectedItem as ListViewItem)?.Tag is SuperDropId id && service.Selected != id) service.Selected = id;
    }

    private FrameworkElement Content(SuperDropPeerView peer, SuperDropListRow row)
    {
        var grey = peer.Offline || peer.AnotherNetwork || peer.Blocked;
        var grid = new Grid { ColumnSpacing = 8, MinHeight = 36 };
        foreach (var (_, _, width) in Columns) grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(width, GridUnitType.Star) });
        var name = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        name.Children.Add(SuperDropLook.Identicon(grid, new SuperDropIdenticon(peer.Id, peer.Hello.Colour), 3, grey));
        var text = new TextBlock { Text = peer.Name, VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis, Foreground = SuperDropLook.Brush(Element, grey ? "TextFillColorSecondaryBrush" : "TextFillColorPrimaryBrush") };
        AutomationProperties.SetAutomationId(text, "superdrop.list.name:" + peer.Id.Text);
        name.Children.Add(text);
        if (peer.Trusted) name.Children.Add(SuperDropLook.TrustedMark(Element));
        grid.Children.Add(name);
        void Cell(int column, string value)
        {
            var block = new TextBlock
            {
                Text = value, VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis,
                Foreground = SuperDropLook.Brush(Element, "TextFillColorSecondaryBrush"),
            };
            Grid.SetColumn(block, column);
            grid.Children.Add(block);
        }
        Cell(1, row.System);
        Cell(2, row.ShortId);
        Cell(3, row.Road);
        Cell(4, row.Status);
        return grid;
    }

    private void OnKeyDown(object sender, KeyRoutedEventArgs args)
    {
        if (args.Key == VirtualKey.Enter && (rows.SelectedItem as ListViewItem)?.Tag is SuperDropId id)
        {
            args.Handled = true;
            _ = SuperDropActions.SendAsync(window, service, id);
        }
    }
}
