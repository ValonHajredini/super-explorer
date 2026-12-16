namespace SuperExplorer.Core;

/// <summary>What a folder holds, counted by a walk (the one folder walker, <c>FolderWalker</c> in Shell).</summary>
public readonly record struct FolderTotals(
    int Items = 0, long LogicalBytes = 0, long AllocatedBytes = 0, int UnreadableFolders = 0)
{
    /// <summary>Some of the folder could not be read, so the numbers are a floor.</summary>
    public bool IsPartial => UnreadableFolders > 0;
}

/// <summary>A folder's measured size, as the scheduler keeps it: what the walk found and how fresh it is.</summary>
public sealed record FolderSizeResult(FolderTotals Totals, double MeasuredAt, double WalkSeconds)
{
    /// <summary>Something inside the folder changed after this answer: it is still shown, until a newer one replaces it.</summary>
    public double? StaleSince { get; init; }
    /// <summary>A stale answer is walked again from this moment on (when somebody still wants it).</summary>
    public double RefreshAt { get; init; }

    public bool IsStale => StaleSince != null;
    /// <summary>Not one byte of it could be read (a folder nobody may open): the list says nothing, not "0 KB".</summary>
    public bool IsUnreadable => Totals.UnreadableFolders > 0 && Totals.Items == 0;
    /// <summary>The number every place that shows "the size of a folder" uses: the bytes of the files' data, like the files' own sizes in the list.</summary>
    public long Bytes => Totals.LogicalBytes;
}

/// <summary>
/// Which folders get measured, and when. Pure: no clock, no timers, no disk — the caller passes <c>now</c> (seconds, any steady clock),
/// asks <see cref="Plan"/> what to start and cancel, runs the walks and reports back with <see cref="Finished"/>.
/// Nothing is measured just because it exists: selected folders first (tier 0), then the rows on screen (tier 1, top first), then —
/// only while a list is sorted by Size — the rest of it (tier 2, nearest the visible rows first). A folder must be wanted for a moment
/// before its walk starts; a walk nobody wants is cancelled; at most <see cref="Options.MaxRunning"/> at a time; a running walk is
/// never pre-empted. An answer is kept and shown until a newer one replaces it; a changed folder is measured again after a quiet
/// moment, and only while somebody wants it.
/// </summary>
public sealed class FolderSizeScheduler(FolderSizeScheduler.Options? custom = null)
{
    public sealed record Options
    {
        public int MaxRunning { get; init; } = 3;
        /// <summary>A visible or background folder must be wanted this long before its walk starts.</summary>
        public double VisibleSettle { get; init; } = 0.15;
        /// <summary>A selected folder waits a little longer: arrowing through folders must not start a walk per row.</summary>
        public double SelectedSettle { get; init; } = 0.3;
        /// <summary>A changed folder is measured again once it has been quiet this long…</summary>
        public double RefreshDebounce { get; init; } = 0.5;
        /// <summary>…or this many times as long as its last walk took, whichever is longer (capped at <see cref="Ttl"/>).</summary>
        public double RefreshCostFactor { get; init; } = 10;
        /// <summary>A folder that changes all the time is still measured again this long after its first change at the latest.</summary>
        public double MaxStaleDelay { get; init; } = 30;
        /// <summary>An answer is trusted this long even if nothing reported a change…</summary>
        public double Ttl { get; init; } = 300;
        /// <summary>…or this many times as long as its walk took, whichever is longer.</summary>
        public double TtlCostFactor { get; init; } = 60;
        /// <summary>Answers kept (the oldest unwanted ones go first).</summary>
        public int MaxResults { get; init; } = 10_000;
    }

    /// <summary>What the caller has to do after <see cref="Plan"/>.</summary>
    public sealed class PlanResult
    {
        public List<string> Start { get; } = [];
        public List<string> Cancel { get; } = [];
        /// <summary>Ask again at this moment: something is waiting out its settle time or its refresh pause.</summary>
        public double? WakeAt { get; set; }
        public bool IsEmpty => Start.Count == 0 && Cancel.Count == 0;
    }

    public sealed class Run(double startedAt)
    {
        public double StartedAt { get; } = startedAt;
        /// <summary>The folder changed while it was being walked: the answer is out of date on arrival.</summary>
        public bool Dirty { get; set; }
    }

    private sealed class PaneDemand
    {
        public required List<string> Visible { get; init; }
        public required IReadOnlyList<string> Listed { get; init; }
        public int Focus { get; init; }
        public required HashSet<string> ListedSet { get; init; }
        public double ListedSince { get; init; }
        public required int[] Order { get; init; }
        public int Cursor { get; set; }
    }

