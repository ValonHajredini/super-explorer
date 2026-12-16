namespace SuperExplorer.Core;

/// <summary>What the clipboard holds after a cut was pasted.</summary>
public static class ClipboardPlan
{
    /// <param name="pasted">What the paste read.</param>
    /// <param name="moved">The paths that did move.</param>
    /// <param name="unchanged">Nobody has written the clipboard since the paste read it.</param>
    /// <returns>Leave it as it is (false), or empty it / put back what is still cut (true, with the rest).</returns>
    public static (bool Write, ClipboardFiles? Files) AfterPaste(ClipboardFiles pasted, IReadOnlyList<string> moved, bool unchanged)
    {
        if (!pasted.Cut || !unchanged || moved.Count == 0) return (false, null);
        var gone = new HashSet<string>(moved, PathUtil.Comparer);
        var rest = pasted.Paths.Where(p => !gone.Contains(PathUtil.Normalize(p))).ToList();
        return (true, rest.Count == 0 ? null : new ClipboardFiles(rest, true));
    }
}
