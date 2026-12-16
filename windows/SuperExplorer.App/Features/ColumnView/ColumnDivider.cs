using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.ColumnView;

/// <summary>The line at the right edge of a column: drag it to resize. Assistive technology (and a test) sets its value.</summary>
public sealed partial class ColumnDivider : Grid
{
    private readonly Func<double> width;
    private (double X, double Width)? drag;

    /// <summary>The width the drag wants, while it goes on.</summary>
    public event Action<double>? Resizing;
    /// <summary>The width was set (a drag ended, or a value was given).</summary>
    public event Action<double>? Resized;

    public ColumnDivider(int depth, Func<double> width)
    {
        this.width = width;
        Width = 9;
        HorizontalAlignment = HorizontalAlignment.Right;
        Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        Children.Add(new Microsoft.UI.Xaml.Shapes.Rectangle
        {
            Width = 1, HorizontalAlignment = HorizontalAlignment.Center,
            Fill = (Brush)Application.Current.Resources["DividerStrokeColorDefaultBrush"],
        });
        ProtectedCursor = InputSystemCursor.Create(InputSystemCursorShape.SizeWestEast);
        AutomationProperties.SetAutomationId(this, "column-divider:" + depth);
        AutomationProperties.SetName(this, $"Column {depth + 1} width");
        PointerPressed += (_, args) =>
        {
            var point = args.GetCurrentPoint(null);
            if (!point.Properties.IsLeftButtonPressed || !CapturePointer(args.Pointer)) return;
            drag = (point.Position.X, this.width());
            args.Handled = true;
        };
        PointerMoved += (_, args) =>
        {
            if (drag is { } from) Resizing?.Invoke(ColumnWidths.Clamp(from.Width + args.GetCurrentPoint(null).Position.X - from.X));
        };
        PointerReleased += (_, args) =>
        {
            ReleasePointerCapture(args.Pointer);
            End();
        };
        PointerCaptureLost += (_, _) => End();
    }

    private void End()
    {
        if (drag is null) return;
        drag = null;
        Resized?.Invoke(width());
    }

    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

    private sealed partial class Peer(ColumnDivider divider) : FrameworkElementAutomationPeer(divider), IRangeValueProvider
    {
        protected override object GetPatternCore(PatternInterface patternInterface) =>
            patternInterface == PatternInterface.RangeValue ? this : base.GetPatternCore(patternInterface);

        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Thumb;
        protected override bool IsControlElementCore() => true;

        public double Value => divider.width();
        public double Minimum => ColumnWidths.Minimum;
        public double Maximum => ColumnWidths.Maximum;
        public double SmallChange => 1;
        public double LargeChange => 10;
        public bool IsReadOnly => false;

        public void SetValue(double value)
        {
            var next = ColumnWidths.Clamp(value);
            divider.Resizing?.Invoke(next);
            divider.Resized?.Invoke(next);
        }
    }
}
