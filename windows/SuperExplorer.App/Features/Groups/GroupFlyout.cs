using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Shapes;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.System;

namespace SuperExplorer.App.Features.Groups;

/// <summary>
/// One group opened: its name (click to rename in place), its folders (open one, take one out), Add Folder, the seven colours,
/// Show in sidebar, Ungroup. A flyout on the group's tile; its content is built again whenever the groups change.
/// </summary>
internal sealed class GroupFlyout
{
    private readonly WindowContext window;
    private readonly PaneId pane;
    private readonly string groupId;
    private readonly GroupsStore store;
    private readonly Flyout flyout = new() { Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.Bottom };
    private bool editing;
    private string query = "";
    private const int Columns = 4;

    public GroupFlyout(WindowContext window, PaneId pane, string groupId)
    {
        this.window = window;
        this.pane = pane;
        this.groupId = groupId;
        store = GroupsStore.For(window.Services);
        flyout.Opened += (_, _) =>
        {
            IsOpen = true;
            GroupsUi.SetOpen(window, groupId);
            store.Changed += Changed;
        };
        flyout.Closed += (_, _) =>
        {
            IsOpen = false;
            store.Changed -= Changed;
            if (GroupsUi.OpenGroup(window) == groupId) GroupsUi.SetOpen(window, null);
            editing = false;
            query = "";
        };
        Build();
    }

    public Flyout Flyout => flyout;
    public bool IsOpen { get; private set; }

    public void Show(FrameworkElement anchor, bool rename)
    {
        Build(rename);
        void Go()
        {
            try { flyout.ShowAt(anchor); }
            catch (Exception e) when (e is ArgumentException or System.Runtime.InteropServices.COMException) { } // the tile went away
        }
        if (anchor.IsLoaded && anchor.ActualWidth > 0) Go();
        else
        {
            // a tile that was made a moment ago is not in the tree yet
            RoutedEventHandler? once = null;
            once = (_, _) =>
            {
                anchor.Loaded -= once;
                Go();
            };
            anchor.Loaded += once;
        }
    }

    private void Changed()
    {
        if (store.Book.Group(groupId) == null) flyout.Hide();
        else if (!editing) Build();
    }

