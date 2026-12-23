namespace SuperExplorer.Core;

// A terminal is a pane whose view mode is "terminal" (the Mac's TerminalPane.swift): the pane's path is the folder its shell is
// in, so splits, the session and the pane header work on it unchanged. Such a pane shows no files, so whatever asks "the pane" to
// show files means a file pane beside it. Which pane a terminal takes, and which file pane it follows, is decided here.

public static class PaneViewModes
{
    public const string List = "list";
    public const string Terminal = "terminal";
    /// <summary>Super Drop's map of the computers around: a pane that shows no files and runs no shell.</summary>
    public const string SuperDrop = "superdrop";

    /// <summary>Is <paramref name="mode"/> a way to show a folder? "New tabs start in", the remembered view of a folder and a copy of a pane take only these.</summary>
    public static bool IsFolderView(string mode) => mode != Terminal && mode != SuperDrop;
}

public sealed partial class PaneState
{
    /// <summary>Is the pane a terminal (a shell)? The question for everything about shells.</summary>
    public bool IsTerminal => ViewMode == PaneViewModes.Terminal;

    /// <summary>Is the pane Super Drop's map?</summary>
    public bool IsSuperDrop => ViewMode == PaneViewModes.SuperDrop;

    /// <summary>Does the pane show a folder's files? A terminal and the map do not. The question for everything about folders.</summary>
    public bool ListsFolder => PaneViewModes.IsFolderView(ViewMode);

    /// <summary>What a tab and a window say of the pane: the map is "Super Drop", everything else its folder's name.</summary>
    public string Title => IsSuperDrop ? "Super Drop" : PathUtil.Name(Path);

    /// <summary>The file pane a terminal was opened from: the one it follows while it is there.</summary>
    public PaneId? Partner { get; set; }
}

public sealed partial class TabState
{
    public bool HasTerminal => panes.Any(p => p.IsTerminal);
    private IEnumerable<PaneState> FilePanes => panes.Where(p => p.ListsFolder);

    /// <summary>
    /// Which file pane each terminal follows, dealt for the whole tab at once so that two terminals never follow one pane: first
    /// every partner (the pane a terminal was opened from) while that is a file pane of this tab, then each terminal left over
    /// takes the nearest file pane nobody has (the ones before it first).
    /// </summary>
    private Dictionary<PaneId, PaneId> FollowTargets()
    {
        var targets = new Dictionary<PaneId, PaneId>();
        var taken = new HashSet<PaneId>();
        foreach (var terminal in panes.Where(p => p.IsTerminal))
            if (terminal.Partner is { } partner && FilePanes.Any(p => p.Id == partner) && taken.Add(partner))
                targets[terminal.Id] = partner;
        for (var at = 0; at < panes.Count; at++)
        {
            var terminal = panes[at];
            if (!terminal.IsTerminal || targets.ContainsKey(terminal.Id)) continue;
            var order = panes.Take(at).Reverse().Concat(panes.Skip(at + 1));
            if (order.FirstOrDefault(p => p.ListsFolder && !taken.Contains(p.Id)) is not { } free) continue;
            targets[terminal.Id] = free.Id;
            taken.Add(free.Id);
        }
        return targets;
    }

    public PaneId? FollowTarget(PaneId terminal) => FollowTargets().TryGetValue(terminal, out var pane) ? pane : null;

    /// <summary>The terminal that follows the file pane <paramref name="id"/>.</summary>
    public PaneId? TerminalFollowing(PaneId id)
    {
        var targets = FollowTargets();
        foreach (var pane in panes)
            if (targets.TryGetValue(pane.Id, out var target) && target == id) return pane.Id;
        return null;
    }

    /// <summary>The partner a terminal opened from <paramref name="origin"/> gets: that pane (a terminal: its own file pane) unless it has a terminal already.</summary>
    private PaneId? PartnerFor(PaneId origin)
    {
        if (panes.FirstOrDefault(p => p.Id == origin) is not { } source) return null;
        var candidate = source.ListsFolder ? source.Id : source.IsTerminal ? FollowTarget(source.Id) : FilePaneNear(source.Id);
        return candidate is { } found && !FollowTargets().ContainsValue(found) ? found : null;
    }

    /// <summary>
    /// The file pane that belongs to <paramref name="id"/>: itself when it lists files, else the one the terminal follows, else
    /// the nearest one before it, else the first one after. Null when the tab has none.
    /// </summary>
    public PaneId? FilePaneNear(PaneId id)
    {
        var at = panes.FindIndex(p => p.Id == id);
        if (at < 0) return FilePanes.FirstOrDefault()?.Id;
        if (panes[at].ListsFolder) return id;
        if (panes[at].IsTerminal && FollowTarget(id) is { } followed) return followed;
        for (var i = at - 1; i >= 0; i--)
            if (panes[i].ListsFolder) return panes[i].Id;
        return panes.Skip(at + 1).FirstOrDefault(p => p.ListsFolder)?.Id;
    }

