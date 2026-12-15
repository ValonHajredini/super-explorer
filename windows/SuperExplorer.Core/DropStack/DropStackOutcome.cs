namespace SuperExplorer.Core;

public enum DropStackMode { Move, Copy }

/// <summary>
/// What "Move all to…" / "Copy all to…" did to the stack: which items arrived and where, which were already in the folder, which
/// failed and why — read off the file operation's own answer (by from → to, never by guessing names, so "name (2)" and an item moved
/// by somebody else are both told right) — and what is left in the stack afterwards.
/// </summary>
public sealed class DropStackOutcome
{
    public abstract record Result
    {
        private Result() { }
        /// <summary>Now at this path.</summary>
        public sealed record Arrived(string Path) : Result;
        /// <summary>A move whose item already lives in the destination folder: nothing to do, and nothing wrong.</summary>
        public sealed record AlreadyThere : Result;
        /// <summary>Could not be done (the reason is in the file operation's own words).</summary>
        public sealed record Failed(FailureReason Reason, string Sentence) : Result;
        /// <summary>The operation never got to it.</summary>
        public sealed record Untouched : Result;
    }

    /// <summary>Every item of the stack with what happened to it, in the stack's order.</summary>
    public IReadOnlyList<(string Path, Result Result)> Results { get; }
    /// <summary>The user cancelled the transfer: the items it never finished are untouched — they stay in the stack, no error.</summary>
    public bool Cancelled { get; }

    /// <summary>
    /// The top-most items: what is handed to the file operation. An item inside another item of the stack travels with it (a folder
    /// is moved whole, and moving its child first would only take the child out of it); the result of the outer one applies to it.
    /// </summary>
    public static IReadOnlyList<string> Roots(IReadOnlyList<string> paths)
    {
        var keys = paths.Select(DropStack.Key).ToHashSet();
        return paths.Where(p => DropStack.NearestAncestor(DropStack.Key(p), keys) == null).ToList();
    }

    /// <param name="stack">Every path handed in (the stack's, or the available ones).</param>
    /// <param name="done">What the operation journaled: from → to of each root that arrived.</param>
    /// <param name="failures">What it could not do.</param>
    /// <param name="alreadyThere">Roots of a move that were already in the destination folder.</param>
    public DropStackOutcome(IReadOnlyList<string> stack, IReadOnlyList<JournalItem> done, IReadOnlyList<FileOpFailure> failures,
        IReadOnlyCollection<string> alreadyThere, bool cancelled)
    {
        Cancelled = cancelled;
        var arrived = new Dictionary<string, string>();
        foreach (var item in done)
            if (item.From != null && item.To != null) arrived[DropStack.Key(item.From)] = item.To;
        var failed = new Dictionary<string, FileOpFailure>();
        foreach (var failure in failures) failed.TryAdd(DropStack.Key(failure.Path), failure);
        var already = alreadyThere.Select(DropStack.Key).ToHashSet();
        var rootByKey = Roots(stack).ToDictionary(DropStack.Key);
        var rootKeys = rootByKey.Keys.ToHashSet();
        Results = stack.Select(path =>
        {
            // the root this item travels with (itself when it is one)
            var key = DropStack.Key(path);
            var rootKey = rootKeys.Contains(key) ? key : DropStack.NearestAncestor(key, rootKeys) ?? key;
            var root = rootByKey.GetValueOrDefault(rootKey, path);
            // a failure wins over an arrival: a move that copied but could not remove the original left the item where it was
            if (failed.TryGetValue(rootKey, out var failure)) return (path, (Result)new Result.Failed(failure.Reason, failure.Sentence));
            if (arrived.TryGetValue(rootKey, out var to)) return (path, new Result.Arrived(DropStackMoves.Rebase(path, [(root, to)])));
            if (already.Contains(rootKey)) return (path, new Result.AlreadyThere());
            return (path, new Result.Untouched());
        }).ToList();
    }

    public int ArrivedCount => Results.Count(r => r.Result is Result.Arrived);
    public int AlreadyCount => Results.Count(r => r.Result is Result.AlreadyThere);
    public int FailedCount => Results.Count(r => r.Result is Result.Failed);
    public int UntouchedCount => Results.Count(r => r.Result is Result.Untouched);

