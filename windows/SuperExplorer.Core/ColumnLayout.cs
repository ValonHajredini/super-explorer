using System.Text.Json;

namespace SuperExplorer.Core;

/// <summary>
/// The pure rules of the column view (w_38, the Mac's V2): which folders the columns show, what each column has selected and which
/// pane state a set of columns stands for. The UI only draws a plan and reports the plan it shows; every decision is made here.
/// </summary>
public static class ColumnLayout
{
    /// <summary>
    /// The folder the first column shows. The root a pane already has stays while <paramref name="path"/> is that folder or lies below
    /// it; anything else (a sidebar click, Back past the root, Up from the first column) starts over from <paramref name="path"/>.
    /// </summary>
    public static string Root(string? current, string path)
    {
        var target = PathUtil.Normalize(path);
        if (string.IsNullOrEmpty(current)) return target;
        var root = PathUtil.Normalize(current);
        return PathUtil.Same(target, root) || PathUtil.IsInside(target, root) ? root : target;
    }

    /// <summary>
    /// The folders of the columns, left to right: <paramref name="root"/>, then every folder on the way down to
    /// <paramref name="path"/>. A path outside the root gives just <c>[path]</c> (the caller starts over from it).
    /// </summary>
    public static IReadOnlyList<string> Folders(string root, string path)
    {
        var r = PathUtil.Normalize(root);
        var p = PathUtil.Normalize(path);
        if (!(PathUtil.Same(p, r) || PathUtil.IsInside(p, r))) return [p];
        var folders = new List<string> { r };
        var current = r;
        foreach (var part in PathUtil.Components(p).Skip(PathUtil.Components(r).Count))
            folders.Add(current = PathUtil.Combine(current, part));
        return folders;
    }
}

/// <summary>What a column browser shows: one entry per column, each with the folder it lists and the items selected in it.</summary>
public sealed record ColumnPlan(IReadOnlyList<ColumnPlan.Column> Columns)
{
    public sealed record Column
    {
        public Column(string folder, IEnumerable<string>? selected = null)
        {
            Folder = PathUtil.Normalize(folder);
            Selected = (selected ?? []).Select(PathUtil.Normalize).ToList();
        }

        public string Folder { get; }
        public IReadOnlyList<string> Selected { get; }
    }

    /// <summary>
    /// The plan for a pane: the chain of folders from the root to the pane's folder, each selecting the next folder on the way; the
    /// last column selects what the pane selects. One selected folder is shown (its contents are one more column, with nothing
    /// selected); one selected file is shown by the preview, which is not a column.
    /// </summary>
    public static ColumnPlan Make(string root, string path, IReadOnlyList<string> selection, bool selectionIsFolder)
    {
        var chain = ColumnLayout.Folders(root, path);
        var columns = chain.Select((folder, i) => new Column(folder, i + 1 < chain.Count ? [chain[i + 1]] : selection)).ToList();
        if (selection.Count == 1 && selectionIsFolder) columns.Add(new Column(selection[0]));
        return new ColumnPlan(columns);
    }

    /// <summary>
    /// The pane state this plan stands for: the folder of the deepest column that has a selection, with that selection. Nothing
    /// selected anywhere is the last column's folder.
    /// </summary>
    public (string Path, IReadOnlyList<string> Selection) PaneTarget
    {
        get
        {
            var deepest = Columns.LastOrDefault(c => c.Selected.Count > 0);
            if (deepest != null) return (deepest.Folder, deepest.Selected);
            return (Columns.Count > 0 ? Columns[^1].Folder : "", []);
        }
    }

    /// <summary>Same folders, same selections (the order of the selected items does not matter).</summary>
    public bool Matches(ColumnPlan other) =>
        Columns.Count == other.Columns.Count
        && Columns.Zip(other.Columns).All(p => PathUtil.Same(p.First.Folder, p.Second.Folder)
            && p.First.Selected.ToHashSet(PathUtil.Comparer).SetEquals(p.Second.Selected));

    /// <summary>How many leading columns list the same folder as <paramref name="other"/>'s (they can stay as they are).</summary>
    public int CommonPrefix(ColumnPlan other)
    {
        var n = 0;
        while (n < Columns.Count && n < other.Columns.Count && PathUtil.Same(Columns[n].Folder, other.Columns[n].Folder)) n++;
        return n;
    }
}

/// <summary>Column widths by depth (the Explorer-like one width per level, not per folder). Remembered in <c>settings\column-view.json</c>.</summary>
public sealed record ColumnWidths
{
    public const double Standard = 220, Minimum = 120, Maximum = 600;

    public ColumnWidths(IEnumerable<double>? widths = null) => Widths = (widths ?? []).Select(Clamp).ToList();

    /// <summary>One width per depth the user has seen.</summary>
    public IReadOnlyList<double> Widths { get; init; }

    public static double Clamp(double width) => Math.Min(Maximum, Math.Max(Minimum, double.IsFinite(width) ? width : Standard));

    /// <summary>The width of the column at depth 0, 1, 2…; a depth nobody has resized uses the last width known.</summary>
    public double WidthAt(int depth)
    {
        if (depth < 0) return Standard;
        if (depth < Widths.Count) return Widths[depth];
        return Widths.Count > 0 ? Widths[^1] : Standard;
    }

    /// <summary>
    /// Remembers what the browser shows now: its columns' widths, in order. Depths deeper than the browser has keep their old width
    /// (the user resized them in an earlier, deeper visit).
    /// </summary>
    public ColumnWidths Record(IReadOnlyList<double> shown)
    {
        var next = Widths.ToList();
        for (var depth = 0; depth < shown.Count; depth++)
        {
            if (depth < next.Count) next[depth] = Clamp(shown[depth]);
            else next.Add(Clamp(shown[depth]));
        }
        return new ColumnWidths(next);
    }

    public string ToJson() => JsonSerializer.Serialize(new Stored(Widths.ToList()));

    public static ColumnWidths FromJson(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return new ColumnWidths();
        try { return new ColumnWidths(JsonSerializer.Deserialize<Stored>(json)?.Widths ?? []); }
        catch (JsonException) { return new ColumnWidths(); }
    }

    private sealed record Stored(List<double> Widths);

    public bool Equals(ColumnWidths? other) => other != null && Widths.SequenceEqual(other.Widths);
    public override int GetHashCode() => Widths.Count;
}
