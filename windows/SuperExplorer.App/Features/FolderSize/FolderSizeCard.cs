using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Features.Volumes;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.FolderSize;

/// <summary>
/// Under the disk card's numbers: the folder the card is about — the one selected folder, else the pane's own — its size, and its
/// slice in the drive's bar ("Highlighted in the bar = Documents"). A drive's root is measured only on request: the card says "—" and
/// offers Calculate.
/// </summary>
internal sealed class FolderSizeCard : IDiskCardFooter
{
    private readonly WindowContext window;
    private readonly FolderSizeStore store;
    private readonly StackPanel panel = new() { Spacing = 2, Margin = new Thickness(0, 4, 0, 0) };
    private readonly TextBlock kicker = Line("folder-size.card.kicker", "CaptionTextBlockStyle", true);
    private readonly TextBlock name = Line("folder-size.card.name", "BodyStrongTextBlockStyle", false);
    private readonly TextBlock size = Line("folder-size.card.size", "BodyTextBlockStyle", false);
    private readonly Grid bar = new() { Height = 6, CornerRadius = new CornerRadius(3), Margin = new Thickness(0, 2, 0, 2) };
    private readonly Border usedPart = new(), slicePart = new(), freePart = new();
    private readonly TextBlock legend = Line("folder-size.card.legend", "CaptionTextBlockStyle", true);
    private readonly Button calculate = new() { Content = "Calculate", HorizontalAlignment = HorizontalAlignment.Left, Padding = new Thickness(8, 2, 8, 2) };
    private VolumeInfo? volume;
    private long free, total;
    private bool pending;
    private FolderSizePolicy.Target target;
    private bool manualOnly, tooSmall;
    private double used, slice;
    private string sizeText = "";

    public FolderSizeCard(WindowContext window)
    {
        this.window = window;
        store = FolderSizeStore.For(window.Services);
        var row = new Grid();
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        name.TextTrimming = TextTrimming.CharacterEllipsis;
        Grid.SetColumn(size, 1);
        size.Margin = new Thickness(8, 0, 0, 0);
        row.Children.Add(name);
        row.Children.Add(size);

        usedPart.Background = Brush("ControlStrongFillColorDefaultBrush");
        slicePart.Background = Brush("AccentFillColorDefaultBrush");
        freePart.Background = Brush("ControlAltFillColorTertiaryBrush");
        for (var i = 0; i < 3; i++) bar.ColumnDefinitions.Add(new ColumnDefinition());
        Grid.SetColumn(slicePart, 1);
        Grid.SetColumn(freePart, 2);
        bar.Children.Add(usedPart);
        bar.Children.Add(slicePart);
        bar.Children.Add(freePart);
        AutomationProperties.SetAutomationId(bar, "folder-size.card.bar");
        AutomationProperties.SetName(bar, "Folder share of the drive");
        AutomationProperties.SetAutomationId(slicePart, "folder-size.card.slice");
        AutomationProperties.SetAutomationId(calculate, "folder-size.card.calculate");
        AutomationProperties.SetName(calculate, "Calculate the size of this drive");
        calculate.Click += (_, _) => _ = window.RunAsync("folder-size.calculate");

        panel.Children.Add(kicker);
        panel.Children.Add(row);
        panel.Children.Add(bar);
        panel.Children.Add(legend);
        panel.Children.Add(calculate);
        panel.Visibility = Visibility.Collapsed;

        void Follow(PaneId _) => Refresh();
        void Followed() => Refresh();
        window.Model.PaneChanged += Follow;
        window.Model.SelectionChanged += Follow;
        window.Model.ActivePaneChanged += Follow;
        store.Changed += Followed;
        store.ShowChanged += Followed;
        window.WhenClosed(() =>
        {
            window.Model.PaneChanged -= Follow;
            window.Model.SelectionChanged -= Follow;
            window.Model.ActivePaneChanged -= Follow;
            store.Changed -= Followed;
            store.ShowChanged -= Followed;
        });
    }

