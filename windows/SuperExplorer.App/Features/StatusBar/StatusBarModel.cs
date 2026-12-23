using System.Diagnostics;
using System.Runtime.CompilerServices;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Features.Volumes;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.Foundation;

namespace SuperExplorer.App.Features.StatusBar;

/// <summary>
/// One tab's status bar: what it says, for the active pane, and which wording fits. It adds a big selection up off the UI thread,
/// asks for the drive's free space off it too, and does nothing while the bar is hidden.
/// </summary>
internal sealed class StatusBarModel
{
    /// <summary>Folders with more entries than this are added up off the UI thread.</summary>
    private const int InlineLimit = 5_000;
    private static readonly ConditionalWeakTable<WindowContext, StatusBarModel> All = [];

    private readonly WindowContext window;
    private readonly VolumesStore store;
    private readonly DispatcherQueue queue = DispatcherQueue.GetForCurrentThread();
    private readonly TextBlock probe = Line(null);

    public TextBlock Count { get; } = Line("status.item-count");
    public TextBlock Selection { get; } = Line("status.selection");
    public TextBlock Volume { get; } = Line("status.volume");
    public CrumbBar Crumbs { get; }

    // what there is to say
    private int? items;
    private int selected;
    private SelectionSummary? summary;
    private (string Name, long Free, long Total)? room;
    private string? roomRoot;

    // what the summary was made from
    private IReadOnlyList<string>? summedSelection;
    private IReadOnlyList<FileEntry>? summedEntries;
    private CancellationTokenSource? summing;
    private int volumeTicket;
    private bool fitPending;

    private StatusFit.Wording wording = StatusFit.Wording.Full;
    private int backgroundSums, volumeReads, fits;
    private double longestUpdate;

    public static StatusBarModel For(WindowContext window) => All.GetValue(window, w => new StatusBarModel(w));

    private bool Hidden => StatusBarVisibility.IsHidden(window.Services);

    private StatusBarModel(WindowContext window)
    {
        this.window = window;
        store = VolumesStore.For(window.Services);
        Crumbs = new CrumbBar(window, ScheduleFit);
        Volume.Visibility = Visibility.Collapsed;

        window.Model.PaneChanged += _ => Update();
        window.Model.ActivePaneChanged += _ => Update();
        window.Model.SelectionChanged += _ => Update();

        var timer = queue.CreateTimer();
        timer.Interval = TimeSpan.FromSeconds(30);
        timer.Tick += (_, _) => ReadVolume();
        timer.Start();
        void Operated(JournalEntry entry) => queue.TryEnqueue(ReadVolume);
        void Activated(object sender, WindowActivatedEventArgs args)
        {
            if (args.WindowActivationState != WindowActivationState.Deactivated && ReferenceEquals(window.Host?.Context, window)) ReadVolume();
        }
        void Drives()
        {
            Update();
            ReadVolume();
        }
        var host = window.Host;
        window.Services.Journal.Recorded += Operated;
        store.Changed += Drives;
        StatusBarVisibility.Changed += Toggled;
        StatusBarSeams.FolderSizesChanged += SizesChanged;
        if (host != null) host.Activated += Activated;
        window.WhenClosed(() =>
        {
            timer.Stop();
            summing?.Cancel();
            window.Services.Journal.Recorded -= Operated;
            store.Changed -= Drives;
            StatusBarVisibility.Changed -= Toggled;
            StatusBarSeams.FolderSizesChanged -= SizesChanged;
            if (host != null) host.Activated -= Activated;
        });

        if (window.StatusBar is { } bar)
        {
            bar.SizeChanged += (_, _) => ScheduleFit();
            bar.Visibility = Hidden ? Visibility.Collapsed : Visibility.Visible;
            bar.Loaded += (_, _) => ScheduleFit();
        }
        // after the other status items are in place
        queue.TryEnqueue(() =>
        {
            // the icon-size slider comes and goes beside the drive text
            if (Volume.Parent is FrameworkElement right) right.SizeChanged += (_, _) => ScheduleFit();
            Update();
            ReadVolume();
        });
    }

    /// <summary>The folder sizes changed (w_27): the selection is added up again, with the new numbers.</summary>
    private void SizesChanged()
    {
        if (Hidden || summedSelection == null || summedEntries == null || selected == 0) return;
        var (selection, entries) = (summedSelection, summedEntries);
        // the old sum stays on screen until the new one is in: a number that arrives must not blink the bar
        var before = summary;
        Sum(selection, entries);
        summary ??= before;
        ScheduleFit();
    }

