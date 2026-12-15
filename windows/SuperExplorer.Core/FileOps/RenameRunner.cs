namespace SuperExplorer.Core;

/// <summary>What a batch rename did. All or nothing: with a failure, <see cref="Items"/> is empty and every item has its old name again — except what <see cref="Stranded"/> names (the roll back itself was refused), which the user has to be told about.</summary>
public sealed class BatchRenameResult
{
    public List<JournalItem> Items { get; } = [];
    public List<FileOpFailure> Failures { get; } = [];
    /// <summary>Items that could not be put back: From is what it was called, To where it is now.</summary>
    public List<JournalItem> Stranded { get; } = [];
}

/// <summary>
/// Renaming several items at once, safely: a shifted series (<c>Photo 1…3</c> → <c>Photo 2…4</c>) and a swap both work, nothing is
/// ever overwritten (every step is an exclusive rename), and a step that fails takes all the earlier ones back. The items are
/// renamed one after another, whoever has a free name first — so nothing is hidden or out of place while it runs. Only a ring (two
/// items swapping names) needs one item to step aside, under a <b>visible</b> name ("a (renaming 1f3a9c2e).txt"): should the app die
/// in that instant, the file is there to be seen. Blocking: call off the UI thread.
/// </summary>
public static class RenameRunner
{
    private sealed class Pending(int index, RenamePair pair, string at, FileIdentity identity)
    {
        public int Index { get; } = index;
        public RenamePair Pair { get; } = pair;
        public string At { get; set; } = at;
        public FileIdentity Identity { get; } = identity;
    }

    private sealed class Failed(FileOpFailure failure, List<JournalItem> stranded) : Exception
    {
        public FileOpFailure Failure { get; } = failure;
        public List<JournalItem> Stranded { get; } = stranded;
    }

    /// <summary>
    /// Checked before anything is touched: each name is usable, each item stays in its folder, no item and no new name appears twice,
    /// and no item lies inside another. Pairs whose name stays are left out.
    /// </summary>
    public static BatchRenameResult Run(IReadOnlyList<RenamePair> pairs, IUndoDisk disk)
    {
        var result = new BatchRenameResult();
        var wanted = new List<RenamePair>();
        var sources = new HashSet<string>(PathUtil.Comparer);
        var targets = new HashSet<string>(PathUtil.Comparer);
        foreach (var pair in pairs.Where(p => !string.Equals(p.From, p.To, StringComparison.Ordinal)))
        {
            var name = PathUtil.Name(pair.To);
            string? refusal = null;
            if (FileNaming.Problem(name) is { } problem) refusal = FileNaming.Message(problem, name);
            else if (!PathUtil.Same(PathUtil.Parent(pair.From), PathUtil.Parent(pair.To))) refusal = "An item can only be renamed inside its folder.";
            else if (!sources.Add(PathUtil.Normalize(pair.From))) refusal = "It is in the list twice.";
            else if (!targets.Add(PathUtil.Normalize(pair.To))) refusal = $"More than one item would be called “{name}”.";
            if (refusal != null)
            {
                result.Failures.Add(new FileOpFailure(pair.From, FailureReason.Other, 0) with { Text = refusal });
                return result;
            }
            wanted.Add(pair);
        }
        if (wanted.Count == 0) return result;
        if (!BatchRename.CanRenameTogether(wanted.Select(p => p.From)))
        {
            result.Failures.Add(new FileOpFailure(wanted[0].From, FailureReason.Other, 0) with { Text = "A folder can’t be renamed together with an item inside it." });
            return result;
        }
        try
        {
            Go(wanted, disk);
            result.Items.AddRange(wanted.Select(p => new JournalItem(p.From, p.To)));
        }
        catch (Failed failed)
        {
            result.Failures.Add(failed.Failure);
            result.Stranded.AddRange(failed.Stranded);
        }
        return result;
    }

