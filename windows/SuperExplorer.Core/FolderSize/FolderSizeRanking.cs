namespace SuperExplorer.Core;

public static class FolderSizeRanking
{
    /// <summary>
    /// Sorting a list by Size with View ▸ Show folder sizes on: folders take their place by what was measured, not by the nothing a
    /// listing knows about them. The entries that come back are the ones that went in — a folder keeps the null size the listing gave
    /// it, so no other view ever sees a made-up number. A folder nobody has measured yet counts as −1 for the comparison and is then
    /// put after every measured folder, in both directions (among themselves by name).
    /// </summary>
    /// <param name="sizes">The bytes of a measured folder; null = not measured yet.</param>
    public static List<FileEntry> Sorted(
        IEnumerable<FileEntry> entries, SortSpec by, Func<string, long?> sizes, bool foldersFirst = true, IComparer<string>? names = null)
    {
        var list = entries as IReadOnlyList<FileEntry> ?? entries.ToList();
        var originals = new Dictionary<string, FileEntry>(PathUtil.Comparer);
        var measured = new List<FileEntry>(list.Count);
        var unmeasured = new HashSet<string>(PathUtil.Comparer);
        foreach (var entry in list)
        {
            if (!entry.HasMeasurableSize)
            {
                measured.Add(entry);
                continue;
            }
            originals[entry.Path] = entry;
            var size = sizes(entry.Path);
            if (size == null) unmeasured.Add(entry.Path);
            measured.Add(entry with { Size = size ?? -1 });
        }
        if (originals.Count == 0) return ExplorerOrder.Sorted(list, by, foldersFirst, names);
        var sorted = ExplorerOrder.Sorted(measured, by, foldersFirst, names);
        if (by.Key == SortKey.Size && unmeasured.Count > 0) UnmeasuredLast(sorted, unmeasured, foldersFirst);
        for (var i = 0; i < sorted.Count; i++)
            if (originals.TryGetValue(sorted[i].Path, out var original)) sorted[i] = original;
        return sorted;
    }

    /// <summary>Moves the unmeasured folders to the end of the folders' block (the end of the list when folders are not a block), keeping their order.</summary>
    private static void UnmeasuredLast(List<FileEntry> sorted, HashSet<string> unmeasured, bool foldersFirst)
    {
        // the folders' block: the run of folder rows (folders sit together when foldersFirst)
        int start = 0, end = sorted.Count;
        if (foldersFirst)
        {
            var first = sorted.FindIndex(e => e.IsDirectory);
            if (first < 0) return;
            start = first;
            end = first;
            while (end < sorted.Count && sorted[end].IsDirectory) end++;
        }
        var block = sorted.GetRange(start, end - start);
        var ordered = block.Where(e => !unmeasured.Contains(e.Path)).Concat(block.Where(e => unmeasured.Contains(e.Path))).ToList();
        for (var i = 0; i < ordered.Count; i++) sorted[start + i] = ordered[i];
    }
}
