using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.DetailsList;

/// <summary>
/// The column header: click sorts, drag moves a column, the line at a column's right edge resizes it (double-click fits), and the
/// right-click menu shows, hides, fits and moves columns. It only says what the user asked for; the view does it.
/// </summary>
public sealed class ListHeader
{
    private const double DragStart = 8;

    private readonly ColumnsPanel panel;
    private readonly FrameworkElement marker;
    private readonly Dictionary<ListColumnId, Cell> cells = [];
    private ListColumnLayout layout = ListColumnLayout.Default;
    private (ListColumnId Column, double X)? press;
    private bool dragging;

    public event Action<ListColumnId>? SortRequested;
    /// <summary>A width while the line is being dragged (shown, not yet remembered).</summary>
    public event Action<ListColumnId, double>? Resizing;
    public event Action<ListColumnId, double>? Resized;
    public event Action<ListColumnId, int>? MoveRequested;
    public event Action<ListColumnId?>? FitRequested;
    public event Action<ListColumnId>? ToggleRequested;

    private sealed record Cell(Grid Root, Button Button, FontIcon Arrow, ColumnGrip Grip);

    /// <param name="panel">The panel the cells go into (its layout is the list's).</param>
    /// <param name="marker">A thin line in the panel's coordinates that shows where a dragged column would land.</param>
    public ListHeader(ColumnsPanel panel, FrameworkElement marker)
    {
        this.panel = panel;
        this.marker = marker;
        foreach (var column in ListColumns.All) Add(column);
    }

    /// <summary>Opens a column's right-click menu (the test seam; people right-click or press Shift+F10).</summary>
    public void ShowMenu(ListColumnId column)
    {
        var cell = cells[column].Root;
        cell.ContextFlyout.ShowAt(cell);
    }

    public void Show(ListColumnLayout columns, SortSpec sort)
    {
        layout = columns;
        if (!panel.Layout.Equals(columns)) Reorder(columns);
        panel.Layout = columns;
        foreach (var (column, cell) in cells)
        {
            var sorted = column.CanSort() && column.SortKey() == sort.Key;
            cell.Arrow.Visibility = sorted ? Visibility.Visible : Visibility.Collapsed;
            cell.Arrow.Glyph = sort.Ascending ? "\uE70E" : "\uE70D";
            AutomationProperties.SetHelpText(cell.Button, sorted ? (sort.Ascending ? "Sorted ascending" : "Sorted descending") : "");
            cell.Grip.Width_ = columns.Width(column);
        }
    }

    /// <summary>Tab order and the accessibility tree follow the columns.</summary>
    private void Reorder(ListColumnLayout columns)
    {
        // taken out and put back: moving children one by one is refused by the collection before the panel is on screen
        panel.Children.Clear();
        foreach (var column in columns.Order) panel.Children.Add(cells[column].Root);
    }

