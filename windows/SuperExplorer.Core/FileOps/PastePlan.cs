namespace SuperExplorer.Core;

/// <summary>What the disk says about one item. <see cref="RealPath"/> has every link above and at it resolved.</summary>
public sealed record SourceFacts(bool IsDirectory, bool IsLink, string RealPath);

/// <summary>
/// What a paste may do, decided before anything is touched: which items go to the engine, which are copies beside themselves, which
/// are left alone and why. Pure: the disk is asked through <c>facts</c>.
/// </summary>
public sealed record PastePlan(
    IReadOnlyList<string> Transfer, IReadOnlyList<(string Path, bool IsDirectory)> Beside, IReadOnlyList<FileOpFailure> Failures)
{
    /// <param name="facts">Null when the item is not there.</param>
    /// <param name="destinationRealPath">The destination folder with every link resolved.</param>
    /// <param name="protectedPaths">Real paths that are never moved, nor anything that holds one (<see cref="ProtectedPaths"/>).</param>
    public static PastePlan For(
        IReadOnlyList<string> sources, string destinationRealPath, bool move, Func<string, SourceFacts?> facts,
        IReadOnlyList<string> protectedPaths)
    {
        var transfer = new List<string>();
        var beside = new List<(string, bool)>();
        var failures = new List<FileOpFailure>();
        foreach (var source in sources.Select(PathUtil.Normalize).Distinct(PathUtil.Comparer))
        {
            if (facts(source) is not { } item)
            {
                failures.Add(new FileOpFailure(source, FailureReason.NotFound));
                continue;
            }
            // by real paths: a junction or a mapped spelling must not smuggle a folder into itself
            if (item is { IsDirectory: true, IsLink: false }
                && (PathUtil.Same(destinationRealPath, item.RealPath) || PathUtil.IsInside(destinationRealPath, item.RealPath)))
            {
                failures.Add(new FileOpFailure(source, FailureReason.IntoItself));
                continue;
            }
            // the parent of a link is where the link is, not where it points
            var parent = item.IsLink ? PathUtil.Parent(source) : PathUtil.Parent(item.RealPath);
            if (PathUtil.Same(parent, destinationRealPath))
            {
                if (!move) beside.Add((source, item.IsDirectory)); // a move to where it is does nothing
                continue;
            }
            if (move && ProtectedPaths.IsProtected(item, protectedPaths))
            {
                failures.Add(new FileOpFailure(source, FailureReason.Protected));
                continue;
            }
            transfer.Add(source);
        }
        return new PastePlan(transfer, beside, failures);
    }
}

/// <summary>Folders that are never moved, recycled or deleted: a drive or share root, and the user's and Windows' folders.</summary>
public static class ProtectedPaths
{
    /// <summary>A link to one of them is only a link, and may go.</summary>
    public static bool IsProtected(SourceFacts item, IReadOnlyList<string> protectedPaths) =>
        item is { IsLink: false, IsDirectory: true }
        && (PathUtil.IsRoot(item.RealPath)
            || protectedPaths.Any(p => PathUtil.Same(p, item.RealPath) || PathUtil.IsInside(p, item.RealPath)));
}
