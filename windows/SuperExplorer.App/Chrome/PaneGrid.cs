using System.Runtime.CompilerServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.System;

namespace SuperExplorer.App.Chrome;

/// <summary>
/// A tab's panes: one <see cref="PaneHost"/> for each pane of the model's tab, placed by a <see cref="SplitPanel"/>, with the dividers
/// that drag (double-click puts one back to half; the arrow keys, Home and End move a focused one). The model owns the layout and the
/// shares; this only draws them and writes a drag back when the pointer goes up.
/// </summary>
public sealed class PaneGrid
{
    private static readonly ConditionalWeakTable<WindowContext, PaneGrid> All = [];

    private readonly WindowContext window;
    private readonly SplitPanel panel = new();
    private readonly Dictionary<PaneId, PaneHost> hosts = [];
    private double dragStartShare, dragStartPos;
    private bool dragging;

    public static PaneGrid? For(WindowContext window) => All.TryGetValue(window, out var found) ? found : null;

    public PaneGrid(Panel container, WindowContext window)
    {
        this.window = window;
        All.Add(window, this);
        container.Children.Add(panel);
        window.Model.LayoutChanged += Sync;
        window.FocusActivePane = () => Host(window.Model.ActiveTab.ActivePaneId)?.FocusContent();
        window.WhenClosed(() =>
        {
            window.Model.LayoutChanged -= Sync;
            foreach (var host in hosts.Values) host.Dispose();
            hosts.Clear();
        });
        Wire(panel.ColumnDivider, column: true);
        Wire(panel.RowDivider, column: false);
        Sync();
    }

    public SplitPanel Panel => panel;

    /// <summary>True from a layout change until the new panes have loaded and the focus has come to rest.</summary>
    public bool IsSettling => settling > 0;
    private int settling;

    private void Settle()
    {
        settling++;
        var queue = panel.DispatcherQueue;
        // two idle turns: the panes load and take (and give back) the keyboard in the turns after the layout
        void Done() { settling--; if (settling == 0) FocusSoon(); }
        if (!queue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () =>
                queue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, Done)))
            settling--;
    }

    private void FocusSoon()
    {
        // the keyboard goes back to the pane the model says is active, if it wandered off into another pane
        var active = Host(window.Model.ActiveTab.ActivePaneId);
        if (active == null) return;
        if (hosts.Values.Any(h => h != active && h.HasKeyboard)) active.FocusContent();
    }
    public PaneHost? Host(PaneId id) => hosts.TryGetValue(id, out var found) ? found : null;
    public IReadOnlyDictionary<PaneId, PaneHost> Hosts => hosts;

    private void Sync()
    {
        Settle();
        var tab = window.Model.ActiveTab;
        var ids = tab.Panes.Select(p => p.Id).ToHashSet();
        foreach (var gone in hosts.Keys.Where(id => !ids.Contains(id)).ToList())
        {
            hosts[gone].Dispose();
            hosts.Remove(gone);
        }
        foreach (var id in ids)
            if (!hosts.ContainsKey(id)) hosts[id] = new PaneHost(window, id);
        panel.Set(tab.Shape, tab.Split, hosts.ToDictionary(h => h.Key, h => (UIElement)h.Value.Element));
        AutomationProperties.SetName(panel.ColumnDivider, "Divider between the panes, left and right");
        AutomationProperties.SetName(panel.RowDivider, "Divider between the panes, top and bottom");
        AutomationProperties.SetAutomationId(panel.ColumnDivider, "split.divider:column");
        AutomationProperties.SetAutomationId(panel.RowDivider, "split.divider:row");
        panel.ColumnDivider.SetValue(AutomationProperties.HelpTextProperty, SplitRatio.Percent(tab.Split.Col) + " %");
        panel.RowDivider.SetValue(AutomationProperties.HelpTextProperty, SplitRatio.Percent(tab.Split.Row) + " %");
    }

    private (double Col, double Row) Available => panel.Available(new Windows.Foundation.Size(panel.ActualWidth, panel.ActualHeight));

    private void Wire(Splitter splitter, bool column)
    {
        double Min() => column ? SplitMetrics.MinPaneWidth : SplitMetrics.MinPaneHeight;
        double Avail() => column ? Available.Col : Available.Row;
        double Share(SplitSizes s) => column ? s.Col : s.Row;
        SplitSizes With(double share) => column ? new SplitSizes(share, panel.Sizes.Row) : new SplitSizes(panel.Sizes.Col, share);

        splitter.PointerPressed += (_, e) =>
        {
            if (!e.GetCurrentPoint(splitter).Properties.IsLeftButtonPressed) return;
            splitter.CapturePointer(e.Pointer);
            dragging = true;
            dragStartShare = Share(panel.Sizes);
            dragStartPos = Position(e);
            e.Handled = true;
        };
        splitter.PointerMoved += (_, e) =>
        {
            if (!dragging) return;
            panel.SetSizes(With(SplitRatio.Dragged(dragStartShare, Position(e) - dragStartPos, Avail(), Min())));
        };
        void End(PointerRoutedEventArgs e)
        {
            if (!dragging) return;
            dragging = false;
            splitter.ReleasePointerCapture(e.Pointer);
            window.Model.SetSplitSizes(panel.Sizes); // saved when the pointer goes up, as the Mac does
        }
        splitter.PointerReleased += (_, e) => End(e);
        splitter.PointerCaptureLost += (_, _) => { if (dragging) { dragging = false; window.Model.SetSplitSizes(panel.Sizes); } };
        splitter.DoubleTapped += (_, e) =>
        {
            window.Model.SetSplitSizes(With(0.5));
            e.Handled = true;
        };
        splitter.KeyDown += (_, e) =>
        {
            var step = e.Key switch
            {
                VirtualKey.Left or VirtualKey.Up => SplitRatio.Step.Less,
                VirtualKey.Right or VirtualKey.Down => SplitRatio.Step.More,
                VirtualKey.Home => SplitRatio.Step.Smallest,
                VirtualKey.End => SplitRatio.Step.Largest,
                _ => (SplitRatio.Step?)null,
            };
            if (step is not { } s) return;
            e.Handled = true;
            window.Model.SetSplitSizes(With(SplitRatio.Stepped(Share(window.Model.ActiveTab.Split), s, Avail(), Min())));
        };

        double Position(PointerRoutedEventArgs e)
        {
            var point = e.GetCurrentPoint(panel).Position;
            return column ? point.X : point.Y;
        }
    }

    /// <summary>Moves a divider by a key from outside the divider (the commands); null axis = both back to half.</summary>
    public void Step(bool? column, SplitRatio.Step step)
    {
        var sizes = window.Model.ActiveTab.Split;
        var (availCol, availRow) = Available;
        var next = column switch
        {
            true => new SplitSizes(SplitRatio.Stepped(sizes.Col, step, availCol, SplitMetrics.MinPaneWidth), sizes.Row),
            false => new SplitSizes(sizes.Col, SplitRatio.Stepped(sizes.Row, step, availRow, SplitMetrics.MinPaneHeight)),
            _ => SplitSizes.Equal,
        };
        window.Model.SetSplitSizes(next);
    }
}
