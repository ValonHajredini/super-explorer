using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.Volumes;

/// <summary>Under the sidebar: the drive of the active pane's folder, a usage bar and the room left.</summary>
internal sealed class DiskCard
{
    private readonly WindowContext window;
    private readonly VolumesStore store;
    private readonly StackPanel panel = new() { Spacing = 4, Margin = new Thickness(16, 8, 16, 12), Visibility = Visibility.Collapsed };
    private readonly TextBlock name = Line("sidebar.disk-card.name", "BodyStrongTextBlockStyle");
    private readonly ProgressBar bar = new() { Maximum = 1 };
    private readonly TextBlock caption = Line("sidebar.disk-card.caption", "CaptionTextBlockStyle");
    private int ticket;
    private string? shownPath;

    public DiskCard(WindowContext window)
    {
        this.window = window;
        store = VolumesStore.For(window.Services);
        AutomationProperties.SetAutomationId(bar, "sidebar.disk-card.bar");
        AutomationProperties.SetName(bar, "Disk usage");
        panel.Children.Add(name);
        panel.Children.Add(bar);
        panel.Children.Add(caption);
        foreach (var make in DiskCardSeams.Footers)
        {
            var footer = make(window);
            footers.Add(footer);
            panel.Children.Add(footer.Element);
            footer.ReplacesBarChanged += UpdateBar;
        }
        store.Attach(window);

        var timer = Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread().CreateTimer();
        timer.Interval = TimeSpan.FromSeconds(30);
        timer.Tick += (_, _) => { _ = store.RefreshAsync(); Show(); };
        timer.Start();
        void Follow()
        {
            if (!PathUtil.Same(shownPath, window.Model.ActivePane.Path)) Show();
        }
        window.Model.PaneChanged += _ => Follow();
        window.Model.ActivePaneChanged += _ => Follow();
        store.Changed += Show;
        if (window.Root is { } root)
        {
            void Hook()
            {
                // Windows tells every top-level window when a drive comes or goes
                if (root.XamlRoot?.ContentIslandEnvironment is { } island)
                    DeviceChanges.Watch(Microsoft.UI.Win32Interop.GetWindowFromWindowId(island.AppWindowId), store.DeviceChanged);
            }
            if (root.IsLoaded) Hook();
            else root.Loaded += (_, _) => Hook();
        }
        window.WhenClosed(() => { timer.Stop(); store.Changed -= Show; store.Detach(window); });
        _ = store.RefreshAsync();
    }

    private readonly List<IDiskCardFooter> footers = [];

    /// <summary>A footer that draws its own bar (the selected folder's slice) takes the place of the plain one.</summary>
    private void UpdateBar() => bar.Visibility = footers.Any(f => f.ReplacesBar) ? Visibility.Collapsed : Visibility.Visible;

    public FrameworkElement Element => panel;

    private async void Show()
    {
        var path = shownPath = window.Model.ActivePane.Path;
        var mine = ++ticket;
        var volume = store.VolumeOf(path);
        var room = volume == null || VolumesStore.IsEjecting(volume.Path) ? null : await Task.Run(() => store.Capacity(volume));
        if (mine != ticket) return;
        if (volume == null || room is not { } r || DiskUsage.Caption(r.Free, r.Total) is not { } text)
        {
            panel.Visibility = Visibility.Collapsed;
            foreach (var footer in footers) footer.VolumeChanged(null, 0, 0);
            return;
        }
        name.Text = volume.Title;
        bar.Value = DiskUsage.UsedShare(r.Free, r.Total);
        caption.Text = text;
        panel.Visibility = Visibility.Visible;
        foreach (var footer in footers) footer.VolumeChanged(volume, r.Free, r.Total);
    }

    private static TextBlock Line(string id, string style)
    {
        var text = new TextBlock
        {
            Style = (Style)Application.Current.Resources[style], TextTrimming = TextTrimming.CharacterEllipsis,
        };
        AutomationProperties.SetAutomationId(text, id);
        return text;
    }

    public object Describe() => new
    {
        shown = panel.Visibility == Visibility.Visible, name = name.Text, caption = caption.Text, used = bar.Value, folder = footers.Select(f => f.Describe()).ToList(),
    };
}
