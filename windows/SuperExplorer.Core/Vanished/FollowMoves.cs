namespace SuperExplorer.Core;

public sealed partial class PaneState
{
    private static string? Rebase(string? path, string from, string to)
    {
        if (path == null) return null;
        if (PathUtil.Same(path, from)) return PathUtil.Normalize(to);
        if (!PathUtil.IsInside(path, from)) return path;
        var below = PathUtil.Components(path).Skip(PathUtil.Components(from).Count);
        return below.Aggregate(PathUtil.Normalize(to), PathUtil.Combine);
    }

    /// <summary>
    /// The folder <paramref name="from"/> was renamed or moved to <paramref name="to"/> (by anyone): this pane's folder, history,
    /// selection and what each history entry remembers point at the new place. Never a navigation: Back still leads into it.
    /// </summary>
    public bool FollowMove(string from, string to)
    {
        var changed = false;
        string? One(string? p)
        {
            var moved = Rebase(p, from, to);
            if (moved != p) changed = true;
            return moved;
        }
        for (var i = 0; i < history.Count; i++)
        {
            history[i] = One(history[i])!;
            var m = memory[i];
            memory[i] = m with { Selection = m.Selection.Select(s => One(s)!).ToList(), Anchor = One(m.Anchor) };
        }
        Path = history[HistoryIndex];
        Selection = Selection.Select(s => One(s)!).ToList();
        Anchor = One(Anchor);
        return changed;
    }

    /// <summary>
    /// The folder <paramref name="gone"/> was deleted with everything in it: a pane inside it goes to the folder above it, and the dead
    /// places leave the history (Back never leads into one; two entries that became one folder are one).
    /// </summary>
    public bool FollowGone(string gone)
    {
        var above = PathUtil.Parent(gone);
        bool Dead(string p) => PathUtil.Same(p, gone) || PathUtil.IsInside(p, gone);
        if (!history.Any(Dead)) return false;
        CloseSearch();
        var keep = new List<string>();
        var keepMemory = new List<HistoryMemory>();
        var index = 0;
        for (var i = 0; i < history.Count; i++)
        {
            var isCurrent = i == HistoryIndex;
            var dead = Dead(history[i]);
            if (dead && !isCurrent) continue;
            var shown = dead ? above : history[i];
            var remembered = dead ? HistoryMemory.Empty : memory[i];
            if (keep.Count > 0 && PathUtil.Same(keep[^1], shown))
            {
                if (isCurrent) index = keep.Count - 1;
                continue;
            }
            if (isCurrent) index = keep.Count;
            keep.Add(shown);
            keepMemory.Add(remembered);
        }
        history.Clear();
        history.AddRange(keep);
        memory.Clear();
        memory.AddRange(keepMemory);
        HistoryIndex = index;
        Path = history[index];
        Selection = memory[index].Selection;
        Anchor = memory[index].Anchor;
        return true;
    }
}

public sealed partial class BrowserModel
{
    /// <summary>A folder was renamed or moved behind the app's back: every pane of this window that is in it (or shows it in its history) follows.</summary>
    public async Task FollowMovesAsync(IReadOnlyList<PathMove> moves)
    {
        var changed = new List<PaneId>();
        foreach (var pane in State.Tabs.SelectMany(t => t.Panes))
        {
            var any = false;
            foreach (var move in moves) any |= pane.FollowMove(move.From, move.To);
            if (any) changed.Add(pane.Id);
        }
        foreach (var id in changed) PaneChanged?.Invoke(id);
        await Task.WhenAll(changed.Select(id => Entries(id).UpdateAsync()));
    }

    /// <summary>A folder is gone with everything in it: every pane inside it goes to the folder above.</summary>
    public async Task FollowGoneAsync(string gone)
    {
        var changed = State.Tabs.SelectMany(t => t.Panes).Where(p => p.FollowGone(gone)).Select(p => p.Id).ToList();
        foreach (var id in changed) PaneChanged?.Invoke(id);
        await Task.WhenAll(changed.Select(id => Entries(id).UpdateAsync()));
    }

    /// <summary>The folder at this pane's place is another one now (its drive is gone: home, in place of the dead entry).</summary>
    public Task ReplaceAsync(PaneId id, string path)
    {
        if (!State.Navigate(id, path, replace: true)) return Task.CompletedTask;
        PaneChanged?.Invoke(id);
        return Entries(id).UpdateAsync();
    }
}
