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
        var panel = new StackPanel { Width = 320, Spacing = 10 };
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

        // folders
        var list = new StackPanel { Spacing = 2 };
        foreach (var folder in group.Folders)
        {
            var row = new Grid { ColumnSpacing = 4 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var open = new Button
            {
                Content = new TextBlock { Text = PathUtil.Name(folder.Path), TextTrimming = TextTrimming.CharacterEllipsis },
                HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Left,
                Background = null, BorderThickness = new Thickness(0),
            };
            AutomationProperties.SetAutomationId(open, "groups.folder:" + folder.Path);
            AutomationProperties.SetName(open, PathUtil.Name(folder.Path));
            ToolTipService.SetToolTip(open, folder.Path);
            var path = folder.Path;
            open.Click += (_, _) =>
            {
                flyout.Hide();
                _ = window.Model.NavigateAsync(pane, path);
            };
            row.Children.Add(open);
            var remove = new Button
            {
                Content = new FontIcon { Glyph = "", FontSize = 11 }, Padding = new Thickness(6), Background = null,
                BorderThickness = new Thickness(0),
            };
            AutomationProperties.SetAutomationId(remove, "groups.remove:" + folder.Path);
            AutomationProperties.SetName(remove, $"Remove {PathUtil.Name(folder.Path)} from group");
            ToolTipService.SetToolTip(remove, "Remove from group");
            remove.Click += (_, _) => store.RemoveFolder(groupId, path);
            Grid.SetColumn(remove, 1);
            row.Children.Add(remove);
            list.Children.Add(row);
        }
        panel.Children.Add(new ScrollViewer { Content = list, MaxHeight = 200, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });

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

    /// <summary>What the flyout shows, for the tests.</summary>
    public object? Describe() => !IsOpen || store.Book.Group(groupId) is not { } g ? null : new
    {
        id = g.Id, name = g.Name, color = g.Color.ToString().ToLowerInvariant(), editing,
        folders = g.Folders.Select(f => f.Path).ToList(), showInSidebar = g.ShowInSidebar,
    };
}