    private void Toggled()
    {
        if (window.StatusBar is { } bar) bar.Visibility = Hidden ? Visibility.Collapsed : Visibility.Visible;
        if (Hidden)
        {
            summing?.Cancel();
            (summedSelection, summedEntries) = (null, null);
        }
        // the menu's check mark, and everything this bar missed
        window.Model.Announce(window.Model.ActivePane.Id);
        ReadVolume();
    }

    // MARK: following the pane

    private void Update()
    {
        if (Hidden) return;
        var clock = Stopwatch.StartNew();
        var pane = window.Model.ActivePane;
        var entries = window.Model.Entries(pane.Id);
        var loaded = entries.State == LoadState.Loaded && pane.ListsFolder; // a terminal has no items to count
        items = loaded ? entries.Entries.Count : null;
        selected = loaded ? pane.Selection.Count : 0;
        if (selected == 0)
        {
            summing?.Cancel();
            (summedSelection, summedEntries, summary) = (null, null, null);
        }
        else if (!ReferenceEquals(summedSelection, pane.Selection) || !ReferenceEquals(summedEntries, entries.Entries))
            Sum(pane.Selection, entries.Entries);
        ShowPath(pane, entries);
        if (roomRoot != null && !PathUtil.Same(roomRoot, store.VolumeOf(pane.Path)?.Path))
        {
            (room, roomRoot) = (null, null); // another drive: not its numbers
            ReadVolume();
        }
        else if (roomRoot == null) ReadVolume();
        ScheduleFit();
        longestUpdate = Math.Max(longestUpdate, clock.Elapsed.TotalMilliseconds);
    }

    private void Sum(IReadOnlyList<string> selection, IReadOnlyList<FileEntry> entries)
    {
        summing?.Cancel();
        (summedSelection, summedEntries) = (selection, entries);
        summary = null; // one selection's size is never drawn beside another's count
        if (entries.Count <= InlineLimit) summary = SelectionSize.Summarize(selection, entries, StatusBarSeams.FolderSizes);
        else _ = SumInBackgroundAsync(selection, entries, (summing = new CancellationTokenSource()).Token);
    }

    private async Task SumInBackgroundAsync(IReadOnlyList<string> selection, IReadOnlyList<FileEntry> entries, CancellationToken cancel)
    {
        try
        {
            await Task.Delay(40, cancel); // arrows held down: add up where the user stops
            backgroundSums++;
            var found = await Task.Run(() => SelectionSize.Summarize(selection, entries, StatusBarSeams.FolderSizes, () => cancel.IsCancellationRequested));
            if (cancel.IsCancellationRequested || found == null) return;
            summary = found;
            ScheduleFit();
        }
        catch (OperationCanceledException) { }
    }

    private void ShowPath(PaneState pane, PaneEntries entries)
    {
        FileEntry? one = null;
        if (selected == 1)
        {
            var path = pane.Selection[0];
            foreach (var entry in entries.Entries)
                if (PathUtil.Comparer.Equals(entry.Path, path))
                {
                    one = entry;
                    break;
                }
        }
        // a drive's own name for its root; a folder standing in for a drive (tests) is not a root
        var drive = one == null ? null : store.VolumeOf(one.Path);
        Crumbs.Show(one, drive != null && PathUtil.IsRoot(drive.Path) ? drive.Title : null);
    }

    private async void ReadVolume()
    {
        if (Hidden) return;
        var path = window.Model.ActivePane.Path;
        var mine = ++volumeTicket;
        var volume = store.VolumeOf(path);
        if (volume == null || VolumesStore.IsEjecting(volume.Path))
        {
            (room, roomRoot) = (null, null);
            ScheduleFit();
            return;
        }
        volumeReads++;
        var read = await Task.Run(() => store.Capacity(volume));
        if (mine != volumeTicket) return;
        roomRoot = volume.Path;
        room = read is { } r ? (volume.Title, r.Free, r.Total) : null;
        ScheduleFit();
    }

    // MARK: fitting

    private void ScheduleFit()
    {
        if (fitPending) return;
        fitPending = queue.TryEnqueue(() =>
        {
            fitPending = false;
            var clock = Stopwatch.StartNew();
            Fit();
            longestUpdate = Math.Max(longestUpdate, clock.Elapsed.TotalMilliseconds);
        });
    }

