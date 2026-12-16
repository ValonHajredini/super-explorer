using Microsoft.UI.Dispatching;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;

namespace SuperExplorer.App.Features.Navigation;

/// <summary>
/// Back / Forward: a click goes one step, holding the button (or a right-click, or "expand" for assistive technology) lists the
/// history. <see cref="Step"/> is the click; <see cref="History"/> fills the menu each time it opens.
/// </summary>
public sealed partial class HistoryButton : Button
{
    private DispatcherQueueTimer? hold;
    private bool held;
    private MenuFlyout? menu;

    public event Action? Step;
    public Func<IEnumerable<MenuFlyoutItem>>? History { get; set; }

    public HistoryButton()
    {
        Click += (_, _) =>
        {
            if (!held) Step?.Invoke();
        };
        // a Button marks these handled, so they are asked for anyway
        AddHandler(PointerPressedEvent, new PointerEventHandler(Pressed), true);
        AddHandler(PointerReleasedEvent, new PointerEventHandler((_, _) =>
        {
            hold?.Stop();
            held = false; // the click of this release, if any, has been and gone
        }), true);
        PointerExited += (_, _) => hold?.Stop();
        ContextRequested += (_, args) =>
        {
            args.Handled = true;
            ShowHistory();
        };
    }

    private void Pressed(object sender, PointerRoutedEventArgs e)
    {
        held = false;
        if (e.GetCurrentPoint(this).Properties.PointerUpdateKind != PointerUpdateKind.LeftButtonPressed) return;
        if (hold == null)
        {
            hold = DispatcherQueue.CreateTimer();
            hold.Interval = TimeSpan.FromMilliseconds(500);
            hold.IsRepeating = false;
            hold.Tick += (_, _) =>
            {
                held = true;
                ReleasePointerCaptures(); // the release that follows is no click
                ShowHistory();
            };
        }
        hold.Start();
    }

    public void ShowHistory()
    {
        var items = History?.Invoke().ToList();
        if (items == null || items.Count == 0 || !IsEnabled) return;
        menu?.Hide();
        menu = new MenuFlyout();
        foreach (var item in items) menu.Items.Add(item);
        menu.Closed += (_, _) => held = false; // the release may have gone to the menu, not to us
        menu.ShowAt(this, new Microsoft.UI.Xaml.Controls.Primitives.FlyoutShowOptions
        {
            Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.BottomEdgeAlignedLeft,
        });
    }

    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

    private sealed partial class Peer(HistoryButton button) : ButtonAutomationPeer(button), IExpandCollapseProvider
    {
        protected override object GetPatternCore(PatternInterface patternInterface) =>
            patternInterface == PatternInterface.ExpandCollapse ? this : base.GetPatternCore(patternInterface);

        public ExpandCollapseState ExpandCollapseState =>
            button.menu?.IsOpen == true ? ExpandCollapseState.Expanded : ExpandCollapseState.Collapsed;

        public void Expand() => button.DispatcherQueue.TryEnqueue(button.ShowHistory);
        public void Collapse() => button.DispatcherQueue.TryEnqueue(() => button.menu?.Hide());
    }
}