    private static string? Replacement(string path, Result result, DropStackMode mode, bool keep)
    {
        if (mode != DropStackMode.Move) return path;
        return result switch
        {
            Result.Arrived a => keep ? a.Path : null,
            Result.AlreadyThere => keep ? path : null,
            _ => path,
        };
    }

    /// <summary>
    /// The stack afterwards, for the items of this outcome. A <b>copy</b> never changes it. A <b>move</b>: with <paramref name="keep"/>
    /// the items follow to where they are now (they were moved, not removed); without it the items that arrived or were already there
    /// leave it. An item that failed (or was never reached) always stays, where it is, for another try.
    /// </summary>
    public IReadOnlyList<string> Remaining(DropStackMode mode, bool keep) =>
        Results.Select(r => Replacement(r.Path, r.Result, mode, keep)).OfType<string>().ToList();

    /// <summary>
    /// The whole <paramref name="stack"/> afterwards, in its own order: the items of this outcome as <see cref="Remaining"/> says,
    /// every other item (one the transfer was not handed — a missing one, one on a drive that is away) untouched.
    /// </summary>
    public IReadOnlyList<string> Updated(IReadOnlyList<string> stack, DropStackMode mode, bool keep)
    {
        var changes = new Dictionary<string, string?>();
        foreach (var (path, result) in Results) changes[DropStack.Key(path)] = Replacement(path, result, mode, keep);
        var next = new List<string>();
        foreach (var path in stack)
        {
            if (!changes.TryGetValue(DropStack.Key(path), out var replaced)) next.Add(path);
            else if (replaced != null) next.Add(replaced);
        }
        return next;
    }

    /// <summary>The items that stay marked with a reason on the card: path and plain-words sentence.</summary>
    public IReadOnlyList<(string Path, string Sentence)> Failures =>
        Results.Where(r => r.Result is Result.Failed).Select(r => (r.Path, ((Result.Failed)r.Result).Sentence)).ToList();

    /// <summary>Where an item went, by its (old) path.</summary>
    public string? ArrivalOf(string path) =>
        Results.FirstOrDefault(r => DropStack.Key(r.Path) == DropStack.Key(path) && r.Result is Result.Arrived).Result is Result.Arrived a ? a.Path : null;

    /// <summary>Where everything that arrived is now (for selecting it in the pane).</summary>
    public IReadOnlyList<string> ArrivedPaths => Results.Select(r => r.Result).OfType<Result.Arrived>().Select(a => a.Path).ToList();

    /// <summary>
    /// "Moved 4 items to Documents." · "Moved “a.txt” to Documents." · "“a.txt” is already in Documents." ·
    /// "Copied 3 items to Documents. 1 item could not be copied." · "Nothing was moved. 2 items could not be moved." ·
    /// "Moved 2 items to Documents. Cancelled: 3 items not moved." · "Cancelled: nothing was copied."
    /// </summary>
    public string Message(DropStackMode mode, string destination)
    {
        var verb = mode == DropStackMode.Move ? "Moved" : "Copied";
        var done = mode == DropStackMode.Move ? "moved" : "copied";
        var parts = new List<string>();
        if (ArrivedCount > 0)
        {
            var what = ArrivedCount == 1 ? $"“{FirstName(r => r is Result.Arrived)}”" : Formatting.ItemCount(ArrivedCount);
            parts.Add($"{verb} {what} to {destination}.");
        }
        if (AlreadyCount > 0)
            parts.Add(AlreadyCount == 1
                ? $"“{FirstName(r => r is Result.AlreadyThere)}” is already in {destination}."
                : $"{AlreadyCount} items are already in {destination}.");
        if (FailedCount > 0)
        {
            if (ArrivedCount == 0 && AlreadyCount == 0) parts.Add($"Nothing was {done}.");
            parts.Add($"{Formatting.ItemCount(FailedCount)} could not be {done}.");
        }
        if (Cancelled)
        {
            if (parts.Count == 0) parts.Add($"Cancelled: nothing was {done}.");
            else if (UntouchedCount > 0) parts.Add($"Cancelled: {Formatting.ItemCount(UntouchedCount)} not {done}.");
        }
        if (parts.Count == 0) parts.Add($"Nothing was {done}.");
        return string.Join(' ', parts);
    }

