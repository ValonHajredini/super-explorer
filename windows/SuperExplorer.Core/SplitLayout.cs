namespace SuperExplorer.Core;

// Split panes (the Mac's SplitLayout.swift): a tab shows one, two or four panes. The rules are here, pure and unit-tested: which
// panes a layout change keeps, what a new pane copies, who is active after a close, which pane lies where, and the maths of the
// dividers. The app only draws what these say.

public enum TabLayout { Single, Right, Down, Quad }

public static class TabLayouts
{
    public static readonly IReadOnlyList<TabLayout> All = [TabLayout.Single, TabLayout.Right, TabLayout.Down, TabLayout.Quad];

    /// <summary>How many panes the layout shows (a grid may hold three while one of its four was closed).</summary>
    public static int PaneCount(this TabLayout layout) => layout switch
    {
        TabLayout.Single => 1,
        TabLayout.Right or TabLayout.Down => 2,
        _ => 4,
    };

    /// <summary>
    /// The layout a tab with <paramref name="count"/> panes can have: <paramref name="preferred"/> when it fits. A saved tab whose
    /// layout and panes disagree comes back as one that makes sense — never a grid with one pane or a split with four.
    /// </summary>
    public static TabLayout Fitting(int count, TabLayout preferred) => count switch
    {
        <= 1 => TabLayout.Single,
        2 => preferred == TabLayout.Down ? TabLayout.Down : TabLayout.Right,
        _ => TabLayout.Quad,
    };

    /// <summary>The name the session keeps.</summary>
    public static string Name(this TabLayout layout) => layout.ToString().ToLowerInvariant();

    /// <summary>A saved name; anything unknown is <see cref="TabLayout.Single"/> (the panes then decide).</summary>
    public static TabLayout Parse(string? name) =>
        All.FirstOrDefault(l => string.Equals(l.Name(), name, StringComparison.OrdinalIgnoreCase));
}

/// <summary>
/// Where the dividers sit: the share (0…1) of the first column and of the first row. In a grid the column divider is one line
/// through both rows, so one share serves both. A share outside the open range, or not a number, is the middle.
/// </summary>
public readonly record struct SplitSizes
{
    public double Col { get; }
    public double Row { get; }

    public static readonly SplitSizes Equal = new(0.5, 0.5);

    public SplitSizes(double col = 0.5, double row = 0.5)
    {
        Col = Sane(col);
        Row = Sane(row);
    }

    private static double Sane(double share) => double.IsFinite(share) && share > 0 && share < 1 ? share : 0.5;
}

/// <summary>
/// The grid a layout makes of a tab's panes: rows of pane ids, each row left to right. A split right is one row of two, a split down
/// two rows of one, a grid two rows of two — or, with three panes, two on top and one spanning the bottom.
/// </summary>
public sealed class SplitShape
{
    public IReadOnlyList<IReadOnlyList<PaneId>> Rows { get; }

    public SplitShape(TabLayout layout, IEnumerable<PaneId> panes)
    {
        var all = panes.Take(4).ToList();
        Rows = (layout, all.Count) switch
        {
            (_, 0) => [],
            (_, 1) => [all],
            (TabLayout.Down, _) => all.Take(2).Select(p => (IReadOnlyList<PaneId>)[p]).ToList(),
            (TabLayout.Quad, 3) => [[all[0], all[1]], [all[2]]],
            (TabLayout.Quad, 4) => [[all[0], all[1]], [all[2], all[3]]],
            _ => [all.Take(2).ToList()], // right; a grid or a single that holds two panes is a split right
        };
    }

    /// <summary>Every pane in reading order (row by row), which is also their numbers 1…4.</summary>
    public IReadOnlyList<PaneId> Ids => Rows.SelectMany(r => r).ToList();
    public int RowCount => Rows.Count;
    public int ColumnCount => Rows.Count == 0 ? 0 : Rows.Max(r => r.Count);
    /// <summary>A vertical divider: some row holds two panes side by side.</summary>
    public bool HasColumnDivider => ColumnCount > 1;
    /// <summary>A horizontal divider: the panes are stacked.</summary>
    public bool HasRowDivider => RowCount > 1;

    /// <summary>The pane after <paramref name="id"/> in reading order, wrapping round; null with one pane or an unknown id.</summary>
    public PaneId? Next(PaneId id) => Step(id, 1);
    public PaneId? Previous(PaneId id) => Step(id, -1);

    private PaneId? Step(PaneId id, int delta)
    {
        var all = Ids;
        var at = all.ToList().IndexOf(id);
        return all.Count > 1 && at >= 0 ? all[(at + delta + all.Count) % all.Count] : null;
    }
}

/// <summary>What a layout change or a close did to the panes: the ones that came (a new pane needs its listing) and the ones that went.</summary>
public sealed record PaneChange(IReadOnlyList<PaneId> Added, IReadOnlyList<PaneId> Removed)
{
    public static readonly PaneChange None = new([], []);
    public bool IsEmpty => Added.Count == 0 && Removed.Count == 0;
}

public sealed partial class TabState
{
    public SplitShape Shape => new(Layout, panes.Select(p => p.Id));

    /// <summary>
    /// The panes a layout with <paramref name="target"/> panes keeps when a tab shrinks: the active pane plus the earliest others,
    /// in their original order.
    /// </summary>
    public static IReadOnlyList<PaneId> KeptPanes(IReadOnlyList<PaneId> ids, PaneId active, int target)
    {
        var keep = new HashSet<PaneId> { active };
        foreach (var id in ids)
            if (keep.Count < target) keep.Add(id);
        return ids.Where(keep.Contains).ToList();
    }

