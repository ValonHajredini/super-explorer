namespace SuperExplorer.Core;

/// <summary>What an operation did to files (the kinds of <see cref="FileJournal"/> entries).</summary>
public enum JournalOp
{
    Copy, Move, Rename,
    /// <summary>Copies made next to their originals (Duplicate, and pasting into the folder the items are in).</summary>
    Duplicate,
    NewFolder, NewFile,
    /// <summary>
    /// Sent to the Recycle Bin: <c>To</c> is where the bin put it, what a put-back needs; null when Windows did not say.
    /// </summary>
    Recycle,
    /// <summary>A ZIP made of items: <c>From</c> is null, <c>To</c> the archive (creating, like a new file).</summary>
    Compress,
    /// <summary>An archive unpacked into a new folder: <c>From</c> the archive, <c>To</c> the folder (creating).</summary>
    Extract,
    /// <summary>
    /// Files that arrived over the network (Super Drop), all the top-level items of one transfer as ONE step: <c>From</c> is null,
    /// <c>To</c> each item that landed (creating, like a new file). Undo sends them to the Recycle Bin while their stamps hold.
    /// </summary>
    Receive,
    /// <summary>Deleted for good: nothing can bring it back, <c>To</c> is null.</summary>
    Delete,
    /// <summary>Only the kind of an undo step made by the tags (w_40): a tag edit is no file operation and is never journaled.</summary>
    Tags,
}

/// <summary>
/// One item an operation touched: where it was (<see cref="From"/>, null for a new item) and where it is now (<see cref="To"/>).
/// <see cref="TargetExisted"/>: something was already there and was replaced or merged into, so whoever reverses the step (undo)
/// must NOT treat what is at <see cref="To"/> as made by this operation alone.
/// </summary>
public sealed record JournalItem(string? From, string? To, bool TargetExisted = false);

public sealed record JournalEntry(int Id, JournalOp Op, IReadOnlyList<JournalItem> Items, DateTime Time, bool IsReplay);

/// <summary>
/// Every operation that moves, copies, renames, creates or removes files ends here, once. Undo and "follow moved folders" are
/// built on <see cref="Recorded"/>. In memory, the last <see cref="Kept"/> entries.
/// </summary>
public sealed class FileJournal
{
    public const int Kept = 200;
    private readonly List<JournalEntry> entries = [];
    private int last;

    /// <summary>Raised on the thread that recorded.</summary>
    public event Action<JournalEntry>? Recorded;

    public IReadOnlyList<JournalEntry> Entries => entries;

    /// <summary>Null (and nothing announced) when no item was touched. <paramref name="isReplay"/>: an undo / redo of an earlier entry.</summary>
    public JournalEntry? Record(JournalOp op, IReadOnlyList<JournalItem> items, bool isReplay = false)
    {
        if (items.Count == 0) return null;
        var entry = new JournalEntry(++last, op, items.ToArray(), DateTime.UtcNow, isReplay);
        entries.Add(entry);
        if (entries.Count > Kept) entries.RemoveAt(0);
        Recorded?.Invoke(entry);
        return entry;
    }
}
