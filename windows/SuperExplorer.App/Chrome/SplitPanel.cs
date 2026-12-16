using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;
using SuperExplorer.Core;

namespace SuperExplorer.App.Chrome;

/// <summary>A divider between panes: a thin line in a wider strip that can be taken hold of.</summary>
public sealed class Splitter : Grid
{
    public Splitter(bool vertical)
    {
        Vertical = vertical;
        Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent); // takes the pointer
        var line = new Border
        {
            HorizontalAlignment = vertical ? HorizontalAlignment.Center : HorizontalAlignment.Stretch,
            VerticalAlignment = vertical ? VerticalAlignment.Stretch : VerticalAlignment.Center,
            IsHitTestVisible = false, Background = new SolidColorBrush(Microsoft.UI.Colors.Gray) { Opacity = 0.5 },
        };
        if (vertical) line.Width = 1; else line.Height = 1;
        Children.Add(line);
        ProtectedCursor = InputSystemCursor.Create(vertical ? InputSystemCursorShape.SizeWestEast : InputSystemCursorShape.SizeNorthSouth);
        IsTabStop = true;
        UseSystemFocusVisuals = true;
    }

    public bool Vertical { get; }
}

/// <summary>
/// Places up to four pane slots and the dividers between them: <see cref="Shape"/> says which pane lies where, <see cref="Sizes"/> where
/// the dividers are. Panes keep <see cref="SplitMetrics"/>' minimums (<see cref="SplitRatio"/>). A pane's element is only placed, never
/// moved to another parent, so a layout change leaves the views it keeps as they are.
/// </summary>
public sealed class SplitPanel : Panel
{
    public const double Divider = 5;

    private SplitShape shape = new(TabLayout.Single, []);
    private SplitSizes sizes = SplitSizes.Equal;
    private readonly Dictionary<PaneId, UIElement> slots = [];
    private readonly Splitter column = new(vertical: true);
    private readonly Splitter row = new(vertical: false);

    public SplitPanel()
    {
        column.Visibility = row.Visibility = Visibility.Collapsed;
        Children.Add(column);
        Children.Add(row);
    }

    public Splitter ColumnDivider => column;
    public Splitter RowDivider => row;
    public SplitShape Shape => shape;
    public SplitSizes Sizes => sizes;

    public void Set(SplitShape newShape, SplitSizes newSizes, IReadOnlyDictionary<PaneId, UIElement> panes)
    {
        shape = newShape;
        sizes = newSizes;
        foreach (var (id, element) in slots.ToList())
            if (!panes.ContainsKey(id))
            {
                Children.Remove(element);
                slots.Remove(id);
            }
        foreach (var (id, element) in panes)
            if (!slots.ContainsKey(id))
            {
                Children.Insert(0, element); // under the dividers
                slots[id] = element;
            }
        column.Visibility = shape.HasColumnDivider ? Visibility.Visible : Visibility.Collapsed;
        row.Visibility = shape.HasRowDivider ? Visibility.Visible : Visibility.Collapsed;
        InvalidateMeasure();
    }

    /// <summary>Moves the dividers without telling anyone (a drag in progress).</summary>
    public void SetSizes(SplitSizes newSizes)
    {
        sizes = newSizes;
        InvalidateArrange();
    }

    /// <summary>The room the first column / row is a share of.</summary>
    public (double Col, double Row) Available(Size size) =>
        (Math.Max(0, size.Width - Divider), Math.Max(0, size.Height - (shape.HasRowDivider ? Divider : 0)));

    /// <summary>The slot rectangles and the dividers', by the shape and the shares.</summary>
    public (Dictionary<PaneId, Rect> Panes, Rect Column, Rect Row) Plan(Size size)
    {
        var plan = new Dictionary<PaneId, Rect>();
        var rows = shape.Rows;
        var (availCol, availRow) = Available(size);
        var colShare = shape.HasColumnDivider ? SplitRatio.Clamp(sizes.Col, availCol, SplitMetrics.MinPaneWidth) : 1;
        var rowShare = shape.HasRowDivider ? SplitRatio.Clamp(sizes.Row, availRow, SplitMetrics.MinPaneHeight) : 1;
        var c0 = shape.HasColumnDivider ? Math.Round(availCol * colShare) : size.Width;
        var r0 = shape.HasRowDivider ? Math.Round(availRow * rowShare) : size.Height;
        double y = 0;
        for (var r = 0; r < rows.Count; r++)
        {
            var height = rows.Count == 1 ? size.Height : r == 0 ? r0 : Math.Max(0, size.Height - r0 - Divider);
            var cells = rows[r];
            if (cells.Count == 1) plan[cells[0]] = new Rect(0, y, size.Width, height);
            else
            {
                plan[cells[0]] = new Rect(0, y, c0, height);
                plan[cells[1]] = new Rect(c0 + Divider, y, Math.Max(0, size.Width - c0 - Divider), height);
            }
            y += height + Divider;
        }
        // one vertical line through both rows of a grid; only through the top row when the bottom pane spans
        var allTwo = rows.Count > 0 && rows.All(r => r.Count == 2);
        var columnRect = shape.HasColumnDivider ? new Rect(c0, 0, Divider, allTwo ? size.Height : r0) : Rect.Empty;
        var rowRect = shape.HasRowDivider ? new Rect(0, r0, size.Width, Divider) : Rect.Empty;
        return (plan, columnRect, rowRect);
    }

    protected override Size MeasureOverride(Size available)
    {
        var size = new Size(double.IsInfinity(available.Width) ? 800 : available.Width, double.IsInfinity(available.Height) ? 600 : available.Height);
        var (panes, columnRect, rowRect) = Plan(size);
        foreach (var (id, element) in slots)
            element.Measure(panes.TryGetValue(id, out var rect) ? new Size(rect.Width, rect.Height) : new Size(0, 0));
        if (!columnRect.IsEmpty) column.Measure(new Size(columnRect.Width, columnRect.Height));
        if (!rowRect.IsEmpty) row.Measure(new Size(rowRect.Width, rowRect.Height));
        return size;
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        var (panes, columnRect, rowRect) = Plan(finalSize);
        foreach (var (id, element) in slots)
        {
            if (panes.TryGetValue(id, out var rect)) element.Arrange(rect);
            else element.Arrange(new Rect(0, 0, 0, 0));
        }
        column.Arrange(columnRect.IsEmpty ? new Rect(0, 0, 0, 0) : columnRect);
        row.Arrange(rowRect.IsEmpty ? new Rect(0, 0, 0, 0) : rowRect);
        Canvas.SetZIndex(column, 1);
        return finalSize;
    }
}