    private void Add(ListColumnId column)
    {
        var title = new TextBlock
        {
            Text = column.Title(), TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center,
            Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
        };
        var arrow = new FontIcon { FontSize = 8, Margin = new Thickness(6, 0, 0, 0), Visibility = Visibility.Collapsed };
        var content = new Grid();
        content.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        content.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        if (column.IsRightAligned()) title.HorizontalAlignment = HorizontalAlignment.Right;
        content.Children.Add(title);
        Grid.SetColumn(arrow, 1);
        content.Children.Add(arrow);

        var button = new Button
        {
            Content = content, Padding = new Thickness(0), MinWidth = 0, MinHeight = 0, BorderThickness = new Thickness(0),
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch,
        };
        AutomationProperties.SetAutomationId(button, "column:" + column.Key());
        AutomationProperties.SetName(button, column.Title());
        button.Click += (_, _) => { if (!dragging && column.CanSort()) SortRequested?.Invoke(column); };
        button.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, args) => Pressed(column, args)), true);
        button.AddHandler(UIElement.PointerMovedEvent, new PointerEventHandler((_, args) => Moved(args)), true);
        button.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler((_, args) => Released(args)), true);
        button.PointerCaptureLost += (_, _) => EndDrag();

        var grip = new ColumnGrip(column);
        grip.Resizing += width => Resizing?.Invoke(column, width);
        grip.Resized += width => Resized?.Invoke(column, width);
        grip.Fit += () => FitRequested?.Invoke(column);

        var cell = new Grid { ContextFlyout = Menu(column) };
        ColumnsPanel.SetColumn(cell, column.Key());
        cell.Children.Add(button);
        cell.Children.Add(grip);
        panel.Children.Add(cell);
        cells[column] = new Cell(cell, button, arrow, grip);
    }

    private MenuFlyout Menu(ListColumnId column)
    {
        var menu = new MenuFlyout();
        MenuFlyoutItem Line(MenuFlyoutItem item, string id, string text, Action run)
        {
            item.Text = text;
            AutomationProperties.SetAutomationId(item, "header-menu:" + id);
            item.Click += (_, _) => run();
            menu.Items.Add(item);
            return item;
        }
        var toggles = ListColumns.HeaderMenu.Select(c => (Column: c, Item: (ToggleMenuFlyoutItem)Line(
            new ToggleMenuFlyoutItem(), c.Key(), c.Title(), () => ToggleRequested?.Invoke(c)))).ToList();
        menu.Items.Add(new MenuFlyoutSeparator());
        MenuFlyoutItem? left = null, right = null;
        if (column != ListColumnId.Name)
        {
            left = Line(new MenuFlyoutItem(), "move-left", "Move left", () => MoveBy(column, -1));
            right = Line(new MenuFlyoutItem(), "move-right", "Move right", () => MoveBy(column, 1));
        }
        Line(new MenuFlyoutItem(), "fit", "Size column to fit", () => FitRequested?.Invoke(column));
        Line(new MenuFlyoutItem(), "fit-all", "Size all columns to fit", () => FitRequested?.Invoke(null));
        menu.Opening += (_, _) =>
        {
            foreach (var (c, item) in toggles) item.IsChecked = layout.IsVisible(c);
            var visible = layout.Visible.ToList();
            if (left != null) left.IsEnabled = visible.IndexOf(column) > 1;
            if (right != null) right.IsEnabled = visible.IndexOf(column) < visible.Count - 1;
        };
        return menu;
    }

    private void MoveBy(ListColumnId column, int by) => MoveRequested?.Invoke(column, layout.Visible.ToList().IndexOf(column) + by);

    // MARK: dragging a column

    private void Pressed(ListColumnId column, PointerRoutedEventArgs args)
    {
        dragging = false;
        var point = args.GetCurrentPoint(panel);
        press = column != ListColumnId.Name && point.Properties.IsLeftButtonPressed ? (column, point.Position.X) : null;
    }

    private void Moved(PointerRoutedEventArgs args)
    {
        if (press is not { } start) return;
        var x = args.GetCurrentPoint(panel).Position.X;
        if (!dragging && Math.Abs(x - start.X) < DragStart) return;
        dragging = true;
        var (_, edge) = Target(x, start.Column);
        marker.Margin = new Thickness(Math.Max(0, edge - 1), 0, 0, 0);
        marker.Visibility = Visibility.Visible;
    }

    private void Released(PointerRoutedEventArgs args)
    {
        if (press is { } start && dragging) MoveRequested?.Invoke(start.Column, Target(args.GetCurrentPoint(panel).Position.X, start.Column).Index);
        press = null;
        marker.Visibility = Visibility.Collapsed;
    }

    private void EndDrag()
    {
        press = null;
        marker.Visibility = Visibility.Collapsed;
    }

    /// <summary>Where a column dropped at <paramref name="x"/> would go: its index among the visible columns and that place's left edge.</summary>
    private (int Index, double Edge) Target(double x, ListColumnId moving)
    {
        double left = 0, edge = 0;
        var index = 0;
        var at = 0;
        foreach (var column in layout.Visible)
        {
            var width = layout.Width(column);
            if (column != moving)
            {
                // past the middle of a column: behind it (nothing goes in front of the name)
                if (column == ListColumnId.Name || x > left + width / 2) { index = at + 1; edge = left + width; }
                at++;
            }
            left += width;
        }
        return (index, edge);
    }
}

/// <summary>The line at the right edge of a header cell: drag it to resize, double-click to fit. Assistive technology sets its value.</summary>
public sealed partial class ColumnGrip : Grid
{
    private readonly ListColumnId column;
    private (double X, double Width)? drag;

    public event Action<double>? Resizing;
    public event Action<double>? Resized;
    public event Action? Fit;

    /// <summary>The column's width as it is now.</summary>
    public double Width_ { get; set; }

    public ColumnGrip(ListColumnId column)
    {
        this.column = column;
        Width = 9;
        HorizontalAlignment = HorizontalAlignment.Right;
        Margin = new Thickness(0, 0, -ColumnsPanel.Gap, 0);
        Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        Children.Add(new Microsoft.UI.Xaml.Shapes.Rectangle
        {
            Width = 1, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 4, 0, 4),
            Fill = (Brush)Application.Current.Resources["DividerStrokeColorDefaultBrush"],
        });
        ProtectedCursor = InputSystemCursor.Create(InputSystemCursorShape.SizeWestEast);
        AutomationProperties.SetAutomationId(this, "column-grip:" + column.Key());
        AutomationProperties.SetName(this, column.Title() + " column width");
        PointerPressed += (_, args) =>
        {
            var point = args.GetCurrentPoint(null);
            if (!point.Properties.IsLeftButtonPressed || !CapturePointer(args.Pointer)) return;
            drag = (point.Position.X, Width_);
            args.Handled = true;
        };
        PointerMoved += (_, args) =>
        {
            if (drag is { } from) Resizing?.Invoke(from.Width + args.GetCurrentPoint(null).Position.X - from.X);
        };
        PointerReleased += (_, args) =>
        {
            ReleasePointerCapture(args.Pointer);
            End();
        };
        PointerCaptureLost += (_, _) => End();
        DoubleTapped += (_, args) =>
        {
            args.Handled = true;
            Fit?.Invoke();
        };
    }

    private void End()
    {
        if (drag is not { } from) return;
        drag = null;
        if (Width_ != from.Width) Resized?.Invoke(Width_);
    }

    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

    private sealed partial class Peer(ColumnGrip grip) : FrameworkElementAutomationPeer(grip), IRangeValueProvider
    {
        protected override object GetPatternCore(PatternInterface patternInterface) =>
            patternInterface == PatternInterface.RangeValue ? this : base.GetPatternCore(patternInterface);

        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Thumb;
        protected override bool IsControlElementCore() => true;

        public double Value => grip.Width_;
        public double Minimum => grip.column.MinWidth();
        public double Maximum => ListColumns.MaxWidth;
        public double SmallChange => 1;
        public double LargeChange => 10;
        public bool IsReadOnly => false;
        public void SetValue(double value) => grip.Resized?.Invoke(value);
    }
}