    private static void Go(List<RenamePair> wanted, IUndoDisk disk)
    {
        var pending = new List<Pending>();
        for (var index = 0; index < wanted.Count; index++)
        {
            if (disk.Identify(wanted[index].From) is not { } identity)
                throw new Failed(new FileOpFailure(wanted[index].From, FailureReason.NotFound), []);
            pending.Add(new Pending(index, wanted[index], wanted[index].From, identity));
        }

        // every step taken, to take back in reverse order
        var made = new List<(int Index, string From, string To)>();

        MoveAnswer Rename(string source, string target, out string? problem)
        {
            var answer = disk.MoveExclusive(source, target, out problem);
            if (answer != MoveAnswer.NameTaken) return answer;
            // a change of case alone names the same item on NTFS: step aside, then on
            if (PathUtil.Comparer.Equals(PathUtil.Name(source), PathUtil.Name(target)) && PathUtil.Same(PathUtil.Parent(source), PathUtil.Parent(target))
                && disk.Identify(source) is { } own && disk.Identify(target) == own)
            {
                var side = PathUtil.Combine(PathUtil.Parent(source), AsideName(PathUtil.Name(source)));
                if (disk.MoveExclusive(source, side, out problem) != MoveAnswer.Done) return MoveAnswer.Failed;
                var second = disk.MoveExclusive(side, target, out problem);
                if (second != MoveAnswer.Done) disk.MoveExclusive(side, source, out _);
                return second;
            }
            return MoveAnswer.NameTaken;
        }

        Failed Fail(Pending item, FileOpFailure failure)
        {
            var stranded = new Dictionary<int, string>();
            foreach (var step in Enumerable.Reverse(made))
            {
                if (stranded.ContainsKey(step.Index)) continue; // a later step of this item could not be taken back
                if (Rename(step.To, step.From, out _) != MoveAnswer.Done) stranded[step.Index] = step.To;
            }
            return new Failed(failure, stranded.OrderBy(s => s.Key).Select(s => new JournalItem(wanted[s.Key].From, s.Value)).ToList());
        }

        while (pending.Count > 0)
        {
            var progressed = false;
            for (var i = 0; i < pending.Count;)
            {
                var item = pending[i];
                var answer = Rename(item.At, item.Pair.To, out var problem);
                if (answer == MoveAnswer.Done)
                {
                    made.Add((item.Index, item.At, item.Pair.To));
                    pending.RemoveAt(i);
                    progressed = true;
                }
                else if (answer == MoveAnswer.NameTaken) i++; // the name is not free (yet)
                else throw Fail(item, answer == MoveAnswer.FolderMissing
                    ? new FileOpFailure(item.Pair.From, FailureReason.NotFound)
                    : new FileOpFailure(item.Pair.From, FailureReason.Other, 0) with { Text = problem });
            }
            if (progressed) continue;
            // every name that is left is occupied: by an item still waiting (a ring), or by something that is not ours
            Pending? ring = null;
            foreach (var item in pending)
            {
                var occupant = disk.Identify(item.Pair.To);
                var holder = occupant == null ? null
                    : pending.FirstOrDefault(p => p.Identity == occupant && PathUtil.Same(p.At, item.Pair.To));
                if (holder == null) throw Fail(item, new FileOpFailure(item.Pair.To, FailureReason.NameTaken));
                ring ??= holder;
            }
            if (ring == null) break;
            var aside = PathUtil.Combine(PathUtil.Parent(ring.At), AsideName(PathUtil.Name(ring.At)));
            if (disk.MoveExclusive(ring.At, aside, out var why) != MoveAnswer.Done)
                throw Fail(ring, new FileOpFailure(ring.Pair.From, FailureReason.Other, 0) with { Text = why });
            made.Add((ring.Index, ring.At, aside));
            ring.At = aside;
        }
    }

    /// <summary>"a (renaming 1f3a9c2e).txt", cut to what a file system takes.</summary>
    public static string AsideName(string name)
    {
        var mark = " (renaming " + Guid.NewGuid().ToString("N")[..8] + ")";
        var extension = Kinds.ExtensionOf(name) is { Length: > 0 } e && e.Length <= 20 ? name[^(e.Length + 1)..] : "";
        var stem = name[..^extension.Length];
        while (stem.Length + mark.Length + extension.Length > FileNaming.MaxNameLength && stem.Length > 1) stem = stem[..^1];
        return stem + mark + extension;
    }
}
