namespace SuperExplorer.Core;

/// <summary>Rows <see cref="First"/>…<see cref="Last"/>, both included.</summary>
public readonly record struct RowRange(int First, int Last)
{
    public int Length => Last - First + 1;
}

/// <summary>
/// A set of row indices kept as sorted, separate ranges (Foundation's <c>IndexSet</c>): Ctrl+A in a folder of 100,000 files is one
/// range, not 100,000 numbers. Immutable.
/// </summary>
public sealed class IndexRanges
{
    public static readonly IndexRanges Empty = new([]);

    private readonly RowRange[] ranges;

    private IndexRanges(RowRange[] ranges) => this.ranges = ranges;

    public IReadOnlyList<RowRange> Ranges => ranges;
    public bool IsEmpty => ranges.Length == 0;
    public int Count => ranges.Sum(r => r.Length);

    /// <summary>Any ranges in any order, overlapping or touching; empty ones (Last before First) are left out.</summary>
    public static IndexRanges Of(IEnumerable<RowRange> ranges)
    {
        var merged = new List<RowRange>();
        foreach (var range in ranges.Where(r => r.Last >= r.First).OrderBy(r => r.First))
        {
            if (merged.Count > 0 && range.First <= merged[^1].Last + 1)
                merged[^1] = new RowRange(merged[^1].First, Math.Max(merged[^1].Last, range.Last));
            else merged.Add(range);
        }
        return merged.Count == 0 ? Empty : new IndexRanges([.. merged]);
    }

    public static IndexRanges Rows(params int[] rows) => Of(rows.Select(r => new RowRange(r, r)));
    public static IndexRanges Span(int first, int last) => Of([new RowRange(first, last)]);

    public bool Contains(int row)
    {
        int low = 0, high = ranges.Length - 1;
        while (low <= high)
        {
            var middle = (low + high) / 2;
            if (row < ranges[middle].First) high = middle - 1;
            else if (row > ranges[middle].Last) low = middle + 1;
            else return true;
        }
        return false;
    }

    public IEnumerable<int> Indices()
    {
        foreach (var range in ranges)
            for (var row = range.First; row <= range.Last; row++) yield return row;
    }

    /// <summary>The same rows after one was put in at <paramref name="at"/> (the new row is not in the set).</summary>
    public IndexRanges RowInserted(int at)
    {
        if (IsEmpty || ranges[^1].Last < at) return this;
        var moved = new List<RowRange>(ranges.Length + 1);
        foreach (var range in ranges)
        {
            if (range.Last < at) moved.Add(range);
            else if (range.First >= at) moved.Add(new RowRange(range.First + 1, range.Last + 1));
            else
            {
                moved.Add(new RowRange(range.First, at - 1));
                moved.Add(new RowRange(at + 1, range.Last + 1));
            }
        }
        return Of(moved);
    }

    /// <summary>The same rows after the one at <paramref name="at"/> was taken out.</summary>
    public IndexRanges RowRemoved(int at)
    {
        if (IsEmpty || ranges[^1].Last < at) return this;
        return Of(ranges.Select(r => r.Last < at ? r : new RowRange(r.First > at ? r.First - 1 : r.First, r.Last - 1)));
    }

    public IndexRanges Union(IndexRanges other) => Of(ranges.Concat(other.ranges));

    /// <summary>The rows of this set that <paramref name="other"/> does not have.</summary>
    public IndexRanges Except(IndexRanges other)
    {
        var left = new List<RowRange>();
        var j = 0;
        foreach (var range in ranges)
        {
            var first = range.First;
            while (j < other.ranges.Length && other.ranges[j].Last < first) j++;
            for (var k = j; k < other.ranges.Length && other.ranges[k].First <= range.Last; k++)
            {
                if (other.ranges[k].First > first) left.Add(new RowRange(first, other.ranges[k].First - 1));
                first = Math.Max(first, other.ranges[k].Last + 1);
            }
            if (first <= range.Last) left.Add(new RowRange(first, range.Last));
        }
        return Of(left);
    }

    /// <summary>The rows in exactly one of the two.</summary>
    public IndexRanges SymmetricExcept(IndexRanges other) => Except(other).Union(other.Except(this));

    public bool SameAs(IndexRanges other) => ranges.AsSpan().SequenceEqual(other.ranges);
    public override string ToString() => string.Join(",", ranges.Select(r => r.First == r.Last ? $"{r.First}" : $"{r.First}-{r.Last}"));
}
