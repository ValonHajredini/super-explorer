namespace SuperExplorer.Core;

/// <summary>A rectangle of the grid's content coordinates (device-independent pixels, origin at the top left).</summary>
public readonly record struct GridRect(double X, double Y, double Width, double Height)
{
    public double Right => X + Width;
    public double Bottom => Y + Height;

    public static GridRect Between(double fromX, double fromY, double toX, double toY) =>
        new(Math.Min(fromX, toX), Math.Min(fromY, toY), Math.Abs(toX - fromX), Math.Abs(toY - fromY));

    public bool Intersects(GridRect other) => X < other.Right && other.X < Right && Y < other.Bottom && other.Y < Bottom;
}

/// <summary>
/// The numbers of the icon view's grid that follow from the icon size (the status bar's slider): the Mac's
/// <c>IconGridMetrics</c>. One place for them, so what is laid out, what a rectangle selects and what thumbnails are asked for agree.
/// </summary>
public readonly record struct IconGridMetrics
{
    public const double MinIconSize = 32;
    public const double MaxIconSize = 256;
    public const double DefaultIconSize = 64;

    /// <summary>The space between two tiles, as in Explorer. A cell is a tile with half of it on every side.</summary>
    public const double Gap = 12;
    /// <summary>Room around an icon inside its tile, and between the icon and the name.</summary>
    public const double VerticalPadding = 4;
    public const double IconToTextGap = 4;
    /// <summary>A cell is never narrower than a name needs, so a small icon still gets a readable two-line label.</summary>
    public const double MinimumCellWidth = MinimumTileWidth + Gap;
    public const double MinimumTileWidth = 88;
    public const double SideMargin = 8;
    /// <summary>One line of the label (12 px Segoe UI).</summary>
    public const double LineHeight = 16;
    /// <summary>Two lines of the name and the line under it.</summary>
    public const double TextHeight = 3 * LineHeight;

    public double IconSize { get; }

    public IconGridMetrics(double iconSize) => IconSize = Clamp(iconSize);

    public static double Clamp(double iconSize) =>
        double.IsFinite(iconSize) ? Math.Clamp(Math.Round(iconSize), MinIconSize, MaxIconSize) : DefaultIconSize;

    /// <summary>The tile is what is highlighted: the icon with a margin, never narrower than <see cref="MinimumTileWidth"/>.</summary>
    public double TileWidth => Math.Max(IconSize + 2 * SideMargin, MinimumTileWidth);
    public double TileHeight => VerticalPadding + IconSize + IconToTextGap + TextHeight + VerticalPadding;
    /// <summary>The distance from one tile to the next: the tile and the gap.</summary>
    public double CellWidth => TileWidth + Gap;
    public double CellHeight => TileHeight + Gap;
    /// <summary>The width the name wraps at.</summary>
    public double LabelWidth => TileWidth - 8;

    /// <summary>How many cells fit side by side (at least one).</summary>
    public int Columns(double width) => Math.Max(1, (int)Math.Floor(width / CellWidth));

    /// <summary>The icon's box, centred at the top of the cell.</summary>
    public GridRect IconRect(GridRect cell) =>
        new(cell.X + Math.Round((cell.Width - IconSize) / 2), cell.Y + Gap / 2 + VerticalPadding, IconSize, IconSize);

    /// <summary>Where the name is written: under the icon, two lines high, as wide as the label.</summary>
    public GridRect NameRect(GridRect cell) =>
        new(cell.X + Math.Round((cell.Width - LabelWidth) / 2), cell.Y + Gap / 2 + VerticalPadding + IconSize + IconToTextGap,
            LabelWidth, 2 * LineHeight);

    /// <summary>Does a selection rectangle touch the file in this cell (its icon or its name, not merely the margins)?</summary>
    public bool Touches(GridRect band, GridRect cell)
    {
        // a rectangle dragged straight along a row has no height: it is still a line that crosses things
        var line = band with { Width = Math.Max(band.Width, 1), Height = Math.Max(band.Height, 1) };
        return line.Intersects(IconRect(cell)) || line.Intersects(NameRect(cell));
    }

    /// <summary>
    /// The items a rectangle touches in a grid of <paramref name="count"/> cells laid out <paramref name="columns"/> to a row, the
    /// first cell at (<paramref name="left"/>, <paramref name="top"/>). Only the cells the rectangle overlaps are looked at, so it
    /// costs the same at the end of a folder of 100,000 as at its start.
    /// </summary>
    public IndexRanges Hits(GridRect band, int count, int columns, double left = 0, double top = 0)
    {
        if (count <= 0) return IndexRanges.Empty;
        columns = Math.Max(1, columns);
        var rows = (count + columns - 1) / columns;
        var firstRow = Math.Max(0, (int)Math.Floor((band.Y - top) / CellHeight));
        var lastRow = Math.Min(rows - 1, (int)Math.Floor((band.Bottom - top) / CellHeight));
        var firstColumn = Math.Max(0, (int)Math.Floor((band.X - left) / CellWidth));
        var lastColumn = Math.Min(columns - 1, (int)Math.Floor((band.Right - left) / CellWidth));
        var hits = new List<RowRange>();
        for (var row = firstRow; row <= lastRow; row++)
        {
            var from = -1;
            for (var column = firstColumn; column <= lastColumn + 1; column++)
            {
                var index = row * columns + column;
                var hit = column <= lastColumn && index < count
                    && Touches(band, new GridRect(left + column * CellWidth, top + row * CellHeight, CellWidth, CellHeight));
                if (hit && from < 0) from = index;
                else if (!hit && from >= 0)
                {
                    hits.Add(new RowRange(from, index - 1));
                    from = -1;
                }
            }
        }
        return IndexRanges.Of(hits);
    }
}

public enum GridDirection { Left, Right, Up, Down }

/// <summary>How the arrow keys move through the grid (the Mac's <c>GridSelection</c>).</summary>
public static class GridSelection
{
    /// <summary>
    /// Where an arrow moves from <paramref name="index"/> among <paramref name="count"/> tiles, <paramref name="columns"/> to a row, in
    /// reading order. Stays put at an edge; Down from a row above a shorter last row lands on the last tile.
    /// </summary>
    public static int Move(int index, GridDirection direction, int count, int columns)
    {
        if (count <= 0) return 0;
        columns = Math.Max(1, columns);
        var i = Math.Clamp(index, 0, count - 1);
        switch (direction)
        {
            case GridDirection.Left: return Math.Max(0, i - 1);
            case GridDirection.Right: return Math.Min(count - 1, i + 1);
            case GridDirection.Up: return i - columns >= 0 ? i - columns : i;
            default:
                if (i + columns < count) return i + columns;
                return i / columns < (count - 1) / columns ? count - 1 : i;
        }
    }
}
