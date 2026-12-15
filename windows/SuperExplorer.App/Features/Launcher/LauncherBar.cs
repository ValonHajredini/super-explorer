using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Launcher;

/// <summary>
/// The "Open here" strip above a pane's files: the apps that open the folder as buttons with their own icons ("Open here  [Terminal Alt+1]
/// [VS Code Alt+2] … [+ Add app]   Set on Projects · used by all subfolders"). It gives way to a narrow pane the way a toolbar does —
/// <see cref="LauncherBarFit"/> decides from the widths measured here: the origin text is cut and leaves, the buttons lose their names, the
/// ones that do not fit wait in a » menu, the title goes last. Hidden (no height) while the pane shows search results.
/// </summary>
internal sealed class LauncherBar : Grid
{
    private sealed class Chip
    {
        public required LauncherItem Item;
        public required Button Button;
        public required TextBlock Name;
        public required TextBlock Hint;
        public required string Label;
    }

    private readonly LauncherController controller;
    private readonly TextBlock title = new() { Text = "Open here", VerticalAlignment = VerticalAlignment.Center };
    private readonly StackPanel row = new() { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
    private readonly Button add = new();
    private readonly TextBlock addName = new() { Text = "Add app", VerticalAlignment = VerticalAlignment.Center };
    private readonly Button overflow = new();
    private readonly HyperlinkButton origin = new();
    private readonly TextBlock originText = new() { TextTrimming = TextTrimming.CharacterEllipsis, TextWrapping = TextWrapping.NoWrap };
    private readonly List<Chip> chips = [];
    private string builtFor = "";
    private bool laying;

    public LauncherBarFit.Plan? Fit { get; private set; }
    public IReadOnlyList<string> InMenu { get; private set; } = [];
    public IReadOnlyList<string> Visible => chips.Where(c => c.Button.Visibility == Visibility.Visible).Select(c => c.Item.Id).ToList();
    public string AddLabel => addName.Visibility == Visibility.Visible ? "full" : "icon";

    public LauncherBar(LauncherController controller)
    {
        this.controller = controller;
        controller.Bar = this;
        Padding = new Thickness(12, 3, 12, 3);
        MinHeight = 34;
        ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        BorderThickness = new Thickness(0, 0, 0, 1);
        BorderBrush = (Brush)Application.Current.Resources["DividerStrokeColorDefaultBrush"];
        AutomationProperties.SetAutomationId(this, "launcher.bar");
        AutomationProperties.SetName(this, "Open here");

        var secondary = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"];
        title.Foreground = secondary;
        AutomationProperties.SetAutomationId(title, "launcher.title");
        SetColumn(title, 0);
        Children.Add(title);

        Plain(add);
        add.Content = new StackPanel
        {
            Orientation = Orientation.Horizontal, Spacing = 6,
            Children = { new FontIcon { Glyph = "", FontSize = 12 }, addName },
        };
        AutomationProperties.SetAutomationId(add, "launcher.add");
        AutomationProperties.SetName(add, "Add app");
        ToolTipService.SetToolTip(add, "Add an app to this folder’s bar");
        add.Click += (_, _) => _ = controller.Context.Window.RunAsync("launcher.add-app", controller.Context.PaneId);

        Plain(overflow);
        overflow.Content = new FontIcon { Glyph = "", FontSize = 12 };
        AutomationProperties.SetAutomationId(overflow, "launcher.overflow");
        AutomationProperties.SetName(overflow, "More apps");
        ToolTipService.SetToolTip(overflow, "More apps");
        overflow.Flyout = new MenuFlyout();
        overflow.Visibility = Visibility.Collapsed;

        row.Children.Add(add);
        row.Children.Add(overflow);
        SetColumn(row, 1);
        Children.Add(row);

        origin.Padding = new Thickness(0);
        origin.HorizontalAlignment = HorizontalAlignment.Right;
        origin.VerticalAlignment = VerticalAlignment.Center;
        originText.Foreground = secondary;
        origin.Content = originText;
        AutomationProperties.SetAutomationId(origin, "launcher.origin");
        origin.Click += (_, _) => _ = controller.Context.Window.RunAsync("launcher.setup", controller.Context.PaneId);
        SetColumn(origin, 2);
        Children.Add(origin);

        controller.Changed += Update;
        SizeChanged += (_, _) => Layout();
        Loaded += (_, _) => Update();
        controller.Context.Window.WhenClosed(() => controller.Changed -= Update);
        Visibility = Visibility.Collapsed;
        Update();
    }

    private static void Plain(Button button)
    {
        button.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        button.BorderThickness = new Thickness(0);
        button.Padding = new Thickness(8, 4, 8, 4);
        button.MinHeight = 28;
    }

    private void Update()
    {
        var hidden = controller.IsSearching;
        Visibility = hidden ? Visibility.Collapsed : Visibility.Visible;
        if (hidden) return;
        Rebuild();
        originText.Text = controller.Origin.Text;
        ToolTipService.SetToolTip(origin, controller.Origin.Text + " — click to set the apps for this folder");
        AutomationProperties.SetName(origin, controller.Origin.Text);
        Layout();
    }

    private void Rebuild()
    {
        var shown = controller.Shown;
        var key = string.Join("|", shown.Select(i => i.Id + "=" + LauncherApps.NameOf(i)));
        if (key == builtFor) return;
        builtFor = key;
        foreach (var chip in chips) row.Children.Remove(chip.Button);
        chips.Clear();
        for (var i = 0; i < shown.Count; i++) chips.Add(MakeChip(shown[i], i + 1));
        for (var i = 0; i < chips.Count; i++) row.Children.Insert(i, chips[i].Button);
    }

    private Chip MakeChip(LauncherItem item, int number)
    {
        var name = LauncherApps.NameOf(item);
        var icon = new ContentControl { VerticalAlignment = VerticalAlignment.Center, Width = 16, Height = 16 };
        if (item.IsCommand) icon.Content = new FontIcon { Glyph = "", FontSize = 14 };
        else _ = ShowIconAsync(icon, item.AppPath!);
        var nameText = new TextBlock { Text = name, VerticalAlignment = VerticalAlignment.Center, MaxWidth = 180, TextTrimming = TextTrimming.CharacterEllipsis };
        var hint = new TextBlock
        {
            Text = number <= LauncherRules.ShortcutCount ? "Alt+" + number : "", VerticalAlignment = VerticalAlignment.Center,
            FontSize = 11, Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
        };
        var button = new Button { Content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Children = { icon, nameText, hint } } };
        Plain(button);
        var label = $"Open here in {name}";
        AutomationProperties.SetAutomationId(button, "launcher.chip:" + item.Id);
        AutomationProperties.SetName(button, label);
        ToolTipService.SetToolTip(button, number <= LauncherRules.ShortcutCount ? $"{label} (Alt+{number})" : label);
        button.Click += (_, _) => _ = controller.LaunchAsync(item);
        return new Chip { Item = item, Button = button, Name = nameText, Hint = hint, Label = label };
    }

