using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Model;

namespace SuperExplorer.App.Features.Transfers;

/// <summary>
/// The toolbar's ring, there only while a transfer is shown, and the list it opens: a row per transfer with its title, bar, line,
/// current file and Cancel. The list never opens by itself (it would take the keyboard from the files).
/// </summary>
internal sealed class TransferButton
{
    private sealed record Row(FrameworkElement Root, TextBlock Title, ProgressBar Bar, TextBlock Line, TextBlock Current, Button Cancel);

    private readonly TransferCenter center;
    private readonly ProgressRing ring = new() { Width = 18, Height = 18, MinWidth = 0, MinHeight = 0, Minimum = 0, Maximum = 1 };
    private readonly StackPanel list = new() { Width = 320, Spacing = 14 };
    private readonly Dictionary<int, Row> rows = [];
    private readonly Flyout flyout;
    private bool open;

    public Button Element { get; }

    public TransferButton(TransferCenter center, WindowContext window)
    {
        this.center = center;
        flyout = new Flyout { Content = list };
        flyout.Opened += (_, _) => open = true;
        flyout.Closed += (_, _) => open = false;
        Element = new Button
        {
            Width = 36, Height = 32, Padding = new Thickness(0), IsTabStop = false, Content = ring, Flyout = flyout,
            Visibility = Visibility.Collapsed,
        };
        AutomationProperties.SetAutomationId(Element, "toolbar.transfers");
        center.Changed += Show;
        window.WhenClosed(() => center.Changed -= Show);
        Show();
    }

    public void Open()
    {
        if (Element.Visibility == Visibility.Visible) flyout.ShowAt(Element);
    }

    /// <summary>What the ring shows, for the tests.</summary>
    public object State => new
    {
        visible = Element.Visibility == Visibility.Visible, indeterminate = ring.IsIndeterminate,
        value = ring.IsIndeterminate ? (double?)null : ring.Value, open,
    };

    private void Show()
    {
        var shown = center.Visible;
        Element.Visibility = shown.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (shown.Count == 0)
        {
            ring.IsActive = false;
            flyout.Hide();
            rows.Clear();
            list.Children.Clear();
            return;
        }
        var name = shown.Count == 1 ? shown[0].Title : $"{shown.Count} transfers";
        if (AutomationProperties.GetName(Element) != name)
        {
            AutomationProperties.SetName(Element, name);
            ToolTipService.SetToolTip(Element, name);
        }
        var fraction = center.OverallFraction;
        ring.IsIndeterminate = fraction == null;
        ring.IsActive = true;
        if (fraction != null) ring.Value = fraction.Value;

        foreach (var gone in rows.Keys.Where(id => shown.All(t => t.Id != id)).ToList())
        {
            list.Children.Remove(rows[gone].Root);
            rows.Remove(gone);
        }
        for (var i = 0; i < shown.Count; i++)
        {
            var transfer = shown[i];
            if (!rows.TryGetValue(transfer.Id, out var row))
            {
                row = rows[transfer.Id] = Make(transfer.Id);
                list.Children.Add(row.Root);
            }
            Fill(row, transfer, i);
        }
    }

    private Row Make(int id)
    {
        TextBlock Text(string style, bool secondary = false) => new()
        {
            Style = (Style)Application.Current.Resources[style], TextTrimming = TextTrimming.CharacterEllipsis,
            TextWrapping = TextWrapping.NoWrap, Opacity = secondary ? 0.7 : 1,
        };
        var title = Text("BodyStrongTextBlockStyle");
        var line = Text("CaptionTextBlockStyle", secondary: true);
        var current = Text("CaptionTextBlockStyle", secondary: true);
        var bar = new ProgressBar { Minimum = 0, Maximum = 1, Margin = new Thickness(0, 6, 0, 6) };
        var cancel = new Button
        {
            Content = new FontIcon { Glyph = "", FontSize = 12 }, Width = 32, Height = 32, Padding = new Thickness(0),
            VerticalAlignment = VerticalAlignment.Top,
        };
        cancel.Click += (_, _) => center.Cancel(id);
        ToolTipService.SetToolTip(cancel, "Cancel");

        var texts = new StackPanel();
        foreach (var child in (FrameworkElement[])[title, bar, line, current]) texts.Children.Add(child);
        var root = new Grid { ColumnSpacing = 10 };
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(cancel, 1);
        root.Children.Add(texts);
        root.Children.Add(cancel);
        return new Row(root, title, bar, line, current, cancel);
    }

    private static void Fill(Row row, Transfer transfer, int index)
    {
        row.Title.Text = transfer.Title;
        row.Line.Text = transfer.Line;
        // the line keeps its height while there is no file, so the row does not jump
        row.Current.Text = transfer.Snapshot.CurrentName.Length == 0 ? " " : transfer.Snapshot.CurrentName;
        row.Bar.IsIndeterminate = !transfer.Snapshot.IsWaiting && transfer.Fraction == null;
        row.Bar.Value = transfer.Snapshot.IsWaiting ? 0 : transfer.Fraction ?? 0;
        row.Cancel.IsEnabled = !transfer.IsCancelling;
        AutomationProperties.SetName(row.Cancel, "Cancel " + transfer.Title);
        // by place in the list
        AutomationProperties.SetAutomationId(row.Title, "transfers.title:" + index);
        AutomationProperties.SetAutomationId(row.Line, "transfers.line:" + index);
        AutomationProperties.SetAutomationId(row.Current, "transfers.current:" + index);
        AutomationProperties.SetAutomationId(row.Cancel, "transfers.cancel:" + index);
    }
}