    private readonly Options options = custom ?? new Options();
    private readonly Dictionary<string, FolderSizeResult> results = new(PathUtil.Comparer);
    private readonly Dictionary<string, Run> running = new(PathUtil.Comparer);
    private readonly Dictionary<string, List<string>> selected = [];
    private readonly List<string> selectedOwners = [];
    private readonly Dictionary<string, PaneDemand> panes = [];
    private readonly List<string> paneOwners = [];
    private HashSet<string> selectedSet = new(PathUtil.Comparer);
    private HashSet<string> visibleSet = new(PathUtil.Comparer);
    private Dictionary<string, double> since = new(PathUtil.Comparer);
    private int pruneAt;

    public IReadOnlyDictionary<string, FolderSizeResult> Results => results;
    public IReadOnlyDictionary<string, Run> Running => running;
    /// <summary>Counts every change of <see cref="Results"/>.</summary>
    public int Version { get; private set; }
    public Options Settings => options;

    public FolderSizeResult? ResultOf(string folder) => results.GetValueOrDefault(folder);
    public bool IsRunning(string folder) => running.ContainsKey(folder);

    public bool IsWanted(string folder) =>
        selectedSet.Contains(folder) || visibleSet.Contains(folder) || panes.Values.Any(p => p.ListedSet.Contains(folder));

    /// <summary>Is somebody waiting for this folder's FIRST answer (it has none, and it is wanted)?</summary>
    public bool IsAwaiting(string folder) => !results.ContainsKey(folder) && IsWanted(folder);

    // MARK: demand

    /// <summary>The folders the selection of <paramref name="owner"/> (a window) holds, plus the one its disk card shows — most wanted first.</summary>
    public void SetSelected(string owner, IReadOnlyList<string> folders, double now)
    {
        if (folders.Count == 0)
        {
            if (!selected.Remove(owner)) return;
            selectedOwners.Remove(owner);
        }
        else
        {
            if (selected.TryGetValue(owner, out var old) && old.SequenceEqual(folders, PathUtil.Comparer)) return;
            if (old == null) selectedOwners.Add(owner);
            selected[owner] = [.. folders];
        }
        DemandChanged(now);
    }

    /// <summary>
    /// The folders <paramref name="owner"/> (a pane) lists. <paramref name="visible"/>: the ones on screen, top first.
    /// <paramref name="listed"/>: every folder of the list in display order, only while the list is sorted by Size (empty otherwise);
    /// <paramref name="focus"/> = how many of them lie above the visible rows.
    /// </summary>
    public void SetPane(string owner, IReadOnlyList<string> visible, IReadOnlyList<string>? listed, int focus, double now)
    {
        listed ??= [];
        if (visible.Count == 0 && listed.Count == 0)
        {
            if (!panes.Remove(owner)) return;
            paneOwners.Remove(owner);
        }
        else
        {
            focus = listed.Count == 0 ? 0 : Math.Min(Math.Max(focus, 0), listed.Count - 1);
            panes.TryGetValue(owner, out var old);
            if (old != null && old.Focus == focus && old.Visible.SequenceEqual(visible, PathUtil.Comparer) && SameList(old.Listed, listed)) return;
            if (old == null) paneOwners.Add(owner);
            var same = old != null && SameList(old.Listed, listed);
            var demand = new PaneDemand
            {
                Visible = [.. visible], Listed = listed, Focus = focus,
                ListedSet = same ? old!.ListedSet : new HashSet<string>(listed, PathUtil.Comparer),
                ListedSince = old == null || old.Listed.Count == 0 ? now : old.ListedSince,
                Order = NearestFirst(listed.Count, focus),
            };
            // the same list, only scrolled: a list whose every folder was settled stays so
            if (same && old!.Cursor >= old.Order.Length) demand.Cursor = demand.Order.Length;
            panes[owner] = demand;
        }
        DemandChanged(now);
    }

    private static bool SameList(IReadOnlyList<string> a, IReadOnlyList<string> b) =>
        ReferenceEquals(a, b) || (a.Count == b.Count && a.SequenceEqual(b, PathUtil.Comparer));

    /// <summary><paramref name="owner"/> wants nothing any more (its window closed, its pane went away).</summary>
    public void RemoveOwner(string owner, double now)
    {
        var changed = false;
        if (selected.Remove(owner))
        {
            selectedOwners.Remove(owner);
            changed = true;
        }
        if (panes.Remove(owner))
        {
            paneOwners.Remove(owner);
            changed = true;
        }
        if (changed) DemandChanged(now);
    }

