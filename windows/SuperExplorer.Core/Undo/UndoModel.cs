namespace SuperExplorer.Core;

public enum UndoDirection { Undo, Redo }

/// <summary>How a step changes things: items move between two places, are made and unmade, or go to the Recycle Bin and come back.</summary>
public enum UndoKind
{
    /// <summary>Move and rename: <see cref="UndoItem.Done"/> is where it went, <see cref="UndoItem.Undone"/> where it was.</summary>
    Move,
    /// <summary>Copy, duplicate and new items: undone = in the Recycle Bin, and only while the item is as it was made.</summary>
    Create,
    /// <summary>Delete to the Recycle Bin: done = in the bin, undone = back where it was.</summary>
    Recycle,
}

/// <summary>One place an item can be: a path, or the Recycle Bin (where <see cref="Path"/> is the bin's own name for it, when it is known).</summary>
public sealed record UndoPlace(string? Path, bool InBin = false);

/// <summary>One item of a step. Found by <see cref="Identity"/> (volume + file id), never by its name.</summary>
public sealed class UndoItem
{
    public required UndoPlace Done { get; set; }
    public required UndoPlace Undone { get; set; }
    public FileIdentity? Identity { get; set; }
    /// <summary>Of a created item, how it was made (<see cref="FileStamp"/>); null = not checked.</summary>
    public string? Stamp { get; set; }

    public UndoPlace At(bool done) => done ? Done : Undone;
    public void Set(bool done, UndoPlace place) { if (done) Done = place; else Undone = place; }
    /// <summary>Of a copy, duplicate: the original it was made from (for the words only).</summary>
    public string? Source { get; set; }
    /// <summary>A path to name the item by in sentences.</summary>
    public string Name => PathUtil.Name(Done.Path ?? Undone.Path ?? "");
}

/// <summary>One thing the user did that Undo can take back, and Redo do again. <see cref="IsDone"/> says which of the two is next.</summary>
public sealed class UndoStep
{
    public required JournalOp Op { get; init; }
    public required UndoKind Kind { get; init; }
    public required List<UndoItem> Items { get; set; }
    /// <summary>The journal entry it was made from.</summary>
    public int EntryId { get; init; }
    /// <summary>True: the operation stands (Undo is next). False: it was undone (Redo is next).</summary>
    public bool IsDone { get; set; } = true;
    /// <summary>A step another feature owns (a tag edit): what it is called in Edit ▸ Undo, and how it is taken back and done again. Null for a file operation.</summary>
    public ForeignUndo? Foreign { get; init; }
}

/// <summary>An undo step that is not a file operation (w_40: tags). <see cref="Run"/> blocks: it runs off the UI thread.</summary>
public sealed record ForeignUndo(string Wording, Func<UndoDirection, UndoOutcome> Run);

public enum UndoFailureReason
{
    /// <summary>The item is not where it was left: it was moved, deleted or replaced by something else.</summary>
    Gone,
    Replaced,
    /// <summary>A created item was changed after it was made: it is left alone.</summary>
    ChangedSince,
    NameTaken,
    FolderMissing,
    /// <summary>The Recycle Bin no longer holds it (emptied, or the item was restored by hand).</summary>
    NotInBin,
    Failed,
}

/// <summary>An item that could not be taken back, in words. <see cref="MayPass"/>: asking again later may work (a taken name, a missing folder).</summary>
public sealed record UndoFailure(string Path, UndoFailureReason Reason, string Message)
{
    public bool MayPass => Reason is UndoFailureReason.NameTaken or UndoFailureReason.FolderMissing or UndoFailureReason.Failed;
}

/// <summary>What an undo or redo did. <see cref="Replays"/> are for the journal (record each with <c>isReplay: true</c>).</summary>
public sealed record UndoOutcome(
    IReadOnlyList<UndoItem> Done, IReadOnlyList<UndoFailure> Failures, IReadOnlyList<(JournalOp Op, IReadOnlyList<JournalItem> Items)> Replays)
{
    /// <summary>Nothing was done and nothing can be later: the step is dropped.</summary>
    public bool IsStale => Done.Count == 0 && Failures.Count > 0 && Failures.All(f => !f.MayPass);
    /// <summary>Nothing was done, but it may work later: the history stays as it was.</summary>
    public bool Retry => Done.Count == 0 && Failures.Any(f => f.MayPass);
    /// <summary>Where the done items are now.</summary>
    public IReadOnlyList<string> Arrivals(UndoDirection direction) =>
        Done.Select(i => i.At(direction == UndoDirection.Redo).Path).OfType<string>().ToList();
}