    private string FirstName(Func<Result, bool> match) =>
        Results.Where(r => match(r.Result)).Select(r => PathUtil.Name(r.Path)).FirstOrDefault() ?? "";
}

/// <summary>
/// Was a move the DROP of the stack's own drag? The stack learns what a drop did from the journal, which says only "these files
/// moved". A move is taken for the stack's drop — so that, with "Keep the stack after moving" off, its items leave the stack — only
/// when it cannot be anything else:
/// the drag is still in flight (the destination gets the drop before the source is told the drag ended), or it ended a moment ago
/// (<see cref="GraceSeconds"/>, or while the DROP's transfer is still at work) WITH a move — a cancelled drag, a copy, a shortcut
/// has no move to match; no other drag has begun since ours (<c>generation</c> still is the one our drag left: every drag that
/// starts in this app bumps it); and every file that moved is one the drag carried. Anything else (a cut and paste of the same files a
/// second later, an undo, a rename) is followed like any move: the items stay, at their new place.
/// </summary>
public sealed class DropStackDrag
{
    public const double GraceSeconds = 6;

    /// <summary>What the drag carries (<see cref="DropStack.Key"/>s).</summary>
    public IReadOnlySet<string> Keys { get; }
    /// <summary>The number of drags begun when ours had begun.</summary>
    public int Generation { get; }
    /// <summary>When the drag ended with a move (null = still in flight).</summary>
    public DateTime? EndedAt { get; private set; }
    /// <summary>The transfers (ids) that were already running when the drag began: none of them can be its drop.</summary>
    public IReadOnlySet<int> TransfersBefore { get; }
    /// <summary>The transfers that may be the drop's, fixed once the grace is over: a transfer begun later is somebody else's.</summary>
    public IReadOnlySet<int>? DropTransfers { get; private set; }

    public DropStackDrag(IEnumerable<string> carrying, int generation, IEnumerable<int>? transfersRunning = null)
    {
        Keys = carrying.Select(DropStack.Key).ToHashSet();
        Generation = generation;
        TransfersBefore = (transfersRunning ?? []).ToHashSet();
    }

    /// <summary>Is the drop's own transfer still at work? Only one begun since the drag began counts.</summary>
    public bool DropTransferRunning(IReadOnlySet<int> running) =>
        DropTransfers is { } own ? running.Overlaps(own) : running.Except(TransfersBefore).Any();

    /// <summary>The grace is over: the transfers that can be the drop's are the ones running now that began since the drag did.</summary>
    public void CloseGrace(IReadOnlySet<int> running) => DropTransfers = running.Except(TransfersBefore).ToHashSet();

    /// <summary>The drag ended; <paramref name="moved"/> = its operation was a move. False = no drop of this drag can move anything any more.</summary>
    public bool Ended(bool moved, DateTime at)
    {
        if (!moved) return false;
        EndedAt = at;
        return true;
    }

    public enum Verdict
    {
        /// <summary>The drop of this drag.</summary>
        Ours,
        /// <summary>Some other move; the drag may still drop.</summary>
        NotOurs,
        /// <summary>Too late, or another drag began since: forget the drag.</summary>
        Expired,
    }

    /// <param name="froms">Where the moved files were.</param>
    /// <param name="generation">The drag counter now.</param>
    /// <param name="transferRunning">The drop's transfer is still at work: a big drop journals its move only when it is over.</param>
    public Verdict Judge(IReadOnlyList<string> froms, DateTime now, int generation, bool transferRunning = false)
    {
        if (generation != Generation) return Verdict.Expired;
        if (EndedAt is { } ended && !transferRunning && (now - ended).TotalSeconds > GraceSeconds) return Verdict.Expired;
        var moved = froms.Select(DropStack.Key).ToHashSet();
        return moved.Count > 0 && moved.IsSubsetOf(Keys) ? Verdict.Ours : Verdict.NotOurs;
    }
}
