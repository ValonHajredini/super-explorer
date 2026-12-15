namespace SuperExplorer.Core;

/// <summary>
/// "A folder was renamed or moved: everything at or under it is now at or under its new place", for every store that keeps paths.
/// </summary>
public static class PathRebase
{
    /// <summary>
    /// Where <paramref name="path"/> is after <paramref name="moves"/> (all made together). One move applies, never a chain: the
    /// innermost move that holds the path wins, and a name that merely starts the same (<c>\a\bc</c> against <c>\a\b</c>) is not
    /// inside. A change of case alone is a move like any other. The path is returned as it was given when nothing moved it.
    /// </summary>
    public static string Rebase(string path, IEnumerable<PathMove> moves)
    {
        var p = PathUtil.Normalize(path);
        PathMove? best = null;
        var bestDepth = -1;
        foreach (var move in moves)
        {
            var from = PathUtil.Normalize(move.From);
            var to = PathUtil.Normalize(move.To);
            if (from.Length == 0 || PathUtil.IsRoot(from) || string.Equals(from, to, StringComparison.Ordinal)) continue;
            if (!PathUtil.Same(p, from) && !PathUtil.IsInside(p, from)) continue;
            var depth = PathUtil.Components(from).Count;
            if (depth <= bestDepth) continue;
            best = new PathMove(from, to);
            bestDepth = depth;
        }
        if (best == null) return path;
        return PathUtil.Components(p).Skip(bestDepth).Aggregate(PathUtil.Normalize(best.To), PathUtil.Combine);
    }

    /// <summary>True when <paramref name="path"/> is, or is inside, one of <paramref name="gone"/>.</summary>
    public static bool IsGone(string path, IEnumerable<string> gone) =>
        gone.Any(g => PathUtil.Same(path, g) || PathUtil.IsInside(path, g));
}
