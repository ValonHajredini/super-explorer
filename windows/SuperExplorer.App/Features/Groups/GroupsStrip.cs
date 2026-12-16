using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Groups;

/// <summary>
/// "Groups in &lt;folder&gt;": one tile per group of the folder the pane is in, above its list. No height while the folder has no
/// group, the pane is searching or shows nothing of the folder. A tile opens the group's flyout.
/// </summary>
internal sealed class GroupsStrip
{
    private sealed class Tile
    {
        public required Button Button { get; init; }
        public required Border Chip { get; init; }
        public required Grid Preview { get; init; }
        public string Key { get; set; } = "";
        public required TextBlock Name { get; init; }
        public required TextBlock Caption { get; init; }
        public required GroupFlyout Flyout { get; init; }
    }

    private readonly PaneContext context;
    private readonly GroupsStore store;
    private readonly Border root = new();
    private readonly TextBlock title = new() { FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 4, 0), Opacity = 0.8 };
    private readonly StackPanel tiles = new() { Orientation = Orientation.Horizontal, Spacing = 8, Padding = new Thickness(0, 0, 0, 0) };
    private readonly Button newTile = new();
    private readonly Dictionary<string, Tile> made = [];
    private bool again;

    public GroupsStrip(PaneContext context)
    {
        this.context = context;
        var window = context.Window;
        store = GroupsStore.For(window.Services);

        AutomationProperties.SetAutomationId(root, "groups.strip");
        AutomationProperties.SetName(root, "Groups");
        AutomationProperties.SetAutomationId(title, "groups.strip-title");
        root.Padding = new Thickness(12, 8, 12, 8);
        root.Visibility = Visibility.Collapsed;
        newTile.Content = new StackPanel
        {
            Orientation = Orientation.Horizontal, Spacing = 6,
            Children = { new FontIcon { Glyph = "", FontSize = 12 }, new TextBlock { Text = "New group" } },
        };
        AutomationProperties.SetAutomationId(newTile, "groups.new-tile");
        AutomationProperties.SetName(newTile, "New group");
        ToolTipService.SetToolTip(newTile, "New group from the selected folders");
        newTile.Click += (_, _) => NewGroup();
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center };
        row.Children.Add(title);
        row.Children.Add(new ScrollViewer
        {
            Content = tiles, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            HorizontalScrollMode = ScrollMode.Auto, VerticalScrollMode = ScrollMode.Disabled,
        });
        row.Children.Add(newTile);
        root.Child = row;

        void PaneChanged(PaneId id)
        {
            if (id == context.PaneId) Update();
        }
        window.Model.PaneChanged += PaneChanged;
        store.Changed += Update;
        window.WhenClosed(() =>
        {
            window.Model.PaneChanged -= PaneChanged;
            store.Changed -= Update;
        });
        Update();
    }

    public FrameworkElement Element => root;

    private void NewGroup()
    {
        var command = context.Window.Registry.Commands["groups.new"];
        var ctx = context.Window.CommandContext(context.PaneId);
        if (command != null && command.IsEnabled(ctx)) _ = command.Run(ctx);
        else
        {
            // nothing selected: an empty group, to fill with Add folder
            var made = store.Create(context.Pane.Path, []);
            GroupsUi.RequestOpen(context.Window, made.Id, rename: true);
        }
    }

    private void Update()
    {
        var pane = context.Pane;
        var shows = pane.Search == null && pane.TaggedFiles == null && context.Entries.State == LoadState.Loaded;
        var groups = shows ? store.Book.GroupsIn(pane.Path) : [];
        root.Visibility = groups.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        if (groups.Count == 0) return;
        var folder = PathUtil.Name(pane.Path);
        title.Text = "Groups in " + (folder.Length > 0 ? folder : pane.Path);

        foreach (var gone in made.Keys.Where(id => groups.All(g => g.Id != id)).ToList())
        {
            if (made[gone].Flyout.IsOpen) made[gone].Flyout.Flyout.Hide();
            tiles.Children.Remove(made[gone].Button);
            made.Remove(gone);
        }
        for (var i = 0; i < groups.Count; i++)
        {
            var group = groups[i];
            if (!made.TryGetValue(group.Id, out var tile)) made[group.Id] = tile = Make(group);
            var away = store.IsAway(group.Id);
            tile.Name.Text = group.Name;
            tile.Caption.Text = GroupText.FolderCount(group.Folders.Count) + (away ? " · away" : "");
            Paint(tile, group.Color);
            Preview(tile, group);
            tile.Button.Opacity = away ? 0.55 : 1;
            AutomationProperties.SetName(tile.Button, $"{group.Name}, {GroupText.FolderCount(group.Folders.Count)}");
            if (i >= tiles.Children.Count || !ReferenceEquals(tiles.Children[i], tile.Button))
            {
                tiles.Children.Remove(tile.Button);
                tiles.Children.Insert(Math.Min(i, tiles.Children.Count), tile.Button);
            }
        }

        // a group asked for by the sidebar or File ▸ New group
        if (GroupsUi.TakeRequest(context.Window, made.Keys) is { } request && !again)
        {
            again = true;
            root.DispatcherQueue.TryEnqueue(() =>
            {
                again = false;
                if (made.TryGetValue(request.Id, out var tile) && root.XamlRoot != null && context.Window.Model.ActivePane.Id == context.PaneId)
                    tile.Flyout.Show(tile.Button, request.Rename);
            });
        }
    }

    /// <summary>The look every tile shares: a quiet card (the system's card fill and hairline), rounded, a fixed height.</summary>
    private static void Card(Button button, bool secondary)
    {
        button.Height = 56;
        button.MinWidth = 0;
        button.VerticalAlignment = VerticalAlignment.Center;
        button.CornerRadius = new CornerRadius(8);
        button.Padding = new Thickness(secondary ? 14 : 8, 0, 14, 0);
        button.BorderThickness = new Thickness(1);
        button.Background = (Brush)Application.Current.Resources["CardBackgroundFillColorDefaultBrush"];
        button.BorderBrush = (Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"];
        if (secondary) button.Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"];
    }

    /// <summary>The group's colour as a soft square behind a folder: tinted, so no colour has to carry the tile on its own.</summary>
    private static void Paint(Tile tile, GroupColor color)
    {
        var c = GroupsUi.Color(color);
        tile.Chip.Background = new SolidColorBrush(Windows.UI.Color.FromArgb(46, c.R, c.G, c.B));
    }

    /// <summary>Up to four of the group's folders as small system folder pictures in a 2 × 2 grid, as on the Mac.</summary>
    private void Preview(Tile tile, FolderGroup group)
    {
        var shown = group.Folders.Take(4).Select(f => f.Path).ToList();
        var key = string.Join("|", shown);
        if (key == tile.Key) return;
        tile.Key = key;
        tile.Preview.Children.Clear();
        for (var i = 0; i < shown.Count; i++)
        {
            var image = new Image { Width = 16, Height = 16, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            AutomationProperties.SetAccessibilityView(image, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
            Grid.SetRow(image, i / 2);
            Grid.SetColumn(image, i % 2);
            tile.Preview.Children.Add(image);
            _ = LoadAsync(image, shown[i], tile, key);
        }
    }

    private async Task LoadAsync(Image image, string folder, Tile tile, string key)
    {
        var icon = await context.Window.Services.Icons.LoadAsync(folder, isDirectory: true);
        if (icon != null && tile.Key == key) image.Source = icon;
    }

    private Tile Make(FolderGroup group)
    {
        // up to four of its folders, small, on a square tinted in the group's colour
        var preview = new Grid { Margin = new Thickness(3), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        for (var i = 0; i < 2; i++)
        {
            preview.RowDefinitions.Add(new RowDefinition { Height = new GridLength(18) });
            preview.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(18) });
        }
        var chip = new Border { Width = 42, Height = 42, CornerRadius = new CornerRadius(8), Child = preview, VerticalAlignment = VerticalAlignment.Center };
        var name = new TextBlock { FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis, MaxWidth = 160 };
        var caption = new TextBlock
        {
            Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
        };
        var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Children = { name, caption } };
        var button = new Button
        {
            Content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center, Children = { chip, text } },
            HorizontalContentAlignment = HorizontalAlignment.Left,
        };
        Card(button, secondary: false);
        AutomationProperties.SetAutomationId(button, "groups.tile:" + group.Id);
        var flyout = new GroupFlyout(context.Window, context.PaneId, group.Id);
        button.Click += (_, _) => flyout.Show(button, rename: false);
        return new Tile { Button = button, Chip = chip, Preview = preview, Name = name, Caption = caption, Flyout = flyout };
    }

    /// <summary>What the strip shows, for the tests.</summary>
    public object Describe() => new
    {
        shown = root.Visibility == Visibility.Visible,
        title = title.Text,
        tiles = tiles.Children.OfType<Button>().Select(b => made.FirstOrDefault(p => ReferenceEquals(p.Value.Button, b)) is { Key: { } id } p
            ? new { id, name = p.Value.Name.Text, caption = p.Value.Caption.Text, open = p.Value.Flyout.IsOpen } : null).Where(t => t != null).ToList(),
        flyout = made.Values.Select(t => t.Flyout.Describe()).FirstOrDefault(d => d != null),
    };
}
