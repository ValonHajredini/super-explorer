namespace SuperExplorer.Core;

/// <summary>
/// Turns a journal entry into an <see cref="UndoStep"/>: remembers WHO each item is (volume + file id) and, for created items, how
/// they were made (<see cref="FileStamp"/>). Blocking, so the app runs it off the UI thread right after the operation. Entries that
/// cannot be taken back give null: replays (an undo's own record), a delete for good, items that merged into something that was
/// already there (what is at the target is not ours alone).
/// </summary>
public static class UndoCapture
{
    public static UndoStep? Capture(JournalEntry entry, IUndoDisk disk)
    {
        if (entry.IsReplay || entry.Op == JournalOp.Delete) return null;
        var items = new List<UndoItem>();
        foreach (var journaled in entry.Items)
        {
            if (journaled.TargetExisted) continue;
            switch (entry.Op)
            {
                case JournalOp.Move or JournalOp.Rename:
                    if (journaled.From == null || journaled.To == null || disk.Identify(journaled.To) is not { } moved) continue;
                    items.Add(new UndoItem { Done = new UndoPlace(journaled.To), Undone = new UndoPlace(journaled.From), Identity = moved });
                    break;
                case JournalOp.Recycle:
                    if (journaled.From == null) continue;
                    items.Add(new UndoItem
                    {
                        Done = new UndoPlace(journaled.To, InBin: true), Undone = new UndoPlace(journaled.From),
                        Identity = journaled.To is { } bin ? disk.Identify(bin) : null,
                    });
                    break;
                default: // copy, duplicate, new folder, new file
                    if (journaled.To == null || disk.Identify(journaled.To) is not { } made) continue;
                    items.Add(new UndoItem
                    {
                        Done = new UndoPlace(journaled.To), Undone = new UndoPlace(null, InBin: true), Identity = made,
                        Stamp = FileStamp.Of(journaled.To), Source = journaled.From,
                    });
                    break;
            }
        }
        if (items.Count == 0) return null;
        return new UndoStep
        {
            Op = entry.Op, Items = items, EntryId = entry.Id,
            Kind = entry.Op switch
            {
                JournalOp.Move or JournalOp.Rename => UndoKind.Move,
                JournalOp.Recycle => UndoKind.Recycle,
                _ => UndoKind.Create,
            },
        };
    }
}