    /// <summary>0…n−1 from <paramref name="focus"/> outwards: focus, focus + 1, focus − 1, focus + 2…</summary>
    public static int[] NearestFirst(int count, int focus)
    {
        if (count <= 0) return [];
        var start = Math.Min(Math.Max(focus, 0), count - 1);
        var order = new List<int>(count) { start };
        for (var distance = 1; order.Count < count; distance++)
        {
            if (start + distance < count) order.Add(start + distance);
            if (start - distance >= 0) order.Add(start - distance);
        }
        return [.. order];
    }

    private void DemandChanged(double now)
    {
        selectedSet = new HashSet<string>(selected.Values.SelectMany(v => v), PathUtil.Comparer);
        visibleSet = new HashSet<string>(panes.Values.SelectMany(p => p.Visible), PathUtil.Comparer);
        // a folder wanted without a break keeps its first moment; one nobody wants forgets it
        var kept = new Dictionary<string, double>(since.Count, PathUtil.Comparer);
        foreach (var set in new[] { selectedSet, visibleSet })
            foreach (var folder in set)
                if (!kept.ContainsKey(folder)) kept[folder] = since.TryGetValue(folder, out var first) ? first : now;
        since = kept;
    }

    private void RescanLists()
    {
        foreach (var pane in panes.Values) pane.Cursor = 0;
    }

    // MARK: what the rest of the app tells us

    /// <summary>A walk ended. <paramref name="totals"/> null = it was cancelled (nothing is recorded). True when a result changed.</summary>
    public bool Finished(string folder, FolderTotals? totals, double now)
    {
        if (!running.Remove(folder, out var run)) return false;
        if (totals is not { } found) return false;
        results[folder] = new FolderSizeResult(found, now, Math.Max(0, now - run.StartedAt));
        Version++;
        if (run.Dirty) MarkStale(folder, now);
        Prune();
        return true;
    }

    /// <summary>
    /// Something inside <paramref name="changed"/> happened: its size, and that of every folder above it, is out of date. A walk
    /// that is running for one of them is followed by another. Nothing is walked here — only what is still wanted, after the pause, by <see cref="Plan"/>.
    /// </summary>
    public void Invalidate(string changed, double now)
    {
        var folder = PathUtil.Normalize(changed);
        while (true)
        {
            MarkStale(folder, now);
            if (running.TryGetValue(folder, out var run)) run.Dirty = true;
            var parent = PathUtil.Parent(folder);
            if (PathUtil.IsRoot(folder) || PathUtil.Comparer.Equals(parent, folder)) break;
            folder = parent;
        }
        RescanLists();
    }

    /// <summary>
    /// Nobody watches <paramref name="root"/> any more: what is known at and below it — except under a folder that is still
    /// <paramref name="watched"/> — may go out of date unnoticed, so it is walked again when next wanted.
    /// </summary>
    public void Distrust(string root, IReadOnlyList<string> watched)
    {
        var changed = false;
        foreach (var (folder, result) in results.ToList())
        {
            if (result.StaleSince != null) continue;
            if (!(PathUtil.Comparer.Equals(folder, root) || PathUtil.IsInside(folder, root))) continue;
            if (watched.Any(w => PathUtil.Comparer.Equals(folder, w) || PathUtil.IsInside(folder, w))) continue;
            results[folder] = result with { StaleSince = result.MeasuredAt, RefreshAt = result.MeasuredAt + RefreshPause(result.WalkSeconds) };
            changed = true;
        }
        if (!changed) return;
        Version++;
        RescanLists();
    }

    /// <summary>Forget what is known about <paramref name="folder"/> and everything inside it (it was moved, deleted or its drive went away).</summary>
    public void Forget(string folder)
    {
        var root = PathUtil.Normalize(folder);
        var gone = results.Keys.Where(k => PathUtil.Comparer.Equals(k, root) || PathUtil.IsInside(k, root)).ToList();
        foreach (var key in gone) results.Remove(key);
        if (gone.Count == 0) return;
        Version++;
        RescanLists();
    }

    private void MarkStale(string folder, double now)
    {
        if (!results.TryGetValue(folder, out var result)) return;
        var wait = RefreshPause(result.WalkSeconds);
        var first = result.StaleSince ?? now;
        // each change pushes the refresh out (it waits for quiet), but never beyond MaxStaleDelay after the first one
        results[folder] = result with { StaleSince = first, RefreshAt = Math.Min(now + wait, first + Math.Max(options.MaxStaleDelay, wait)) };
        Version++;
    }

    private double RefreshPause(double walkSeconds) =>
        Math.Max(options.RefreshDebounce, Math.Min(walkSeconds * options.RefreshCostFactor, options.Ttl));

    // MARK: planning

