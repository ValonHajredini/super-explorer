namespace SuperExplorer.Core;

/// <summary>
/// The columns the details list can show — the ones a Windows listing can fill. Folder is a search result's: where the hit lives (never
/// on in a folder's own list, and not a line of the header menu). (The Mac list also has Date Last Opened, Date
/// Added and Tags; Windows gives no "added" date, and tags are w_40.)
/// </summary>
public enum ListColumnId { Name, Date, Created, Kind, Size, Folder, Match, Tags }

public static class ListColumns
{
    /// <summary>The order the columns stand in until the user moves them.</summary>
    public static readonly IReadOnlyList<ListColumnId> All =
        [ListColumnId.Name, ListColumnId.Date, ListColumnId.Created, ListColumnId.Kind, ListColumnId.Size, ListColumnId.Folder, ListColumnId.Match, ListColumnId.Tags];

    /// <summary>
    /// The lines of the header's right-click menu and of View ▸ Columns, in Explorer's order. Name is not in it: it cannot be
    /// hidden, so it gets no line.
    /// </summary>
    public static readonly IReadOnlyList<ListColumnId> HeaderMenu =
        [ListColumnId.Date, ListColumnId.Kind, ListColumnId.Size, ListColumnId.Created, ListColumnId.Tags];

    /// <summary>Shown the first time anyone opens a folder: Explorer's four.</summary>
    public static readonly IReadOnlySet<ListColumnId> DefaultVisible =
        new HashSet<ListColumnId> { ListColumnId.Name, ListColumnId.Date, ListColumnId.Kind, ListColumnId.Size };

    /// <summary>The name used in automation ids, command ids and the settings file (the Mac's identifiers).</summary>
    public static string Key(this ListColumnId column) => column switch
    {
        ListColumnId.Name => "name",
        ListColumnId.Date => "date",
        ListColumnId.Created => "created",
        ListColumnId.Kind => "kind",
        ListColumnId.Folder => "folder",
        ListColumnId.Match => "match",
        ListColumnId.Tags => "tags",
        _ => "size",
    };

    public static ListColumnId? FromKey(string key) => All.Cast<ListColumnId?>().FirstOrDefault(c => c!.Value.Key() == key);

    /// <summary>Explorer's own wording.</summary>
    public static string Title(this ListColumnId column) => column switch
    {
        ListColumnId.Name => "Name",
        ListColumnId.Date => "Date modified",
        ListColumnId.Created => "Date created",
        ListColumnId.Kind => "Type",
        ListColumnId.Folder => "Folder",
        ListColumnId.Match => "Found text",
        ListColumnId.Tags => "Tags",
        _ => "Size",
    };

    /// <summary>What clicking the header sorts by.</summary>
    public static SortKey SortKey(this ListColumnId column) => column switch
    {
        ListColumnId.Name => Core.SortKey.Name,
        ListColumnId.Date => Core.SortKey.DateModified,
        ListColumnId.Created => Core.SortKey.DateCreated,
        ListColumnId.Kind => Core.SortKey.Kind,
        ListColumnId.Folder => Core.SortKey.Folder,
        ListColumnId.Match => Core.SortKey.Name, // not sortable: see CanSort
        ListColumnId.Tags => Core.SortKey.Name, // not sortable either (as on the Mac)
        _ => Core.SortKey.Size,
    };

    /// <summary>Folder and Found text are a search's: where the hit lives and what it says (never on in a folder's own list, not a line of the header menu).</summary>
    public static bool IsSearchOnly(this ListColumnId column) => column is ListColumnId.Folder or ListColumnId.Match;

    /// <summary>A click on the header sorts, except on the snippet (there is nothing to order a sentence by).</summary>
    public static bool CanSort(this ListColumnId column) => column is not (ListColumnId.Match or ListColumnId.Tags);

    /// <summary>Numbers read best against the right edge.</summary>
    public static bool IsRightAligned(this ListColumnId column) => column == ListColumnId.Size;
    /// <summary>The name is the one column that is always there.</summary>
    public static bool CanHide(this ListColumnId column) => column != ListColumnId.Name;

    public static double DefaultWidth(this ListColumnId column) => column switch
    {
        ListColumnId.Name => 320,
        ListColumnId.Date or ListColumnId.Created => 170,
        ListColumnId.Kind => 150,
        ListColumnId.Folder => 240,
        ListColumnId.Match => 360,
        ListColumnId.Tags => 160,
        _ => 90,
    };

    public static double MinWidth(this ListColumnId column) => column switch
    {
        ListColumnId.Name => 160,
        ListColumnId.Date or ListColumnId.Created => 90,
        ListColumnId.Kind => 80,
        ListColumnId.Folder => 100,
        ListColumnId.Match => 120,
        ListColumnId.Tags => 80,
        _ => 60,
    };

