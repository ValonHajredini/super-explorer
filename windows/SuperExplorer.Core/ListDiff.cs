namespace SuperExplorer.Core;

/// <summary>
/// What changed between two listings of the same list, as the row updates a list can apply one by one instead of starting over —
/// starting over loses the scroll position and the selection, which is what "a refresh updates in place" rules out. Rows are told
/// apart by path (a file that changed size is the same row, redrawn; one that was renamed is a removal and an insertion).
/// </summary>
/// <param name="Removed">Rows of the OLD list to remove (ascending).</param>
/// <param name="Inserted">Rows of the NEW list to insert (ascending).</param>
/// <param name="Changed">Rows of the NEW list that are in both but whose entry differs (ascending).</param>
public sealed record ListDiff(IReadOnlyList<int> Removed, IReadOnlyList<int> Inserted, IReadOnlyList<int> Changed)
{
    public bool IsEmpty => Removed.Count == 0 && Inserted.Count == 0 && Changed.Count == 0;

    /// <summary>
    /// The edit that turns <paramref name="old"/> into <paramref name="now"/>: apply the removals from the last one up, then the
    /// insertions from the first one down. Null when it is not worth describing — more than <paramref name="maxEdits"/> rows come or
    /// go (a re-sort, a different folder): start over instead. One pass over both lists, plus work on the stretch between the common
    /// start and the common end; changes far apart in a big folder cost no more than changes next to each other (the Mac limits the
    /// length of that stretch instead).
    /// </summary>
    public static ListDiff? Between(IReadOnlyList<FileEntry> old, IReadOnlyList<FileEntry> now, int maxEdits = 1_000)
    {
        var shared = Math.Min(old.Count, now.Count);
        var changed = new List<int>();
        var prefix = 0;
        while (prefix < shared && old[prefix].Path == now[prefix].Path)
        {
            if (old[prefix] != now[prefix]) changed.Add(prefix);
            prefix++;
        }
        var suffix = 0;
        var suffixChanged = new List<int>();
        while (suffix < shared - prefix && old[old.Count - 1 - suffix].Path == now[now.Count - 1 - suffix].Path)
        {
            if (old[old.Count - 1 - suffix] != now[now.Count - 1 - suffix]) suffixChanged.Add(now.Count - 1 - suffix);
            suffix++;
        }
        int oldEnd = old.Count - suffix, newEnd = now.Count - suffix;

        var removed = new List<int>();
        var inserted = new List<int>();
        if (prefix < oldEnd || prefix < newEnd)
        {
            var oldRows = new Dictionary<string, int>(oldEnd - prefix, StringComparer.Ordinal);
            for (var i = prefix; i < oldEnd; i++) oldRows[old[i].Path] = i;
            // for every new row that was there before: where it is now and where it was
            var newRows = new List<int>();
            var oldOf = new List<int>();
            for (var i = prefix; i < newEnd; i++)
                if (oldRows.TryGetValue(now[i].Path, out var was)) { newRows.Add(i); oldOf.Add(was); }
            // the rows that keep their order stay where they are; the others are taken out and put back in
            var keptOld = new bool[oldEnd - prefix];
            var keptNew = new bool[newEnd - prefix];
            foreach (var k in LongestIncreasing(oldOf))
            {
                keptOld[oldOf[k] - prefix] = true;
                keptNew[newRows[k] - prefix] = true;
                if (old[oldOf[k]] != now[newRows[k]]) changed.Add(newRows[k]);
            }
            for (var i = 0; i < keptOld.Length; i++)
                if (!keptOld[i]) removed.Add(prefix + i);
            for (var i = 0; i < keptNew.Length; i++)
                if (!keptNew[i]) inserted.Add(prefix + i);
            if (removed.Count + inserted.Count > maxEdits) return null;
        }
        suffixChanged.Reverse();
        changed.AddRange(suffixChanged);
        return new ListDiff(removed, inserted, changed);
    }

    /// <summary>The positions of a longest increasing run (not necessarily contiguous) of <paramref name="values"/>.</summary>
    private static List<int> LongestIncreasing(List<int> values)
    {
        var tails = new List<int>(); // tails[k] = position of the smallest value that ends a run of length k+1
        var before = new int[values.Count];
        for (var i = 0; i < values.Count; i++)
        {
            int low = 0, high = tails.Count;
            while (low < high)
            {
                var middle = (low + high) / 2;
                if (values[tails[middle]] < values[i]) low = middle + 1;
                else high = middle;
            }
            before[i] = low > 0 ? tails[low - 1] : -1;
            if (low == tails.Count) tails.Add(i);
            else tails[low] = i;
        }
        var run = new List<int>(tails.Count);
        for (var at = tails.Count > 0 ? tails[^1] : -1; at >= 0; at = before[at]) run.Add(at);
        run.Reverse();
        return run;
    }
}

/// <summary>
/// Which strings decide how wide a column must be to show all of its text: measuring 100,000 of them is pointless when a few dozen
/// of the longest are enough.
/// </summary>
public static class ColumnFit
{
    /// <summary>The <paramref name="limit"/> longest strings (by characters), longest first, ties in the order given.</summary>
    public static IReadOnlyList<string> Widest(IEnumerable<string> strings, int limit = 48)
    {
        var best = new List<string>(limit + 1);
        foreach (var text in strings)
        {
            if (best.Count == limit && text.Length <= best[^1].Length) continue;
            var at = best.FindIndex(other => text.Length > other.Length);
            best.Insert(at < 0 ? best.Count : at, text);
            if (best.Count > limit) best.RemoveAt(limit);
        }
        return best;
    }
}
