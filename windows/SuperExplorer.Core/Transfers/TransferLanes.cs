namespace SuperExplorer.Core;

/// <summary>A place in the order. <see cref="IsWaiting"/>: an earlier transfer overlaps, this one has to wait for it.</summary>
public sealed record TransferTicket(int Id, bool IsWaiting);

/// <summary>
/// Which transfers may run side by side, and which must take turns. Those with nothing to do with each other run at the same time.
/// Two that touch the same tree must not: one would read what the other is still writing, move a folder away from under the one
/// writing into it, or ("A into B" while "B into A") copy each other for ever. So a transfer waits for every earlier one whose
/// paths overlap its own: a path of the one is the same as, inside, or around a path of the other. The paths are what a transfer
/// reads (its sources) and where it writes (its destination folder). "Overlap" errs on the side of waiting.
/// <para>Use: <see cref="ArriveAsync"/> the moment the user acts (it fixes the order), <see cref="ReadyAsync"/> before the work,
/// <see cref="Release"/> when it, the journal entry included, is over.</para>
/// </summary>
public sealed class TransferLanes
{
    /// <summary>Past this many sources in one folder the folder itself stands for them.</summary>
    public const int SourcesPerFolder = 32;

    private sealed record Lane(int Id, IReadOnlyList<string> Keys, HashSet<int> Ahead)
    {
        public TaskCompletionSource Clear { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
    }

    private readonly object gate = new();
    private readonly List<Lane> lanes = [];
    private Task arrivals = Task.CompletedTask;
    private int last;

    /// <summary>How many transfers hold a place (running or waiting).</summary>
    public int Count
    {
        get { lock (gate) return lanes.Count; }
    }

    /// <summary>
    /// Takes a place in the order of the calls. The paths are resolved (<paramref name="resolve"/>: links and junctions followed)
    /// off the caller's thread, one transfer at a time, so a later one never overtakes.
    /// </summary>
    public Task<TransferTicket> ArriveAsync(IReadOnlyList<string> sources, string destination, Func<string, string> resolve)
    {
        var copy = sources.ToArray();
        lock (gate)
        {
            var ticket = arrivals.ContinueWith(
                _ => Enter(Keys(copy, destination, resolve)), CancellationToken.None, TaskContinuationOptions.None, TaskScheduler.Default);
            arrivals = ticket;
            return ticket;
        }
    }

    /// <summary>A place behind every running or waiting transfer that overlaps <paramref name="keys"/>.</summary>
    public TransferTicket Enter(IReadOnlyList<string> keys)
    {
        lock (gate)
        {
            var lane = new Lane(++last, keys, lanes.Where(l => Overlap(l.Keys, keys)).Select(l => l.Id).ToHashSet());
            lanes.Add(lane);
            if (lane.Ahead.Count == 0) lane.Clear.SetResult();
            return new TransferTicket(lane.Id, lane.Ahead.Count > 0);
        }
    }

    /// <summary>
    /// Returns when no earlier transfer overlaps any more, or as soon as <paramref name="cancel"/> fires (the transfer then does
    /// nothing and leaves; it keeps its place until <see cref="Release"/>).
    /// </summary>
    public async Task ReadyAsync(TransferTicket ticket, CancellationToken cancel = default)
    {
        Task clear;
        lock (gate) clear = lanes.FirstOrDefault(l => l.Id == ticket.Id)?.Clear.Task ?? Task.CompletedTask;
        try { await clear.WaitAsync(cancel); }
        catch (OperationCanceledException) { }
    }

    /// <summary>The transfer is over (always call it): those waiting for it may go.</summary>
    public void Release(TransferTicket ticket)
    {
        lock (gate)
        {
            if (lanes.RemoveAll(l => l.Id == ticket.Id) == 0) return;
            foreach (var lane in lanes)
                if (lane.Ahead.Remove(ticket.Id) && lane.Ahead.Count == 0) lane.Clear.TrySetResult();
        }
    }

    /// <summary>
    /// The paths a transfer touches: its destination folder, and each source as its (resolved) folder plus its own name (the item
    /// itself may be a link, which is never followed).
    /// </summary>
    public static IReadOnlyList<string> Keys(IReadOnlyList<string> sources, string destination, Func<string, string> resolve)
    {
        var keys = new HashSet<string>(PathUtil.Comparer) { resolve(PathUtil.Normalize(destination)) };
        foreach (var folder in sources.Select(PathUtil.Normalize).GroupBy(PathUtil.Parent, PathUtil.Comparer))
        {
            var real = resolve(folder.Key);
            var names = folder.Select(PathUtil.Name).Distinct(PathUtil.Comparer).ToList();
            if (names.Count > SourcesPerFolder) keys.Add(real);
            else
                foreach (var name in names) keys.Add(PathUtil.Combine(real, name));
        }
        return keys.ToList();
    }

    /// <summary>Does a path of the one lie on, in or around a path of the other?</summary>
    public static bool Overlap(IReadOnlyList<string> a, IReadOnlyList<string> b) =>
        a.Any(x => b.Any(y => PathUtil.Same(x, y) || PathUtil.IsInside(x, y) || PathUtil.IsInside(y, x)));
}