    public const double MaxWidth = 4000;
}

/// <summary>
/// Which columns a list shows, in which order and how wide. An immutable value so the rules — the name stays first and visible, an
/// unknown column in a settings file is dropped, a new column shows up at the end — are unit-tested.
/// </summary>
public sealed class ListColumnLayout : IEquatable<ListColumnLayout>
{
    public static readonly ListColumnLayout Default = new();

    private readonly List<ListColumnId> order;
    private readonly HashSet<ListColumnId> hidden;
    private readonly Dictionary<ListColumnId, double> widths = [];

    public ListColumnLayout(
        IEnumerable<ListColumnId>? order = null, IEnumerable<ListColumnId>? hidden = null,
        IReadOnlyDictionary<ListColumnId, double>? widths = null)
    {
        var saved = order?.ToList(); // enumerated once: a caller may pass a lazy sequence
        // the name first, every column exactly once, the name never hidden, no width below a column's minimum
        this.order = ((IEnumerable<ListColumnId>?)saved ?? ListColumns.All).Concat(ListColumns.All).Distinct().Where(c => c != ListColumnId.Name)
            .Prepend(ListColumnId.Name).ToList();
        this.hidden = [.. hidden ?? ListColumns.All.Where(c => !ListColumns.DefaultVisible.Contains(c))];
        // a column a saved order does not know yet (added since) starts hidden, as it does for someone who never chose
        if (saved != null && hidden != null)
        {
            var known = saved.ToHashSet();
            foreach (var added in ListColumns.All.Where(c => !known.Contains(c) && !ListColumns.DefaultVisible.Contains(c))) this.hidden.Add(added);
        }
        this.hidden.Remove(ListColumnId.Name);
        foreach (var (column, width) in widths ?? new Dictionary<ListColumnId, double>())
            if (double.IsFinite(width)) this.widths[column] = Math.Clamp(width, column.MinWidth(), ListColumns.MaxWidth);
    }

    /// <summary>Every column, in display order (hidden ones keep their place, so showing one again puts it back).</summary>
    public IReadOnlyList<ListColumnId> Order => order;
    public IReadOnlyCollection<ListColumnId> Hidden => hidden;
    /// <summary>The widths somebody set; the others are the columns' defaults.</summary>
    public IReadOnlyDictionary<ListColumnId, double> Widths => widths;

    public bool IsVisible(ListColumnId column) => !hidden.Contains(column);
    public IReadOnlyList<ListColumnId> Visible => order.Where(IsVisible).ToList();
    public double Width(ListColumnId column) => widths.TryGetValue(column, out var width) ? width : column.DefaultWidth();
    public double TotalWidth => Visible.Sum(Width);

    /// <summary>Show or hide a column; the name cannot be hidden.</summary>
    public ListColumnLayout WithVisible(bool visible, ListColumnId column)
    {
        if (!column.CanHide()) return this;
        return new ListColumnLayout(order, visible ? hidden.Where(c => c != column) : hidden.Append(column), widths);
    }

    public ListColumnLayout WithWidth(double width, ListColumnId column)
    {
        var next = new Dictionary<ListColumnId, double>(widths) { [column] = Math.Round(width) };
        return new ListColumnLayout(order, hidden, next);
    }

    /// <summary>
    /// Put a visible column at position <paramref name="index"/> of the VISIBLE columns — what a drag in the header does. Hidden
    /// columns keep their slot between the visible ones; the name neither moves nor lets anything in front of it.
    /// </summary>
    public ListColumnLayout MovedVisible(ListColumnId column, int index)
    {
        var visible = Visible.ToList();
        if (column == ListColumnId.Name || !visible.Remove(column)) return this;
        visible.Insert(Math.Clamp(index, 1, visible.Count), column);
        var next = new Queue<ListColumnId>(visible);
        return new ListColumnLayout(order.Select(c => hidden.Contains(c) ? c : next.Dequeue()), hidden, widths);
    }

    /// <summary>
    /// The same columns in the same order at the same widths — a width nobody set and the column's default width are the same width.
    /// </summary>
    public bool Equals(ListColumnLayout? other) =>
        other != null && order.SequenceEqual(other.order) && hidden.SetEquals(other.hidden) && ListColumns.All.All(c => Width(c) == other.Width(c));

    public override bool Equals(object? obj) => Equals(obj as ListColumnLayout);
    public override int GetHashCode() => HashCode.Combine(order.Count, hidden.Count, TotalWidth);
}
