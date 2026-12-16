namespace SuperExplorer.Core;

/// <summary>
/// Takes one <see cref="UndoStep"/> back (or does it again) on the disk. Blocking: call it off the UI thread. The rules, ported from
/// the Mac app's U1 and kept:
/// items are found by <b>file identity</b> (volume + file id), never by name; nothing is ever overwritten (a taken name refuses, a
/// rename is an exclusive move); a created item (copy, duplicate, new) goes to the Recycle Bin only while its <see cref="FileStamp"/>
/// still matches; a deleted item is put back from the Recycle Bin; across drives a move is copy, check, remove (any doubt keeps the
/// original); a shifted series or a swap of names is done in two phases so it comes back whole. Never throws at the caller: every
/// refusal is a <see cref="UndoFailure"/> in plain words.
/// </summary>
public static class UndoEngine
{
    public static UndoOutcome Apply(UndoStep step, UndoDirection direction, IUndoDisk disk)
    {
        if (step.Foreign is { } foreign) return foreign.Run(direction); // a tag edit (w_40): the owner knows how
        var fromDone = direction == UndoDirection.Undo;
        var done = new List<UndoItem>();
        var failures = new List<UndoFailure>();
        var replays = new List<(JournalOp, List<JournalItem>)>();
        void Replay(JournalOp op, string? from, string? to)
        {
            var existing = replays.FirstOrDefault(r => r.Item1 == op);
            if (existing.Item2 == null) replays.Add(existing = (op, []));
            existing.Item2.Add(new JournalItem(from, to));
        }

        // where each item is now (found by identity), before anything moves
        var located = new Dictionary<UndoItem, string>();
        foreach (var item in step.Items)
        {
            var found = Locate(item, fromDone, step.Kind, disk, out var failure);
            if (found != null) located[item] = found;
            else failures.Add(failure!);
        }

        // two-phase: an item whose target is where another item of the step is now steps aside first
        var staged = new Dictionary<UndoItem, string>();
        if (step.Kind == UndoKind.Move && located.Count > 1)
        {
            var sources = located.Values.ToHashSet(PathUtil.Comparer);
            foreach (var (item, at) in located.ToList())
            {
                var target = item.At(!fromDone).Path;
                if (target == null || PathUtil.Same(target, at) || !sources.Contains(PathUtil.Normalize(target))) continue;
                var side = PathUtil.Combine(PathUtil.Parent(at), PathUtil.Name(at) + " (undo " + Guid.NewGuid().ToString("N")[..8] + ")");
                if (disk.MoveExclusive(at, side, out _) == MoveAnswer.Done) staged[item] = side;
            }
        }

        foreach (var item in step.Items)
        {
            if (!located.TryGetValue(item, out var at)) continue;
            var current = staged.GetValueOrDefault(item, at);
            var failure = One(step, item, current, at, fromDone, disk, out var from, out var to, out var op);
            if (failure != null)
            {
                // a staged item that could not go on goes back where it was
                if (staged.ContainsKey(item)) disk.MoveExclusive(current, at, out _);
                failures.Add(failure);
                continue;
            }
            done.Add(item);
            Replay(op, from, to);
        }
        return new UndoOutcome(done, failures, replays.Select(r => (r.Item1, (IReadOnlyList<JournalItem>)r.Item2)).ToList());
    }

    /// <summary>Where the item is now, or why it is not there.</summary>
    private static string? Locate(UndoItem item, bool fromDone, UndoKind kind, IUndoDisk disk, out UndoFailure? failure)
    {
        failure = null;
        var place = item.At(fromDone);
        var other = item.At(!fromDone);
        var named = place.Path ?? other.Path ?? "";
        if (place.InBin)
        {
            var original = other.Path ?? named;
            if (disk.FindInBin(place.Path, original, item.Identity) is { } inBin) return inBin;
            failure = new UndoFailure(original, UndoFailureReason.NotInBin, "");
            return null;
        }
        var path = place.Path!;
        var id = disk.Identify(path);
        if (id != null && (item.Identity == null || id == item.Identity)) return path;
        // not there, or somebody else is: look for the item itself next to where it was left
        if (item.Identity is { } identity && disk.FindByIdentity(identity, PathUtil.Parent(path)) is { } renamed) return renamed;
        failure = new UndoFailure(path, id == null ? UndoFailureReason.Gone : UndoFailureReason.Replaced, "");
        return null;
    }

    private static UndoFailure? One(UndoStep step, UndoItem item, string current, string original, bool fromDone, IUndoDisk disk,
        out string? from, out string? to, out JournalOp op)
    {
        from = original;
        to = null;
        op = JournalOp.Move;
        var target = item.At(!fromDone);
        if (target.InBin)
        {
            // a created item goes to the bin only while it is as it was made
            if (step.Kind == UndoKind.Create && item.Stamp != null && FileStamp.Of(current) != item.Stamp)
                return new UndoFailure(original, UndoFailureReason.ChangedSince, "");
            var problem = disk.Trash(current, out var bin);
            if (problem != null) return new UndoFailure(original, UndoFailureReason.Failed, problem);
            item.Set(!fromDone, new UndoPlace(bin, true));
            if (bin != null && disk.Identify(bin) is { } moved) item.Identity = moved;
            op = JournalOp.Recycle;
            to = bin;
            return null;
        }

        var destination = target.Path!;
        var parent = PathUtil.Parent(destination);
        if (!PathUtil.IsRoot(parent) && !disk.Exists(parent)) return new UndoFailure(destination, UndoFailureReason.FolderMissing, "");
        var sameSpot = PathUtil.Same(current, destination);
        if (disk.Exists(destination) && !sameSpot) return new UndoFailure(destination, UndoFailureReason.NameTaken, "");
        if (string.Equals(current, destination, StringComparison.Ordinal)) { to = destination; return null; }

        if (item.At(fromDone).InBin)
        {
            var problem = disk.Restore(current, destination, out var notInBin);
            if (problem != null) return new UndoFailure(destination, notInBin ? UndoFailureReason.NotInBin : UndoFailureReason.Failed, problem);
        }
        else
        {
            var answer = disk.MoveExclusive(current, destination, out var problem);
            if (answer == MoveAnswer.OtherDrive)
            {
                problem = disk.MoveAcrossDrives(current, destination);
                answer = problem == null ? MoveAnswer.Done : MoveAnswer.Failed;
            }
            switch (answer)
            {
                case MoveAnswer.NameTaken: return new UndoFailure(destination, UndoFailureReason.NameTaken, "");
                case MoveAnswer.FolderMissing: return new UndoFailure(destination, UndoFailureReason.FolderMissing, "");
                case MoveAnswer.Failed: return new UndoFailure(destination, UndoFailureReason.Failed, problem ?? "");
            }
        }

        // who is at the target now: the same item (a move keeps its id; a copy across drives is a new one)
        var after = disk.Identify(destination);
        if (after == null) return new UndoFailure(destination, UndoFailureReason.Failed, $"“{PathUtil.Name(destination)}” couldn’t be checked after it was put back.");
        if (item.Identity is { } was && after.Value.Volume == was.Volume && after != was)
            return new UndoFailure(destination, UndoFailureReason.Replaced, "");
        item.Identity = after;
        op = step.Op == JournalOp.Rename ? JournalOp.Rename : JournalOp.Move;
        to = destination;
        return null;
    }
}
