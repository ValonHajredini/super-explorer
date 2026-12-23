using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using SuperExplorer.App.Features.DragDrop;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.ApplicationModel.DataTransfer;
using Windows.Storage;

namespace SuperExplorer.App.Features.DropStack;

/// <summary>
/// The Drop Stack's card at the top of the sidebar: empty it is a dashed place to drop files on; with items it shows the fan of the
/// last three (the handle a drag takes the whole stack out by), the count, "N items from M folders · size", the list (five rows
/// high, the rest scrolls), Move all / Copy all and "Keep the stack after moving". Stock controls and the system's brushes.
/// </summary>
internal sealed class DropStackCard
{
    private const int RowsShown = 5, RowHeight = 34, RowsBuilt = 300;
    private readonly WindowContext window;
    private readonly DropStackStore store;
    private readonly Border card = new()
    {
        Margin = new Thickness(8, 4, 8, 6), Padding = new Thickness(8), CornerRadius = new CornerRadius(6), BorderThickness = new Thickness(1),
        AllowDrop = true,
    };
    private readonly StackPanel content = new() { Spacing = 6 };
    private string? shown;

    public DropStackCard(WindowContext window)
    {
        this.window = window;
        store = DropStackStore.For(window.Services);
        card.Background = (Brush)Application.Current.Resources["CardBackgroundFillColorDefaultBrush"];
        card.BorderBrush = (Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"];
        card.Child = content;
        AutomationProperties.SetAutomationId(card, "dropstack.card");
        AutomationProperties.SetName(card, "Drop Stack");

        var menu = new MenuFlyout();
        var hide = new MenuFlyoutItem { Text = "Hide Drop Stack" };
        AutomationProperties.SetAutomationId(hide, "dropstack.menu:hide");
        hide.Click += (_, _) => _ = window.RunAsync("view.toggle-drop-stack");
        menu.Items.Add(hide);
        card.ContextFlyout = menu;

        // files dropped here are collected, never moved: the source is told "copy" so it never believes they left
        card.DragEnter += (_, args) => Over(args);
        card.DragOver += (_, args) => Over(args);
        card.DragLeave += (_, _) => Lit(false);
        card.Drop += async (_, args) =>
        {
            Lit(false);
            if (!Takes(args)) return;
            args.Handled = true;
            var deferral = args.GetDeferral();
            try { await store.AddAsync(await FileDrag.ReadAsync(args.DataView)); }
            finally { deferral.Complete(); }
        };

        store.Attach(window);
        store.Changed += Render;
        window.WhenClosed(() => store.Changed -= Render);
        Render();
    }

    public FrameworkElement Element => card;

    private bool Takes(DragEventArgs args) =>
        !store.Hidden && DropTargets.CarriesFiles(args.DataView) && !(FileDrag.IsOwn(args.DataView) && IsOurOwnDrag());

    // the stack dragged back onto its own card adds nothing
    private bool IsOurOwnDrag() => store.Dragging != null;

    private void Over(DragEventArgs args)
    {
        if (!Takes(args))
        {
            args.AcceptedOperation = DataPackageOperation.None;
            return;
        }
        args.Handled = true;
        args.AcceptedOperation = args.AllowedOperations.HasFlag(DataPackageOperation.Copy) ? DataPackageOperation.Copy
            : args.AllowedOperations.HasFlag(DataPackageOperation.Link) ? DataPackageOperation.Link : DataPackageOperation.None;
        args.DragUIOverride.IsCaptionVisible = true;
        args.DragUIOverride.Caption = "Add to Drop Stack";
        Lit(true);
    }

    private void Lit(bool on) => card.BorderBrush = (Brush)Application.Current.Resources[on ? "AccentFillColorDefaultBrush" : "CardStrokeColorDefaultBrush"];

    // MARK: drawing

    private void Render()
    {
        card.Visibility = store.Hidden ? Visibility.Collapsed : Visibility.Visible;
        // a card nobody changed is not built again (a 2 second look that found nothing new must not flicker a list)
        var signature = Signature();
        if (signature == shown) return;
        shown = signature;
        content.Children.Clear();
        if (store.Paths.Count == 0)
        {
            content.Children.Add(EmptyZone());
            if (store.Notice is { } empty) content.Children.Add(Note(empty));
            return;
        }
        content.Children.Add(Header());
        content.Children.Add(Toggles());
        if (store.Expanded) content.Children.Add(List());
        content.Children.Add(Buttons());
        content.Children.Add(Keep());
        if (store.Notice is { } notice) content.Children.Add(Note(notice));
    }

    private string Signature() => string.Join('\n', new[]
    {
        store.Hidden.ToString(), store.Keep.ToString(), store.Expanded.ToString(), store.Busy.ToString(),
        store.Summary.Text, store.Notice?.Text ?? "", store.Notice?.Problem.ToString() ?? "",
    }.Concat(store.Paths.Take(RowsBuilt).Select(p =>
    {
        var s = store.StateOf(p);
        return $"{p}|{s.Status}|{s.Vanishing}|{s.Reason}|{store.IsDirectory(p)}";
    })));

    private static TextBlock Text(string text, string style, string? id = null)
    {
        var block = new TextBlock { Text = text, Style = (Style)Application.Current.Resources[style], TextTrimming = TextTrimming.CharacterEllipsis };
        if (id != null) AutomationProperties.SetAutomationId(block, id);
        return block;
    }

    private static Button Command(string text, string id, bool accent = false)
    {
        var button = new Button
        {
            Content = text, HorizontalAlignment = HorizontalAlignment.Stretch, Padding = new Thickness(8, 3, 8, 3), FontSize = 12,
        };
        if (accent) button.Style = (Style)Application.Current.Resources["AccentButtonStyle"];
        AutomationProperties.SetAutomationId(button, id);
        return button;
    }

    private FrameworkElement EmptyZone()
    {
        var zone = new Grid { MinHeight = 56 };
        zone.Children.Add(new Rectangle
        {
            RadiusX = 4, RadiusY = 4, StrokeThickness = 1, StrokeDashArray = [4, 3],
            Stroke = (Brush)Application.Current.Resources["TextFillColorTertiaryBrush"],
        });
        var text = new TextBlock
        {
            Text = "Drag files here to collect them, then move them together", TextWrapping = TextWrapping.Wrap,
            TextAlignment = TextAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(10, 6, 10, 6),
            Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
        };
        zone.Children.Add(text);
        AutomationProperties.SetAutomationId(zone, "dropstack.empty");
        AutomationProperties.SetName(zone, "Drag files here to collect them, then move them together");
        return zone;
    }

    private FrameworkElement Header()
    {
        var grid = new Grid { ColumnSpacing = 8 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.Children.Add(Fan());
        var summary = store.Summary;
        var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        text.Children.Add(Text("Drop Stack", "BodyStrongTextBlockStyle"));
        var line = new TextBlock
        {
            Text = summary.Text, TextWrapping = TextWrapping.Wrap, MaxLines = 2, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
        };
        AutomationProperties.SetAutomationId(line, "dropstack.summary");
        if (summary.Note is { } note) ToolTipService.SetToolTip(line, note);
        text.Children.Add(line);
        Grid.SetColumn(text, 1);
        grid.Children.Add(text);
        return grid;
    }

    /// <summary>The last three items' icons, the count on them: pressing and moving drags every available item out at once.</summary>
    private FrameworkElement Fan()
    {
        var fan = new Grid { Width = 50, Height = 42, Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), CanDrag = true };
        var last = store.Paths.Skip(Math.Max(0, store.Paths.Count - 3)).ToList();
        for (var i = 0; i < last.Count; i++)
        {
            var image = new Image
            {
                Width = 24, Height = 24, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness(4 + i * 8, 2 + i * 5, 0, 0), Opacity = store.StateOf(last[i]).Status == DropStackCheck.Status.Offline ? 0.45 : 1,
            };
            Icon(image, last[i]);
            fan.Children.Add(image);
        }
        var count = new Border
        {
            Background = (Brush)Application.Current.Resources["AccentFillColorDefaultBrush"], CornerRadius = new CornerRadius(8),
            MinWidth = 16, Height = 16, Padding = new Thickness(4, 0, 4, 0), HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Top, IsHitTestVisible = false,
            Child = new TextBlock
            {
                Text = store.Paths.Count.ToString("N0"), FontSize = 10, VerticalAlignment = VerticalAlignment.Center,
                Foreground = (Brush)Application.Current.Resources["TextOnAccentFillColorPrimaryBrush"],
            },
        };
        AutomationProperties.SetAutomationId(count, "dropstack.count");
        AutomationProperties.SetName(count, store.Paths.Count.ToString());
        fan.Children.Add(count);
        AutomationProperties.SetAutomationId(fan, "dropstack.fan");
        AutomationProperties.SetName(fan, "Drag the Drop Stack");
        ToolTipService.SetToolTip(fan, "Drag to take every item out together");
        fan.DragStarting += OnDragStarting;
        fan.DropCompleted += (_, args) => store.DragEnded(args.DropResult == DataPackageOperation.Move);
        return fan;
    }

    private async void OnDragStarting(UIElement sender, DragStartingEventArgs args)
    {
        // what is there, top-most only: an item inside another item travels with its folder
        var carried = DropStackOutcome.Roots(store.Available);
        if (carried.Count == 0)
        {
            args.Cancel = true;
            return;
        }
        var deferral = args.GetDeferral();
        try
        {
            var items = new List<IStorageItem>();
            foreach (var path in carried)
            {
                try
                {
                    items.Add(Directory.Exists(PathUtil.Extended(path))
                        ? await StorageFolder.GetFolderFromPathAsync(path)
                        : await StorageFile.GetFileFromPathAsync(path));
                }
                catch (Exception) { } // gone meanwhile: the rest still goes
            }
            if (items.Count == 0)
            {
                args.Cancel = true;
                return;
            }
            args.Data.RequestedOperation = DataPackageOperation.Copy | DataPackageOperation.Move | DataPackageOperation.Link;
            args.Data.SetStorageItems(items, readOnly: false);
            args.Data.SetData(FileDrag.Format, Environment.ProcessId.ToString());
            store.DragBegan(carried);
        }
        finally { deferral.Complete(); }
    }

    private FrameworkElement Toggles()
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12 };
        var toggle = new HyperlinkButton { Content = store.Expanded ? "Hide items" : "Show items", Padding = new Thickness(0), FontSize = 12 };
        AutomationProperties.SetAutomationId(toggle, "dropstack.toggle-items");
        toggle.Click += (_, _) => _ = window.RunAsync("dropstack.toggle-items");
        var clear = new HyperlinkButton { Content = "Clear", Padding = new Thickness(0), FontSize = 12 };
        AutomationProperties.SetAutomationId(clear, "dropstack.clear");
        clear.Click += (_, _) => _ = window.RunAsync("dropstack.clear");
        row.Children.Add(toggle);
        row.Children.Add(clear);
        return row;
    }

    private FrameworkElement List()
    {
        var rows = new StackPanel();
        foreach (var item in store.Paths.Take(RowsBuilt)) rows.Children.Add(Row(item));
        if (store.Paths.Count > RowsBuilt)
            rows.Children.Add(Text($"and {store.Paths.Count - RowsBuilt:N0} more", "CaptionTextBlockStyle"));
        var scroll = new ScrollViewer
        {
            Content = rows, MaxHeight = RowsShown * RowHeight, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
        };
        AutomationProperties.SetAutomationId(scroll, "dropstack.list");
        AutomationProperties.SetName(scroll, "Items in the Drop Stack");
        return scroll;
    }

    private FrameworkElement Row(string item)
    {
        var state = store.StateOf(item);
        var grid = new Grid { Height = RowHeight, ColumnSpacing = 6 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var image = new Image { Width = 16, Height = 16, VerticalAlignment = VerticalAlignment.Center };
        Icon(image, item);
        grid.Children.Add(image);

        // under the name: where it comes from, or why it is shown the way it is
        var (second, problem) = state switch
        {
            { Vanishing: true } => ("Missing — removing", true),
            { Status: DropStackCheck.Status.Offline } => ("Drive not connected", false),
            { Reason: { } reason } => (reason, true),
            _ => (store.SourceName(item), false),
        };
        var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        text.Children.Add(new TextBlock { Text = PathUtil.Name(item), FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis });
        text.Children.Add(new TextBlock
        {
            Text = second, FontSize = 10, TextTrimming = TextTrimming.CharacterEllipsis,
            Foreground = (Brush)Application.Current.Resources[problem ? "SystemFillColorCriticalBrush" : "TextFillColorSecondaryBrush"],
        });
        Grid.SetColumn(text, 1);
        grid.Children.Add(text);

        var remove = new Button
        {
            Content = new FontIcon { Glyph = "", FontSize = 10 }, Padding = new Thickness(6), MinWidth = 0, MinHeight = 0,
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), BorderThickness = new Thickness(0),
            VerticalAlignment = VerticalAlignment.Center,
        };
        AutomationProperties.SetAutomationId(remove, "dropstack.remove:" + item);
        AutomationProperties.SetName(remove, $"Remove {PathUtil.Name(item)} from Drop Stack");
        ToolTipService.SetToolTip(remove, "Remove from the Drop Stack");
        remove.Click += (_, _) => _ = store.RemoveAsync(item);
        Grid.SetColumn(remove, 2);
        grid.Children.Add(remove);

        AutomationProperties.SetAutomationId(grid, "dropstack.row:" + item);
        AutomationProperties.SetName(grid, PathUtil.Name(item));
        ToolTipService.SetToolTip(grid, item);
        grid.Opacity = state.Status == DropStackCheck.Status.Offline || state.Vanishing ? 0.5 : 1;
        return grid;
    }

    private FrameworkElement Buttons()
    {
        var grid = new Grid { ColumnSpacing = 6 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var move = Command("Move all to…", "dropstack.move-all", accent: true);
        move.Click += (_, _) => _ = window.RunAsync("dropstack.move-all");
        var copy = Command("Copy all to…", "dropstack.copy-all");
        copy.Click += (_, _) => _ = window.RunAsync("dropstack.copy-all");
        move.IsEnabled = copy.IsEnabled = !store.Busy;
        Grid.SetColumn(copy, 1);
        grid.Children.Add(move);
        grid.Children.Add(copy);
        // Super Drop's button (send what the stack holds as a copy; the stack is never changed): only for a person who has used Super Drop
        if (SuperDrop.SuperDropSendAnywhere.StackButton(window, () => DropStackOutcome.Roots(store.Available)) is { } send)
        {
            var column = new StackPanel { Spacing = 6 };
            column.Children.Add(grid);
            column.Children.Add(send);
            return column;
        }
        return grid;
    }

    private FrameworkElement Keep()
    {
        var box = new CheckBox
        {
            Content = "Keep the stack after moving", IsChecked = store.Keep, MinHeight = 24, MinWidth = 0, FontSize = 12,
        };
        AutomationProperties.SetAutomationId(box, "dropstack.keep");
        box.Click += (_, _) => _ = window.RunAsync("dropstack.keep");
        return box;
    }

    private static FrameworkElement Note(StackNotice notice)
    {
        var text = new TextBlock
        {
            Text = notice.Text, TextWrapping = TextWrapping.Wrap, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = (Brush)Application.Current.Resources[notice.Problem ? "SystemFillColorCriticalBrush" : "TextFillColorSecondaryBrush"],
        };
        AutomationProperties.SetAutomationId(text, "dropstack.notice");
        return text;
    }

    private async void Icon(Image image, string item)
    {
        var directory = store.IsDirectory(item);
        if (window.Services.Icons.TryCached(item, directory, out var cached)) image.Source = cached;
        else image.Source = await window.Services.Icons.LoadAsync(item, directory);
    }

    public object Describe() => new
    {
        visible = card.Visibility == Visibility.Visible, empty = store.Paths.Count == 0, expanded = store.Expanded,
        rows = store.Paths.Count == 0 || !store.Expanded ? 0 : Math.Min(store.Paths.Count, RowsBuilt),
        height = card.ActualHeight,
    };
}
