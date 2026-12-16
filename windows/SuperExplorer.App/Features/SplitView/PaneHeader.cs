using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.UI;
using Windows.UI.ViewManagement;

namespace SuperExplorer.App.Features.SplitView;

/// <summary>
/// The strip at the top of a pane of a split tab: its number (the one the keys and the status bar use), Back of this pane, the folder,
/// "N items · M selected" and a close button. It takes no room with one pane, and the active pane's is tinted with the accent colour.
/// </summary>
public sealed class PaneHeader : Grid
{
    private readonly PaneContext context;
    private readonly Border badge = new() { Width = 20, Height = 20, CornerRadius = new CornerRadius(4), VerticalAlignment = VerticalAlignment.Center };
    private readonly TextBlock number = new() { FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
    private readonly Button back = Small("\uE72B");
    private readonly Button close = Small("\uE711");
    private readonly TextBlock crumbs = new() { VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis, FontSize = 12 };
    private readonly TextBlock count = new() { VerticalAlignment = VerticalAlignment.Center, FontSize = 12, Opacity = 0.7, TextTrimming = TextTrimming.CharacterEllipsis };
    private bool alive = true;

    public PaneHeader(PaneContext context)
    {
        this.context = context;
        Height = 28;
        Padding = new Thickness(6, 0, 4, 0);
        ColumnSpacing = 6;
        BorderThickness = new Thickness(0, 0, 0, 1);
        BorderBrush = new SolidColorBrush(Microsoft.UI.Colors.Gray) { Opacity = 0.35 };
        foreach (var width in new[] { GridLength.Auto, GridLength.Auto, new GridLength(1, GridUnitType.Star), GridLength.Auto, GridLength.Auto })
            ColumnDefinitions.Add(new ColumnDefinition { Width = width });
        badge.Child = number;
        Add(badge, 0);
        Add(back, 1);
        Add(crumbs, 2);
        Add(count, 3);
        Add(close, 4);
        back.Click += (_, _) => _ = context.Window.RunAsync("go.back", context.PaneId);
        close.Click += (_, _) => _ = context.Window.RunAsync("split.close-pane", context.PaneId);

        var model = context.Window.Model;
        model.PaneChanged += OnPane;
        model.SelectionChanged += OnPane;
        model.ActivePaneChanged += OnPane;
        model.LayoutChanged += Refresh;
        Refresh();
    }

    private void Add(FrameworkElement element, int column)
    {
        SetColumn(element, column);
        Children.Add(element);
    }

    private static Button Small(string glyph) => new()
    {
        Width = 28, Height = 24, Padding = new Thickness(0), IsTabStop = false, // the keyboard has commands for both
        Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), BorderThickness = new Thickness(0), VerticalAlignment = VerticalAlignment.Center,
        Content = new FontIcon { Glyph = glyph, FontSize = 12 },
    };

    private void OnPane(PaneId _) => Refresh();

    private void Refresh()
    {
        var model = context.Window.Model;
        if (!alive) return;
        if (model.State.Pane(context.PaneId) is not { } pane || !model.ActiveTab.Panes.Contains(pane))
        {
            alive = false; // the pane was closed: stop listening
            model.PaneChanged -= OnPane;
            model.SelectionChanged -= OnPane;
            model.ActivePaneChanged -= OnPane;
            model.LayoutChanged -= Refresh;
            return;
        }
        var tab = model.ActiveTab;
        var split = tab.Panes.Count > 1;
        Visibility = split ? Visibility.Visible : Visibility.Collapsed;
        var index = tab.Panes.ToList().IndexOf(pane) + 1;
        var active = tab.ActivePaneId == pane.Id;
        var accent = new UISettings().GetColorValue(UIColorType.Accent);

        number.Text = index.ToString();
        number.Foreground = new SolidColorBrush(active ? Microsoft.UI.Colors.White : Microsoft.UI.Colors.Gray);
        badge.Background = new SolidColorBrush(active ? accent : Color.FromArgb(0x30, 0x80, 0x80, 0x80));
        Background = new SolidColorBrush(active ? Color.FromArgb(0x24, accent.R, accent.G, accent.B) : Microsoft.UI.Colors.Transparent);
        back.IsEnabled = pane.CanGoBack;
        var parent = PathUtil.IsRoot(pane.Path) ? "" : PathUtil.Name(PathUtil.Parent(pane.Path));
        var name = PathUtil.Name(pane.Path);
        crumbs.Text = parent.Length == 0 ? name : parent + " › " + name;
        ToolTipService.SetToolTip(crumbs, pane.Path);

        var entries = model.Entries(pane.Id);
        var text = entries.State == LoadState.Loaded && pane.ListsFolder ? Formatting.ItemCount(entries.Entries.Count) : "";
        if (pane.Selection.Count > 0) text += (text.Length > 0 ? " · " : "") + pane.Selection.Count.ToString("N0") + " selected";
        count.Text = text;

        AutomationProperties.SetAutomationId(this, "split.header:" + index);
        AutomationProperties.SetName(this, "Pane " + index);
        AutomationProperties.SetAutomationId(badge, "split.badge:" + index);
        AutomationProperties.SetAutomationId(crumbs, "split.crumbs:" + index);
        AutomationProperties.SetAutomationId(count, "split.count:" + index);
        AutomationProperties.SetAutomationId(back, "split.back:" + index);
        AutomationProperties.SetName(back, "Back, pane " + index);
        AutomationProperties.SetAutomationId(close, "split.close:" + index);
        AutomationProperties.SetName(close, "Close pane " + index);
        ToolTipService.SetToolTip(back, "Back");
        ToolTipService.SetToolTip(close, "Close pane");
    }
}