    private async Task ShowIconAsync(ContentControl holder, string path)
    {
        var source = await controller.Context.Window.Services.Icons.LoadOwnAsync(path);
        holder.Content = source != null ? new Image { Source = source, Width = 16, Height = 16 } : new FontIcon { Glyph = "", FontSize = 14 };
    }

    private static void SetNames(Chip chip, bool names)
    {
        var state = names ? Visibility.Visible : Visibility.Collapsed;
        chip.Name.Visibility = state;
        chip.Hint.Visibility = names && chip.Hint.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private static double MeasuredWidth(FrameworkElement element)
    {
        element.Measure(new Windows.Foundation.Size(double.PositiveInfinity, double.PositiveInfinity));
        return element.DesiredSize.Width;
    }

    /// <summary>The bar never asks for more than it is offered: a stack panel above gives a child its desired width when that is more than
    /// the pane's, and the bar would then never learn that the pane is narrow.</summary>
    protected override Windows.Foundation.Size MeasureOverride(Windows.Foundation.Size availableSize)
    {
        var wanted = base.MeasureOverride(availableSize);
        return double.IsInfinity(availableSize.Width) ? wanted : new Windows.Foundation.Size(Math.Min(wanted.Width, availableSize.Width), wanted.Height);
    }

    private void Layout()
    {
        if (laying || Visibility == Visibility.Collapsed || ActualWidth <= 0) return;
        laying = true;
        try
        {
            // measure every piece as it would be drawn: with its name, and as its icon alone
            foreach (var chip in chips) chip.Button.Visibility = Visibility.Visible;
            title.Visibility = Visibility.Visible;
            add.Visibility = overflow.Visibility = Visibility.Visible;
            var full = new List<double>();
            var icons = new List<double>();
            foreach (var chip in chips)
            {
                SetNames(chip, true);
                full.Add(MeasuredWidth(chip.Button));
                SetNames(chip, false);
                icons.Add(MeasuredWidth(chip.Button));
            }
            addName.Visibility = Visibility.Visible;
            var addFull = MeasuredWidth(add);
            addName.Visibility = Visibility.Collapsed;
            var addIcon = MeasuredWidth(add);
            origin.Visibility = Visibility.Visible;
            origin.Margin = new Thickness(0);
            origin.Width = double.NaN;
            var originFull = controller.Origin.Text.Length == 0 ? 0 : MeasuredWidth(origin);
            var pieces = new LauncherBarFit.Pieces(MeasuredWidth(title), full, icons, addFull, addIcon, MeasuredWidth(overflow), originFull);
            var available = ActualWidth - Padding.Left - Padding.Right;
            var plan = LauncherBarFit.MakePlan(available, pieces);
            Fit = plan;

            title.Visibility = plan.ShowsTitle ? Visibility.Visible : Visibility.Collapsed;
            for (var i = 0; i < chips.Count; i++)
            {
                var chip = chips[i];
                chip.Button.Visibility = i < plan.VisibleChips ? Visibility.Visible : Visibility.Collapsed;
                SetNames(chip, plan.Style == LauncherBarFit.Style.Full);
            }
            addName.Visibility = plan.Style == LauncherBarFit.Style.Full ? Visibility.Visible : Visibility.Collapsed;
            add.Visibility = plan.ShowsAdd ? Visibility.Visible : Visibility.Collapsed;
            overflow.Visibility = plan.ShowsOverflow ? Visibility.Visible : Visibility.Collapsed;
            origin.Visibility = plan.OriginWidth > 0 ? Visibility.Visible : Visibility.Collapsed;
            row.Margin = new Thickness(plan.ShowsTitle ? 8 : 0, 0, 0, 0); // the plan's gap between the title and the buttons
            origin.Margin = new Thickness(8, 0, 0, 0);
            if (plan.OriginWidth > 0) origin.Width = plan.OriginWidth;
            FillOverflow(plan);
        }
        finally { laying = false; }
    }

    private void FillOverflow(LauncherBarFit.Plan plan)
    {
        var menu = (MenuFlyout)overflow.Flyout;
        menu.Items.Clear();
        var inMenu = new List<string>();
        for (var i = plan.VisibleChips; i < chips.Count; i++)
        {
            var chip = chips[i];
            inMenu.Add(chip.Item.Id);
            var line = new MenuFlyoutItem { Text = chip.Name.Text, KeyboardAcceleratorTextOverride = chip.Hint.Text };
            if (chip.Item.IsCommand) line.Icon = new FontIcon { Glyph = "" };
            else _ = SetMenuIconAsync(line, chip.Item.AppPath!);
            AutomationProperties.SetAutomationId(line, "launcher.overflow-item:" + chip.Item.Id);
            var item = chip.Item;
            line.Click += (_, _) => _ = controller.LaunchAsync(item);
            menu.Items.Add(line);
        }
        if (!plan.ShowsAdd && plan.ShowsOverflow)
        {
            if (menu.Items.Count > 0) menu.Items.Add(new MenuFlyoutSeparator());
            var line = new MenuFlyoutItem { Text = "Add app…", Icon = new FontIcon { Glyph = "" } };
            AutomationProperties.SetAutomationId(line, "launcher.overflow-add");
            line.Click += (_, _) => _ = controller.Context.Window.RunAsync("launcher.add-app", controller.Context.PaneId);
            menu.Items.Add(line);
        }
        InMenu = inMenu;
    }

    private async Task SetMenuIconAsync(MenuFlyoutItem line, string path)
    {
        var source = await controller.Context.Window.Services.Icons.LoadOwnAsync(path);
        if (source is Microsoft.UI.Xaml.Media.Imaging.BitmapSource bitmap) line.Icon = new ImageIcon { Source = bitmap };
    }

    /// <summary>What a test reads: where the bar is and how it fitted.</summary>
    public object Describe() => new
    {
        hidden = Visibility == Visibility.Collapsed,
        width = ActualWidth,
        fit = Fit == null ? null : new
        {
            style = Fit.Style.ToString().ToLowerInvariant(),
            width = ActualWidth,
            visible = Visible,
            overflow = InMenu,
            addInBar = Fit.ShowsAdd,
            overflowShown = Fit.ShowsOverflow,
            originShown = Fit.OriginWidth > 0,
            titleShown = Fit.ShowsTitle,
        },
    };
}
