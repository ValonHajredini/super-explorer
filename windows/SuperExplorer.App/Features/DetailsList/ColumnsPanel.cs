using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.Core;
using Windows.Foundation;

namespace SuperExplorer.App.Features.DetailsList;

/// <summary>
/// Lays out one line of the list — the header or a row — by the column layout: each child says which column it is
/// (<c>local:ColumnsPanel.Column="date"</c>). The widths and the order live in one place, the <see cref="ListColumnLayout"/>.
/// </summary>
public sealed partial class ColumnsPanel : Panel
{
    /// <summary>The room left empty at the right of every column.</summary>
    public const double Gap = 12;

    public static readonly DependencyProperty ColumnProperty =
        DependencyProperty.RegisterAttached("Column", typeof(string), typeof(ColumnsPanel), new PropertyMetadata(""));

    public static void SetColumn(DependencyObject element, string value) => element.SetValue(ColumnProperty, value);
    public static string GetColumn(DependencyObject element) => (string)element.GetValue(ColumnProperty);

    private ListColumnLayout? layout;

    public ListColumnLayout Layout
    {
        get => layout ?? ListColumnLayout.Default;
        set
        {
            if (ReferenceEquals(layout, value)) return;
            layout = value;
            foreach (var child in Children)
                if (ListColumns.FromKey(GetColumn(child)) is { } column)
                    child.Visibility = value.IsVisible(column) ? Visibility.Visible : Visibility.Collapsed;
            InvalidateMeasure();
            InvalidateArrange();
        }
    }

    protected override Size MeasureOverride(Size availableSize)
    {
        double height = 0;
        foreach (var child in Children)
        {
            if (ListColumns.FromKey(GetColumn(child)) is not { } column) continue;
            child.Measure(new Size(Math.Max(0, Layout.Width(column) - Gap), availableSize.Height));
            height = Math.Max(height, child.DesiredSize.Height);
        }
        if (!double.IsInfinity(availableSize.Height) && !double.IsNaN(Height)) height = Height;
        return new Size(Layout.TotalWidth, height);
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        double x = 0;
        foreach (var column in Layout.Visible)
        {
            var width = Layout.Width(column);
            foreach (var child in Children)
                if (GetColumn(child) == column.Key())
                    child.Arrange(new Rect(x, 0, Math.Max(0, width - Gap), finalSize.Height));
            x += width;
        }
        return new Size(Math.Max(x, finalSize.Width), finalSize.Height);
    }
}