    private void Build(bool rename = false)
    {
        if (store.Book.Group(groupId) is not { } group) return;
        var away = store.IsAway(groupId);
        var panel = new StackPanel { Width = 372, Spacing = 10 };
        AutomationProperties.SetAutomationId(panel, "groups.popover");

        // name
        var title = new Grid { ColumnSpacing = 8 };
        title.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        title.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        title.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var dot = new Ellipse { Width = 12, Height = 12, Fill = GroupsUi.Brush(group.Color), VerticalAlignment = VerticalAlignment.Center };
        title.Children.Add(dot);
        var name = new TextBlock
        {
            Text = group.Name, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        AutomationProperties.SetAutomationId(name, "groups.name");
        AutomationProperties.SetName(name, group.Name);
        Grid.SetColumn(name, 1);
        title.Children.Add(name);
        var pencil = new Button
        {
            Content = new FontIcon { Glyph = "", FontSize = 12 }, Padding = new Thickness(6), Background = null,
            BorderThickness = new Thickness(0),
        };
        AutomationProperties.SetAutomationId(pencil, "groups.rename-button");
        AutomationProperties.SetName(pencil, "Rename group");
        ToolTipService.SetToolTip(pencil, "Rename group");
        Grid.SetColumn(pencil, 2);
        title.Children.Add(pencil);
        void BeginRename()
        {
            editing = true;
            var field = new TextBox { Text = group.Name, SelectionStart = 0, SelectionLength = group.Name.Length };
            AutomationProperties.SetAutomationId(field, "groups.name-field");
            AutomationProperties.SetName(field, "Group name");
            var done = false;
            void Finish(bool keep)
            {
                if (done) return;
                done = true;
                editing = false;
                if (keep) store.Rename(groupId, field.Text);
                else Build();
            }
            field.KeyDown += (_, e) =>
            {
                if (e.Key == VirtualKey.Enter) { Finish(true); e.Handled = true; }
                else if (e.Key == VirtualKey.Escape) { Finish(false); e.Handled = true; }
            };
            field.LostFocus += (_, _) => Finish(true);
            title.Children.Remove(name);
            Grid.SetColumn(field, 1);
            title.Children.Add(field);
            pencil.Visibility = Visibility.Collapsed;
            field.Loaded += (_, _) => field.Focus(FocusState.Programmatic);
            field.Focus(FocusState.Programmatic);
        }
        pencil.Click += (_, _) => BeginRename();
        name.Tapped += (_, _) => BeginRename();
        panel.Children.Add(title);

        // subtitle
        var parent = PathUtil.Name(group.Parent);
        var subtitle = new TextBlock
        {
            Text = GroupText.FolderCount(group.Folders.Count) + " · in " + (parent.Length > 0 ? parent : group.Parent) + (away ? " · away" : ""),
            Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"], Opacity = 0.75,
        };
        AutomationProperties.SetAutomationId(subtitle, "groups.subtitle");
        panel.Children.Add(subtitle);

        // search, then the folders: four to a row
        var search = new TextBox { PlaceholderText = "Search folders", Text = query };
        AutomationProperties.SetAutomationId(search, "groups.search");
        AutomationProperties.SetName(search, "Search folders in this group");
        var grid = new Grid { ColumnSpacing = 4, RowSpacing = 4 };
        for (var c = 0; c < Columns; c++) grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var none = new TextBlock
        {
            Text = "No folder matches", HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 12, 0, 12),
            Foreground = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
        };
        AutomationProperties.SetAutomationId(none, "groups.no-match");
        void Fill()
        {
            grid.Children.Clear();
            grid.RowDefinitions.Clear();
            var shown = group.Folders.Where(f => query.Length == 0 || PathUtil.Name(f.Path).Contains(query, StringComparison.CurrentCultureIgnoreCase)).ToList();
            none.Visibility = shown.Count == 0 && group.Folders.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
            for (var i = 0; i < shown.Count; i++)
            {
                if (i % Columns == 0) grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                var tile = FolderTile(shown[i].Path);
                Grid.SetRow(tile, i / Columns);
                Grid.SetColumn(tile, i % Columns);
                grid.Children.Add(tile);
            }
        }
        search.TextChanged += (_, _) =>
        {
            query = search.Text;
            Fill();
        };
        panel.Children.Add(search);
        Fill();
        panel.Children.Add(none);
        panel.Children.Add(new ScrollViewer { Content = grid, MaxHeight = 300, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });

        var add = new Button { Content = "Add folder…", HorizontalAlignment = HorizontalAlignment.Stretch };
        AutomationProperties.SetAutomationId(add, "groups.add-folder");
        add.Click += async (_, _) =>
        {
            var picked = await GroupsUi.PickFolderAsync(window);
            if (picked != null && Directory.Exists(picked)) store.AddFolders(groupId, [picked]);
        };
        panel.Children.Add(add);

        // colours
        var colors = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        foreach (var color in Enum.GetValues<GroupColor>())
        {
            var swatch = new Microsoft.UI.Xaml.Controls.Primitives.ToggleButton
            {
                Width = 30, Height = 30, Padding = new Thickness(0), IsChecked = color == group.Color,
                Content = new Ellipse { Width = 14, Height = 14, Fill = GroupsUi.Brush(color) },
            };
            AutomationProperties.SetAutomationId(swatch, "groups.color:" + color.ToString().ToLowerInvariant());
            AutomationProperties.SetName(swatch, GroupColors.Title(color));
            ToolTipService.SetToolTip(swatch, GroupColors.Title(color));
            var picked = color;
            swatch.Click += (_, _) => store.Recolor(groupId, picked);
            colors.Children.Add(swatch);
        }
        panel.Children.Add(colors);

        var show = new CheckBox { Content = "Show in sidebar", IsChecked = group.ShowInSidebar };
        AutomationProperties.SetAutomationId(show, "groups.show-in-sidebar");
        show.Click += (_, _) => store.SetShowInSidebar(groupId, show.IsChecked == true);
        panel.Children.Add(show);

        var ungroup = new Button { Content = "Ungroup", HorizontalAlignment = HorizontalAlignment.Stretch };
        AutomationProperties.SetAutomationId(ungroup, "groups.ungroup");
        ungroup.Click += (_, _) =>
        {
            flyout.Hide();
            store.Ungroup(groupId);
        };
        panel.Children.Add(ungroup);

        flyout.Content = panel;
        if (rename) panel.Loaded += (_, _) => BeginRename();
    }