    public FrameworkElement Element => panel;
    // the drive's own bar stays (the card's caption and tests read it); the folder's slice has a bar of its own under it
    public bool ReplacesBar => false;
    public event Action? ReplacesBarChanged;

    public void VolumeChanged(VolumeInfo? drive, long freeBytes, long totalBytes)
    {
        volume = drive;
        (free, total) = (freeBytes, totalBytes);
        Refresh();
    }

    private int refreshes, shows;
    private void Refresh()
    {
        refreshes++;
        if (window.IsClosed || pending) return;
        pending = true;
        // selection and answers come in bursts: one look per turn
        panel.DispatcherQueue.TryEnqueue(() =>
        {
            pending = false;
            if (!window.IsClosed) Show();
        });
    }

    private void Show()
    {
        shows++;
        var pane = window.Model.ActivePane;
        if (volume == null || total <= 0)
        {
            panel.Visibility = Visibility.Collapsed;
            return;
        }
        FileEntry? one = null;
        if (pane.Selection.Count == 1)
            one = window.Model.Entries(pane.Id).Entries.FirstOrDefault(e => PathUtil.Comparer.Equals(e.Path, pane.Selection[0]));
        target = FolderSizePolicy.TargetOf(pane.Path, one);
        manualOnly = store.IsManualOnly(target.Path);
        var result = store.Result(target.Path);
        var folderName = PathUtil.Name(target.Path);
        // a drive's root is named by the drive
        if (PathUtil.IsRoot(target.Path)) folderName = volume.Title;
        kicker.Text = DiskBar.Kicker(target.Kind);
        name.Text = folderName;
        sizeText = result != null ? FolderSizeText.ListCell(result) : manualOnly ? "—" : FolderSizeText.CalculatingSoFar(store.SoFar(target.Path));
        if (result is { IsUnreadable: true }) sizeText = "—";
        size.Text = sizeText;
        var usedBytes = Math.Max(0, total - free);
        var segments = DiskBar.Compute(total, usedBytes, result is { IsUnreadable: false } ? result.Bytes : null);
        (used, slice, tooSmall) = (segments.Used, segments.Highlight, segments.HighlightTooSmall);
        bar.ColumnDefinitions[0].Width = new GridLength(Math.Max(0, used), GridUnitType.Star);
        bar.ColumnDefinitions[1].Width = new GridLength(Math.Max(0, slice), GridUnitType.Star);
        bar.ColumnDefinitions[2].Width = new GridLength(Math.Max(0, 1 - used - slice), GridUnitType.Star);
        slicePart.Visibility = slice > 0 ? Visibility.Visible : Visibility.Collapsed;
        legend.Text = result == null || result.IsUnreadable ? "" : DiskBar.Legend(folderName, tooSmall);
        legend.Visibility = legend.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        calculate.Visibility = manualOnly && result == null ? Visibility.Visible : Visibility.Collapsed;
        panel.Visibility = Visibility.Visible;
    }

    public object Describe() => new
    {
        refreshes, shows, pending, shown = panel.Visibility == Visibility.Visible, kind = target.Kind.ToString().ToLowerInvariant(), kicker = kicker.Text, path = target.Path,
        name = name.Text, size = sizeText, legend = legend.Text, calculate = calculate.Visibility == Visibility.Visible, manualOnly,
        usedPercent = Math.Round((used + slice) * 100, 2), slicePercent = Math.Round(slice * 100, 2), tooSmall,
    };

    private static Microsoft.UI.Xaml.Media.Brush Brush(string key) => (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources[key];

    private static TextBlock Line(string id, string style, bool secondary)
    {
        var text = new TextBlock { Style = (Style)Application.Current.Resources[style], TextTrimming = TextTrimming.CharacterEllipsis };
        if (secondary) text.Foreground = Brush("TextFillColorSecondaryBrush");
        AutomationProperties.SetAutomationId(text, id);
        return text;
    }
}