    /// <summary>
    /// What to start and cancel now, and when to ask again. The scheduler assumes the caller follows the plan: a folder in
    /// <see cref="PlanResult.Start"/> counts as running until <see cref="Finished"/>, one in <see cref="PlanResult.Cancel"/> no longer does.
    /// </summary>
    public PlanResult Plan(double now)
    {
        var plan = new PlanResult();
        foreach (var folder in running.Keys.ToList())
            if (!IsWanted(folder))
            {
                running.Remove(folder);
                plan.Cancel.Add(folder);
            }
        var wakeAt = double.PositiveInfinity;
        while (running.Count < options.MaxRunning)
        {
            var (folder, wake) = Pick(now);
            wakeAt = Math.Min(wakeAt, wake);
            if (folder == null) break;
            running[folder] = new Run(now);
            plan.Start.Add(folder);
        }
        plan.WakeAt = double.IsFinite(wakeAt) ? wakeAt : null;
        return plan;
    }

    /// <summary>When <paramref name="folder"/> is due for a walk: ≤ now = now, infinity = nothing to do.</summary>
    private double ReadyAt(string folder, double settle, double now, double? listedSince = null)
    {
        var wantedSince = since.TryGetValue(folder, out var first) ? first : listedSince ?? now;
        if (!results.TryGetValue(folder, out var result)) return wantedSince + settle;
        if (result.StaleSince != null) return Math.Max(result.RefreshAt, wantedSince + settle);
        if (now - result.MeasuredAt > Math.Max(options.Ttl, result.WalkSeconds * options.TtlCostFactor)) return now;
        return double.PositiveInfinity;
    }

    private (string? Folder, double WakeAt) Pick(double now)
    {
        string? best = null;
        var bestRank = double.PositiveInfinity;
        var wakeAt = double.PositiveInfinity;
        var firstWalkWaiting = false;

        void Consider(string folder, double settle, double rank)
        {
            if (running.ContainsKey(folder)) return;
            var at = ReadyAt(folder, settle, now);
            if (double.IsPositiveInfinity(at)) return;
            if (at > now)
            {
                wakeAt = Math.Min(wakeAt, at);
                if (!results.ContainsKey(folder)) firstWalkWaiting = true;
                return;
            }
            if (rank < bestRank)
            {
                bestRank = rank;
                best = folder;
            }
        }

        // tier 0: the selection, in the order each window gave it
        for (var o = 0; o < selectedOwners.Count; o++)
            if (selected.TryGetValue(selectedOwners[o], out var list))
                for (var i = 0; i < list.Count; i++) Consider(list[i], options.SelectedSettle, i + o * 0.001);
        // tier 1: the rows on screen, top row first
        for (var o = 0; o < paneOwners.Count; o++)
            if (panes.TryGetValue(paneOwners[o], out var pane))
                for (var i = 0; i < pane.Visible.Count; i++) Consider(pane.Visible[i], options.VisibleSettle, 1e5 + i + o * 0.001);
        // the free walks are for the folders the user is looking at
        if (best != null || firstWalkWaiting) return (best, wakeAt);

        // tier 2: the rest of the lists, nearest to the visible rows first. Stops at the first folder that is due.
        foreach (var owner in paneOwners)
        {
            if (!panes.TryGetValue(owner, out var demand) || demand.Listed.Count == 0) continue;
            var advancing = true;
            var position = demand.Cursor;
            while (position < demand.Order.Length)
            {
                var folder = demand.Listed[demand.Order[position]];
                var at = ReadyAt(folder, options.VisibleSettle, now, demand.ListedSince);
                if (double.IsPositiveInfinity(at))
                {
                    // settled: nothing to do for it until something changes
                    if (advancing) demand.Cursor = position + 1;
                    position++;
                    continue;
                }
                // not settled: the cursor stays before it, also while it is walked or wanted by a tier above
                advancing = false;
                if (running.ContainsKey(folder) || visibleSet.Contains(folder) || selectedSet.Contains(folder))
                {
                    position++;
                    continue;
                }
                if (at > now)
                {
                    wakeAt = Math.Min(wakeAt, at);
                    position++;
                    continue;
                }
                var rank = 1e9 + position;
                if (rank < bestRank)
                {
                    bestRank = rank;
                    best = folder;
                }
                break;
            }
        }
        return (best, wakeAt);
    }

    /// <summary>Only wanted answers can be over the limit: then pruning finds nothing to drop, and must not sort them all again after every walk.</summary>
    private void Prune()
    {
        if (results.Count <= Math.Max(options.MaxResults, pruneAt)) return;
        var target = options.MaxResults * 8 / 10;
        foreach (var (folder, _) in results.OrderBy(r => r.Value.MeasuredAt).ToList())
        {
            if (results.Count <= target) break;
            if (!IsWanted(folder) && !running.ContainsKey(folder)) results.Remove(folder);
        }
        pruneAt = results.Count + Math.Max(1, options.MaxResults / 10);
        Version++;
    }
}