    /// <summary>The other panes, the ones next to <paramref name="id"/> first: on its right, below, then closest (the later one on a tie).</summary>
    private List<PaneId> Neighbours(PaneId id)
    {
        var rows = Shape.Rows;
        var at = panes.FindIndex(p => p.Id == id);
        var row = -1;
        var column = -1;
        for (var r = 0; r < rows.Count; r++)
            for (var c = 0; c < rows[r].Count; c++)
                if (rows[r][c] == id) (row, column) = (r, c);
        if (at < 0 || row < 0) return [];
        var first = new List<PaneId>();
        if (column + 1 < rows[row].Count) first.Add(rows[row][column + 1]);
        if (row + 1 < rows.Count) first.Add(rows[row + 1][Math.Min(column, rows[row + 1].Count - 1)]);
        var rest = Enumerable.Range(0, panes.Count).Where(i => i != at && !first.Contains(panes[i].Id))
            .OrderBy(i => Math.Abs(i - at)).ThenByDescending(i => i).Select(i => panes[i].Id);
        return first.Concat(rest).ToList();
    }

    private bool IsTerminal(PaneId id) => panes.Any(p => p.Id == id && p.IsTerminal);

    /// <summary>The terminal Ctrl+` goes to from <paramref name="id"/>: the one following it, else the one next to it.</summary>
    public PaneId? NearestTerminal(PaneId id)
    {
        if (TerminalFollowing(id) is { } following) return following;
        foreach (var near in Neighbours(id))
            if (IsTerminal(near)) return near;
        return null;
    }

    /// <summary>The terminal of this tab that is already in <paramref name="folder"/>.</summary>
    public PaneId? TerminalIn(string folder) =>
        panes.FirstOrDefault(p => p.IsTerminal && PathUtil.Same(p.Path, folder))?.Id;

    private static PaneState Terminal(string folder, PaneState like, PaneId? partner, PaneId? id = null) =>
        new(folder, PaneViewModes.Terminal, like.Sort, like.ShowHidden, id) { Partner = partner };

    /// <summary>
    /// Puts a terminal in <paramref name="folder"/> for the pane <paramref name="origin"/> and makes it active. A terminal is never
    /// replaced (its shell may be running something), nor is a file pane that has a terminal, and the pane asking keeps what it
    /// shows: 1. one pane: split right; 2. else the file pane next to it turns into the terminal (while another file pane stays);
    /// 3. else the tab grows, while there are fewer than four; 4. else the nearest terminal is the answer.
    /// <paramref name="newPane"/> grows the tab before it takes a file pane's place. Null = no room and no terminal.
    /// </summary>
    public (PaneId Id, PaneChange Change)? PlaceTerminal(string folder, PaneId origin, bool newPane = false)
    {
        if (panes.All(p => p.Id != origin)) origin = ActivePaneId;
        var source = panes.First(p => p.Id == origin);
        var partner = PartnerFor(origin);
        if (panes.Count > 1 && !(newPane && panes.Count < 4))
        {
            var taken = FollowTargets().Values.ToHashSet();
            if (partner is { } kept) taken.Add(kept);
            foreach (var near in Neighbours(origin))
            {
                if (IsTerminal(near) || !panes.First(p => p.Id == near).ListsFolder || FilePanes.Count() <= 1 || taken.Contains(near)) continue;
                var index = panes.FindIndex(p => p.Id == near);
                panes[index] = Terminal(folder, panes[index], partner, near);
                ActivePaneId = near;
                return (near, PaneChange.None);
            }
        }
        if (panes.Count < 4)
        {
            var made = Terminal(folder, source, partner);
            panes.Add(made);
            Layout = panes.Count == 2 ? TabLayout.Right : TabLayout.Quad;
            ActivePaneId = made.Id;
            return (made.Id, new PaneChange([made.Id], []));
        }
        foreach (var near in Neighbours(origin))
        {
            if (!IsTerminal(near)) continue;
            ActivePaneId = near;
            return (near, PaneChange.None);
        }
        return null;
    }

    /// <summary>
    /// The file pane to show files in when <paramref name="id"/> is asked to: itself, else the one beside the terminal (made to its
    /// left when the tab has only terminals). It becomes active. Null = four terminals, nowhere to show a folder.
    /// </summary>
    public (PaneId Id, PaneChange Change)? RevealFilePane(PaneId id)
    {
        if (FilePaneNear(id) is { } found)
        {
            ActivePaneId = found;
            return (found, PaneChange.None);
        }
        var at = panes.FindIndex(p => p.Id == id);
        if (at < 0) return null;
        // the map with no file pane beside it: asked to show a folder, it becomes the list of its folder again
        if (panes[at].IsSuperDrop)
        {
            panes[at].ViewMode = PaneViewModes.List;
            ActivePaneId = id;
            return (id, PaneChange.None);
        }
        if (panes.Count >= 4) return null;
        var made = new PaneState(panes[at].Path, PaneViewModes.List, panes[at].Sort, panes[at].ShowHidden);
        panes.Insert(at, made);
        Layout = panes.Count == 2 ? TabLayout.Right : TabLayout.Quad;
        ActivePaneId = made.Id;
        return (made.Id, new PaneChange([made.Id], []));
    }

    /// <summary>The terminals a switch to <paramref name="layout"/> would close.</summary>
    public IReadOnlyList<PaneId> TerminalsEndedBy(TabLayout layout)
    {
        var target = layout.PaneCount();
        if (panes.Count <= target) return [];
        var keep = KeptPanes(panes.Select(p => p.Id).ToList(), ActivePaneId, target);
        return panes.Where(p => p.IsTerminal && !keep.Contains(p.Id)).Select(p => p.Id).ToList();
    }
}
