namespace SuperExplorer.Core;

/// <summary>What a drop of files on a tab does, by Explorer's rules. Pure: nothing is asked of the disk.</summary>
public enum TabDropEffect { None, Copy, Move }

public static class TabDrop
{
    /// <summary>
    /// Ctrl copies and Shift moves. Without either, a drop within a drive moves and one from another drive copies. Nothing is done
    /// for what is already there unless it is copied, and Ctrl+Shift (Explorer's "make a shortcut") is not offered.
    /// </summary>
    public static TabDropEffect Decide(IReadOnlyList<string> sources, string folder, bool ctrl, bool shift)
    {
        if (sources.Count == 0 || folder.Length == 0 || ctrl && shift) return TabDropEffect.None;
        var sameDrive = sources.All(s => PathUtil.Comparer.Equals(PathUtil.RootOf(s), PathUtil.RootOf(folder)));
        var move = shift || !ctrl && sameDrive;
        // a folder onto the tab that shows it, or items onto the tab of the folder they are in
        if (sources.Any(s => PathUtil.Same(s, folder))) return TabDropEffect.None;
        if (move && sources.All(s => PathUtil.Same(PathUtil.Parent(s), folder))) return TabDropEffect.None;
        return move ? TabDropEffect.Move : TabDropEffect.Copy;
    }
}
