using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.App.Features.SuperDrop;

/// <summary>
/// The History page of the map (§18.4): the last 100 transfers, newest first, with the outcome and Show in Explorer. Paths and words only, kept on this PC.
/// "Clear History" asks first. Every row's ids: <c>superdrop.history.when|peer|what|outcome|show|gone:&lt;id&gt;</c>.
/// </summary>
public sealed class SuperDropHistoryPage : ISuperDropPage
{
    private readonly WindowContext window;
    private readonly SuperDropExchanges exchanges;
    private readonly Grid root = new();
    private readonly StackPanel rows = new() { Spacing = 0 };
    private readonly TextBlock empty = new() { Text = "Nothing has been sent or received yet.", HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 40, 0, 0) };

    public SuperDropHistoryPage(WindowContext window)
    {
        this.window = window;
        exchanges = SuperDropExchanges.For(window.Services);
        AutomationProperties.SetAutomationId(root, "superdrop.history");
        AutomationProperties.SetName(root, "Super Drop history");
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        var scroll = new ScrollViewer { Content = rows, Padding = new Thickness(16, 0, 16, 0) };
        root.Children.Add(scroll);
        var clear = new Button { Content = "Clear History…", HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(16, 8, 16, 8) };
        AutomationProperties.SetAutomationId(clear, "superdrop.history.clear");
        clear.Click += async (_, _) => await ClearAsync();
        Grid.SetRow(clear, 1);
        root.Children.Add(clear);
        exchanges.HistoryChanged += Changed;
        window.WhenClosed(() => exchanges.HistoryChanged -= Changed);
    }

    public FrameworkElement Element => root;

    private void Changed() => root.DispatcherQueue?.TryEnqueue(() => { if (root.Visibility == Visibility.Visible) Render(); });

    /// <summary>The history was shown with this many rows (the test state).</summary>
    public int Shown { get; private set; }

    public void Render()
    {
        rows.Children.Clear();
        var list = exchanges.History?.Merged() ?? [];
        Shown = list.Count;
        rows.Children.Add(Row(null));
        if (list.Count == 0) rows.Children.Add(empty);
        foreach (var entry in list) rows.Children.Add(Row(entry));
    }

    private static readonly GridLength[] Columns = [new(190), new(200), new(1, GridUnitType.Star), new(150), new(150)];

    private Grid Row(SuperDropHistoryEntry? entry)
    {
        var grid = new Grid { Padding = new Thickness(8, 6, 8, 6), ColumnSpacing = 12 };
        foreach (var width in Columns) grid.ColumnDefinitions.Add(new ColumnDefinition { Width = width });
        string[] words = entry is null
            ? ["When", "Computer", "Files", "Result", ""]
            : [entry.Date.LocalDateTime.ToString("g"), SuperDropHistoryText.Peer(entry), SuperDropHistoryText.Summary(entry), SuperDropHistoryText.Outcome(entry), ""];
        string[] ids = ["when", "peer", "what", "outcome", ""];
        for (var i = 0; i < 4; i++)
        {
            var text = new TextBlock { Text = words[i], TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center };
            if (entry is null) text.FontWeight = Microsoft.UI.Text.FontWeights.SemiBold;
            else AutomationProperties.SetAutomationId(text, $"superdrop.history.{ids[i]}:{entry.Id}");
            ToolTipService.SetToolTip(text, words[i]);
            Grid.SetColumn(text, i);
            grid.Children.Add(text);
        }
        if (entry is not null && entry.Paths.Count > 0)
        {
            var plan = SuperDropShowPlan.Make(entry, SuperDropSending.Exists);
            FrameworkElement action;
            if (plan.IsPossible)
            {
                var button = new HyperlinkButton { Content = SuperDropHistoryText.ShowButton, Padding = new Thickness(4, 0, 4, 0) };
                AutomationProperties.SetAutomationId(button, "superdrop.history.show:" + entry.Id);
                button.Click += (_, _) => { exchanges.ShowInExplorer(plan.Selected); exchanges.ShownFromHistory = plan.Selected; };
                action = button;
            }
            else
            {
                action = new TextBlock { Text = SuperDropHistoryText.Gone, VerticalAlignment = VerticalAlignment.Center, Foreground = SuperDropLook.Brush(root, "TextFillColorTertiaryBrush") };
                AutomationProperties.SetAutomationId(action, "superdrop.history.gone:" + entry.Id);
            }
            Grid.SetColumn(action, 4);
            grid.Children.Add(action);
        }
        if (entry is not null) grid.Background = SuperDropLook.Brush(root, "SubtleFillColorTransparentBrush");
        return grid;
    }

    private async Task ClearAsync()
    {
        if (!await SuperDropActions.ConfirmAsync(window, SuperDropHistoryText.ClearTitle, SuperDropHistoryText.ClearDetail, SuperDropHistoryText.ClearButton)) return;
        exchanges.History?.Clear(DateTimeOffset.UtcNow);
        Render();
    }
}
