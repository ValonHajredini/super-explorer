using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.Core;
using Windows.Foundation;
using Windows.System;
using Windows.UI.Core;

namespace SuperExplorer.App.Features.DetailsList;

/// <summary>What the selection rectangle needs to know about the list it is drawn on.</summary>
public interface IMarqueeHost
{
    ScrollViewer? Scroller { get; }
    int RowCount { get; }
    double RowHeight { get; }
    /// <summary>Where the columns end, in the list's content coordinates.</summary>
    double RowRight { get; }
    IndexRanges ReadSelection();
    void ShowSelection(IndexRanges rows);
    /// <summary>The rows a rectangle between two points of the content touches. A grid answers for its tiles.</summary>
    IndexRanges Touched(double fromX, double fromY, double toX, double toY) =>
        Math.Min(fromX, toX) < RowRight && Math.Max(fromX, toX) > 0 ? RowSelection.Rows(fromY, toY, RowHeight, RowCount) : IndexRanges.Empty;
    /// <summary>The rectangle began (true) or is gone (false: the selection is final and may be told to the model).</summary>
    void Selecting(bool on);
}

/// <summary>
/// The selection rectangle: a drag that starts beside a file (anywhere that is not its icon or name) draws it, Ctrl toggles what
/// it touches, Shift adds it, Esc takes it back, and it scrolls the list when the pointer leaves it. A press that does not move
/// stays an ordinary click.
/// </summary>
public sealed class Marquee
{
    private const double Threshold = 4;

    private readonly ListViewBase list;
    private readonly FrameworkElement band;
    private readonly IMarqueeHost host;
    private readonly DispatcherTimer scroll = new() { Interval = TimeSpan.FromMilliseconds(30) };
    private Point press; // content coordinates
    private Point pointer; // list coordinates
    private IndexRanges basis = IndexRanges.Empty;
    private MarqueeMode mode;
    private bool pressed, active, pressedOffRows;

    public Marquee(ListViewBase list, FrameworkElement band, IMarqueeHost host)
    {
        this.list = list;
        this.band = band;
        this.host = host;
        list.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler(OnPressed), true);
        list.AddHandler(UIElement.PointerMovedEvent, new PointerEventHandler(OnMoved), true);
        list.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler(OnReleased), true);
        list.PointerCaptureLost += (_, args) => { if (ReferenceEquals(args.OriginalSource, list)) Finish(); };
        scroll.Tick += (_, _) => AutoScroll();
    }

    public bool IsActive => active;

    private void OnPressed(object sender, PointerRoutedEventArgs args)
    {
        var point = args.GetCurrentPoint(list);
        // a finger drags to scroll; only a mouse or a pen draws rectangles
        if (args.Pointer.PointerDeviceType == PointerDeviceType.Touch || !point.Properties.IsLeftButtonPressed) return;
        var onFile = false;
        var onRow = false;
        for (var at = args.OriginalSource as DependencyObject; at != null && !ReferenceEquals(at, list); at = VisualTreeHelper.GetParent(at))
        {
            if (at is ScrollBar) return;
            if (at is FrameworkElement { Tag: "file" }) onFile = true;
            if (at is SelectorItem) onRow = true;
        }
        var modifiers = MarqueeMode.Replace;
        if (IsDown(VirtualKey.Control)) modifiers = MarqueeMode.Toggle;
        else if (IsDown(VirtualKey.Shift)) modifiers = MarqueeMode.Add;
        Press(point.Position, onFile, onRow, modifiers);
    }

    private static bool IsDown(VirtualKey key) => InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down);

    private void OnMoved(object sender, PointerRoutedEventArgs args)
    {
        if (!pressed && !active) return;
        var point = args.GetCurrentPoint(list);
        if (!point.Properties.IsLeftButtonPressed) { Finish(); return; }
        var begins = Move(point.Position);
        if (!begins) return;
        // take the pointer from the row under it, so that letting go is not a click on that row
        for (var at = args.OriginalSource as DependencyObject; at != null && !ReferenceEquals(at, list); at = VisualTreeHelper.GetParent(at))
            if (at is UIElement element) element.ReleasePointerCaptures();
        list.CapturePointer(args.Pointer);
    }

    private void OnReleased(object sender, PointerRoutedEventArgs args)
    {
        if (!pressed && !active) return;
        list.ReleasePointerCapture(args.Pointer);
        Finish();
    }

    // MARK: the gesture itself (points are in the list's coordinates; the test driver calls these too)

    public void Press(Point at, bool onFile, bool onRow, MarqueeMode how)
    {
        pressed = !onFile;
        pressedOffRows = !onRow;
        if (!pressed || host.Scroller is not { } viewer) return;
        mode = how;
        basis = host.ReadSelection();
        press = new Point(at.X + viewer.HorizontalOffset, at.Y + viewer.VerticalOffset);
        pointer = at;
    }

    /// <summary>True on the move that starts the rectangle.</summary>
    public bool Move(Point at)
    {
        if (host.Scroller is not { } viewer) return false;
        pointer = at;
        var begins = false;
        if (!active)
        {
            if (!pressed) return false;
            var dx = at.X + viewer.HorizontalOffset - press.X;
            var dy = at.Y + viewer.VerticalOffset - press.Y;
            if (Math.Abs(dx) < Threshold && Math.Abs(dy) < Threshold) return false;
            active = begins = true;
            host.Selecting(true);
            scroll.Start();
        }
        Update();
        return begins;
    }

    public void Finish()
    {
        if (active)
        {
            End();
            host.Selecting(false);
        }
        else if (pressed && pressedOffRows && mode == MarqueeMode.Replace)
        {
            // a click on the empty space below or beside the rows lets go of the selection, as in Explorer
            host.Selecting(true);
            host.ShowSelection(IndexRanges.Empty);
            host.Selecting(false);
        }
        pressed = false;
    }

    public void Cancel()
    {
        if (!active) { pressed = false; return; }
        host.ShowSelection(basis);
        End();
        pressed = false;
        host.Selecting(false);
    }

    private void End()
    {
        active = false;
        pressed = false;
        scroll.Stop();
        band.Visibility = Visibility.Collapsed;
    }

    private void Update()
    {
        if (host.Scroller is not { } viewer) return;
        var x = pointer.X + viewer.HorizontalOffset;
        var y = pointer.Y + viewer.VerticalOffset;
        var hits = host.Touched(press.X, press.Y, x, y);
        host.ShowSelection(RowSelection.Merged(basis, hits, mode));

        double left = Math.Max(0, Math.Min(press.X, x) - viewer.HorizontalOffset), top = Math.Max(0, Math.Min(press.Y, y) - viewer.VerticalOffset);
        double right = Math.Min(list.ActualWidth, Math.Max(press.X, x) - viewer.HorizontalOffset);
        double bottom = Math.Min(list.ActualHeight, Math.Max(press.Y, y) - viewer.VerticalOffset);
        band.Margin = new Thickness(left, top, 0, 0);
        band.Width = Math.Max(0, right - left);
        band.Height = Math.Max(0, bottom - top);
        band.Visibility = Visibility.Visible;
    }

    private void AutoScroll()
    {
        if (!active || host.Scroller is not { } viewer) return;
        var beyond = pointer.Y < 0 ? pointer.Y : Math.Max(0, pointer.Y - list.ActualHeight);
        if (beyond == 0) return;
        viewer.ChangeView(null, viewer.VerticalOffset + Math.Clamp(beyond / 2, -120, 120), null, true);
        Update();
    }
}