    /// <summary>One folder of the group: its system picture over its name; click opens it, the ✕ at the corner takes it out of the group.</summary>
    private FrameworkElement FolderTile(string path)
    {
        var picture = new Image { Width = 40, Height = 40, HorizontalAlignment = HorizontalAlignment.Center };
        AutomationProperties.SetAccessibilityView(picture, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        _ = LoadPictureAsync(picture, path);
        var label = new TextBlock
        {
            Text = PathUtil.Name(path), TextAlignment = TextAlignment.Center, TextWrapping = TextWrapping.Wrap, MaxLines = 2,
            TextTrimming = TextTrimming.CharacterEllipsis, FontSize = 12, HorizontalAlignment = HorizontalAlignment.Center,
        };
        var open = new Button
        {
            Content = new StackPanel { Spacing = 4, Children = { picture, label } },
            HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Center, VerticalContentAlignment = VerticalAlignment.Top,
            Padding = new Thickness(4, 8, 4, 6), Background = null, BorderThickness = new Thickness(0), MinHeight = 84,
        };
        AutomationProperties.SetAutomationId(open, "groups.folder:" + path);
        AutomationProperties.SetName(open, PathUtil.Name(path));
        ToolTipService.SetToolTip(open, path);
        open.Click += (_, _) =>
        {
            flyout.Hide();
            _ = window.Model.NavigateAsync(pane, path);
        };
        var remove = new Button
        {
            Content = new FontIcon { Glyph = "\uE711", FontSize = 9 }, Width = 22, Height = 22, Padding = new Thickness(0),
            HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 2, 2, 0),
            CornerRadius = new CornerRadius(11), Opacity = 0.01, // out of sight until the pointer is over the tile, but still there for a screen reader
        };
        AutomationProperties.SetAutomationId(remove, "groups.remove:" + path);
        AutomationProperties.SetName(remove, $"Remove {PathUtil.Name(path)} from group");
        ToolTipService.SetToolTip(remove, "Remove from group");
        remove.Click += (_, _) => store.RemoveFolder(groupId, path);
        var cell = new Grid { Children = { open, remove } };
        cell.PointerEntered += (_, _) => remove.Opacity = 1;
        cell.PointerExited += (_, _) => remove.Opacity = 0.01;
        remove.GotFocus += (_, _) => remove.Opacity = 1;
        remove.LostFocus += (_, _) => remove.Opacity = 0.01;
        return cell;
    }

    private async Task LoadPictureAsync(Image image, string folder)
    {
        var icon = await window.Services.Icons.LoadAsync(folder, isDirectory: true);
        if (icon != null) image.Source = icon;
    }

    /// <summary>What the flyout shows, for the tests.</summary>
    public object? Describe() => !IsOpen || store.Book.Group(groupId) is not { } g ? null : new
    {
        id = g.Id, name = g.Name, color = g.Color.ToString().ToLowerInvariant(), editing,
        folders = g.Folders.Select(f => f.Path).ToList(), showInSidebar = g.ShowInSidebar,
    };
}