    /// <summary>
    /// Switch to <paramref name="wanted"/>. More panes are needed: each new one is a copy of the ACTIVE pane (its folder, view, sort and
    /// hidden flag; no history, no selection), after the others. Fewer: the active pane stays, plus the earliest others. The active
    /// pane never changes.
    /// </summary>
    public PaneChange SetLayout(TabLayout wanted)
    {
        var target = wanted.PaneCount();
        var added = new List<PaneId>();
        var removed = new List<PaneId>();
        if (panes.Count > target)
        {
            var keep = KeptPanes(panes.Select(p => p.Id).ToList(), ActivePaneId, target).ToHashSet();
            removed.AddRange(panes.Select(p => p.Id).Where(id => !keep.Contains(id)));
            panes.RemoveAll(p => !keep.Contains(p.Id));
        }
        else if (panes.Count < target)
        {
            // a new pane is a file pane: a copy of the active one, or of the one beside the terminal
            var model = ActivePane.ListsFolder ? ActivePane
                : panes.FirstOrDefault(p => p.Id == FilePaneNear(ActivePaneId))
                    ?? new PaneState(ActivePane.Path, PaneViewModes.List, ActivePane.Sort, ActivePane.ShowHidden);
            while (panes.Count < target)
            {
                var pane = new PaneState(model.Path, model.ViewMode, model.Sort, model.ShowHidden);
                panes.Add(pane);
                added.Add(pane.Id);
            }
        }
        Layout = wanted;
        return added.Count == 0 && removed.Count == 0 ? PaneChange.None : new PaneChange(added, removed);
    }

    /// <summary>
    /// Close a pane (never the last one). Two become single; a grid of four keeps its grid with three panes; a grid of three becomes a
    /// split right when the pane that spanned the bottom went, else a split down. A closed active pane hands over to the one before it
    /// in reading order (the first, when it was the first). Null = nothing closed.
    /// </summary>
    public PaneChange? ClosePane(PaneId id)
    {
        var index = panes.FindIndex(p => p.Id == id);
        if (panes.Count <= 1 || index < 0) return null;
        panes.RemoveAt(index);
        if (panes.Count == 1) Layout = TabLayout.Single;
        else if (panes.Count == 2 && Layout == TabLayout.Quad) Layout = index == 2 ? TabLayout.Right : TabLayout.Down;
        if (ActivePaneId == id) ActivePaneId = panes[Math.Max(0, index - 1)].Id;
        return new PaneChange([], [id]);
    }

    /// <summary>Make a pane active (only one this tab has).</summary>
    public void Activate(PaneId id)
    {
        if (panes.Any(p => p.Id == id)) ActivePaneId = id;
    }
}

public sealed partial class BrowserState
{
    /// <summary>The active tab's layout (a window tab of the app holds one tab).</summary>
    public PaneChange SetLayout(TabLayout layout) => ActiveTab.SetLayout(layout);

    public PaneChange? ClosePane(PaneId id) => TabContaining(id)?.ClosePane(id);

    public void SetSplitSizes(SplitSizes sizes) => ActiveTab.Split = sizes;
}

public static class SplitMetrics
{
    /// <summary>A pane never gets narrower / lower than this: a list needs its Name column.</summary>
    public const double MinPaneWidth = 240;
    public const double MinPaneHeight = 160;

    /// <summary>The area a layout needs at the least (the window's minimum grows with it): every column / row at its minimum plus the dividers.</summary>
    public static (double Width, double Height) MinimumSize(SplitShape shape, double dividerThickness)
    {
        double columns = Math.Max(1, shape.ColumnCount), rows = Math.Max(1, shape.RowCount);
        return (columns * MinPaneWidth + (columns - 1) * dividerThickness, rows * MinPaneHeight + (rows - 1) * dividerThickness);
    }
}

/// <summary>The share of the first of two panes, as a divider drag, a key or a window resize moves it.</summary>
public static class SplitRatio
{
    /// <summary>One arrow key on a divider moves it by 2 % of the space.</summary>
    public const double KeyStep = 0.02;
    private const double Places = 10_000;

    public enum Step { Less, More, Smallest, Largest }

    /// <summary>
    /// The shares the first of two panes may have so that both keep at least <paramref name="min"/> of <paramref name="available"/>.
    /// Shares keep four decimals; the bounds round inwards so that stays true. Too little room for two minimum panes: the middle.
    /// </summary>
    public static (double Lo, double Hi) Bounds(double available, double min)
    {
        if (!(available > 2 * min)) return (0.5, 0.5);
        return (Math.Ceiling(min / available * Places) / Places, Math.Floor((1 - min / available) * Places) / Places);
    }

    public static double Clamp(double ratio, double available, double min)
    {
        var (lo, hi) = Bounds(available, min);
        return Math.Min(hi, Math.Max(lo, Math.Round(ratio * Places, MidpointRounding.AwayFromZero) / Places));
    }

    /// <summary>The share after dragging a divider <paramref name="deltaPx"/> from where it was when the drag began.</summary>
    public static double Dragged(double start, double deltaPx, double available, double min) =>
        available > 0 ? Clamp(start + deltaPx / available, available, min) : start;

    /// <summary>The share after a key on a divider (an arrow = 2 %, Home / End = the smallest / largest the minimums allow).</summary>
    public static double Stepped(double current, Step step, double available, double min)
    {
        var (lo, hi) = Bounds(available, min);
        return step switch
        {
            Step.Less => Clamp(current - KeyStep, available, min),
            Step.More => Clamp(current + KeyStep, available, min),
            Step.Smallest => lo,
            _ => hi,
        };
    }

    /// <summary>The share as a whole percent (what the accessibility value says).</summary>
    public static int Percent(double ratio) => (int)Math.Round(ratio * 100, MidpointRounding.AwayFromZero);
}
