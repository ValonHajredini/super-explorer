namespace SuperExplorer.Core;

/// <summary>What a cancelled transfer leaves to do.</summary>
public static class TransferPlan
{
    /// <summary>
    /// After a move the user cancelled part-way: the sources it neither finished nor failed on, which stay cut. Original order,
    /// each once.
    /// </summary>
    public static IReadOnlyList<string> UnfinishedSources(
        IReadOnlyList<string> sources, IReadOnlyList<string> done, IReadOnlyList<string> failed)
    {
        var accounted = new HashSet<string>(done.Concat(failed).Select(PathUtil.Normalize), PathUtil.Comparer);
        return sources.Select(PathUtil.Normalize).Where(accounted.Add).ToList();
    }
}