    private void Fit()
    {
        if (Hidden || window.StatusBar is not { } bar) return;
        fits++;

        string CountText(bool shortForm) => items is { } n ? StatusText.Items(n, StatusBarSeams.GroupCount?.Invoke(window) ?? 0, shortForm) : "";
        string SelectionText(bool shortForm)
        {
            if (selected == 0) return "";
            var text = StatusText.Selected(selected, shortForm);
            return !shortForm && StatusText.SelectionSizeText(summary) is { } size ? text + " " + size : text;
        }
        string DriveText(bool shortForm) => room is { } r && !window.Model.ActivePane.IsSuperDrop ? StatusText.Volume(r.Name, r.Free, r.Total, shortForm) ?? "" : "";

        // the other things on the right (the icon-size slider)
        var right = Volume.Parent as StackPanel;
        double others = 0;
        if (right != null)
            foreach (var child in right.Children)
            {
                if (ReferenceEquals(child, Volume) || child is not FrameworkElement { Visibility: Visibility.Visible } element) continue;
                element.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
                if (element.DesiredSize.Width > 0) others += (others > 0 ? right.Spacing : 0) + element.DesiredSize.Width;
            }
        var spacing = (Count.Parent as StackPanel)?.Spacing ?? 0;
        double LeftWidth(bool shortForm)
        {
            var width = Width(CountText(shortForm));
            var selection = Width(SelectionText(shortForm));
            return width + (selection > 0 ? spacing + selection : 0);
        }
        double RightWidth(string drive)
        {
            var width = Width(drive);
            return width == 0 ? others : width + (others > 0 ? (right?.Spacing ?? 0) + others : 0);
        }

        var inner = bar.ActualWidth - bar.Padding.Left - bar.Padding.Right;
        if (inner > 0)
        {
            var widths = new StatusFit.Widths(
                LeftWidth(false), LeftWidth(true), RightWidth(DriveText(false)), RightWidth(DriveText(true)), others);
            wording = StatusFit.Choose(inner, bar.ColumnSpacing, widths, Crumbs.HasPath);
        }

        var leftShort = wording.Left == StatusFit.Left.Short;
        Set(Count, CountText(leftShort));
        Set(Selection, SelectionText(leftShort));
        var spoken = StatusText.SelectionSizeSpoken(summary);
        AutomationProperties.SetHelpText(Selection, spoken ?? "");
        Selection.Visibility = selected > 0 ? Visibility.Visible : Visibility.Collapsed;
        var drive = wording.Right == StatusFit.Right.Hidden ? "" : DriveText(wording.Right == StatusFit.Right.Short);
        Set(Volume, drive);
        Volume.Visibility = drive.Length > 0 ? Visibility.Visible : Visibility.Collapsed;

        if (inner <= 0) return;
        var leftWidth = LeftWidth(leftShort);
        var rightWidth = RightWidth(drive);
        // a bar too narrow even for that cuts the selection's text, never lets the sides run into each other
        var over = leftWidth + bar.ColumnSpacing * 2 + rightWidth - inner;
        Selection.MaxWidth = over > 0 ? Math.Max(0, Width(Selection.Text) - over) : double.PositiveInfinity;
        Crumbs.Fit(Math.Max(0, inner - leftWidth - rightWidth - 2 * bar.ColumnSpacing));
    }

    private double Width(string text)
    {
        if (text.Length == 0) return 0;
        probe.Text = text;
        probe.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        return probe.DesiredSize.Width;
    }

    private static void Set(TextBlock block, string text)
    {
        if (block.Text != text) block.Text = text;
    }

    private static TextBlock Line(string? id)
    {
        var text = new TextBlock
        {
            Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"], VerticalAlignment = VerticalAlignment.Center,
            TextWrapping = TextWrapping.NoWrap, TextTrimming = TextTrimming.CharacterEllipsis,
        };
        if (id != null) AutomationProperties.SetAutomationId(text, id);
        return text;
    }

    public object Describe() => new
    {
        hidden = Hidden,
        barWidth = window.StatusBar?.ActualWidth ?? 0,
        left = wording.Left.ToString().ToLowerInvariant(),
        right = wording.Right.ToString().ToLowerInvariant(),
        count = Count.Text,
        selection = Selection.Text,
        volume = Volume.Text,
        crumbs = Crumbs.Describe(),
        backgroundSums,
        volumeReads,
        fits,
        // the longest the bar itself ever held the UI thread
        longestUpdateMs = longestUpdate,
    };
}
