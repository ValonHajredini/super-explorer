namespace SuperExplorer.Core;

/// <summary>The words of Edit ▸ Undo / Redo and of the sentences that say why a step could not be taken back. Explorer's own wording.</summary>
public static class UndoWording
{
    /// <summary>"Move of “a.txt”", "Copy of 3 items", "Rename", "New folder", "Delete".</summary>
    public static string Action(UndoStep step)
    {
        if (step.Foreign != null) return step.Foreign.Wording;
        var count = step.Items.Count;
        string Of(string noun)
        {
            if (count == 1)
            {
                // the item the user acted on: a duplicate and a copy name their original
                var item = step.Items[0];
                var name = step.Op is JournalOp.Copy or JournalOp.Duplicate or JournalOp.Extract ? OriginalName(item) : item.Name;
                return $"{noun} of “{name}”";
            }
            return $"{noun} of {count} items";
        }
        return step.Op switch
        {
            JournalOp.Move => Of("Move"),
            JournalOp.Rename => count == 1 ? "Rename" : $"Rename of {count} items",
            JournalOp.Copy => Of("Copy"),
            JournalOp.Duplicate => Of("Duplicate"),
            JournalOp.Compress => Of("Compress"),
            JournalOp.Extract => Of("Extract"),
            JournalOp.Receive => Of("Receive"),
            JournalOp.NewFolder => count == 1 ? "New folder" : $"New folder × {count}",
            JournalOp.NewFile => count == 1 ? "New file" : $"New file × {count}",
            JournalOp.Recycle => count == 1 ? "Delete" : $"Delete of {count} items",
            _ => "Change",
        };
    }

    private static string OriginalName(UndoItem item) => item.Source is { } source ? PathUtil.Name(source) : item.Name;

    public static string UndoTitle(UndoStep? step) => step == null ? "Undo" : "Undo " + Action(step);
    public static string RedoTitle(UndoStep? step) => step == null ? "Redo" : "Redo " + Action(step);

    /// <summary>One sentence for a failure, plain words: what could not be done and why.</summary>
    public static string Sentence(UndoFailure failure)
    {
        var name = PathUtil.Name(failure.Path);
        var where = PathUtil.Parent(failure.Path);
        return failure.Reason switch
        {
            UndoFailureReason.Gone => $"“{name}” is no longer there, so it can’t be put back.",
            UndoFailureReason.Replaced => $"“{name}” has been replaced by another item since, so it was left alone.",
            UndoFailureReason.ChangedSince => failure.Message.Length > 0 ? failure.Message : $"“{name}” has changed since it was made, so it was left alone.",
            UndoFailureReason.NameTaken => $"There is already an item named “{name}” in “{PathUtil.Name(where)}”.",
            UndoFailureReason.FolderMissing => $"The folder “{PathUtil.Name(where)}” no longer exists.",
            UndoFailureReason.NotInBin => $"“{name}” is no longer in the Recycle Bin.",
            _ => string.IsNullOrEmpty(failure.Message) ? $"“{name}” couldn’t be handled." : failure.Message,
        };
    }

    /// <summary>The title of the dialog: "Couldn’t undo the move of “a.txt”."</summary>
    public static string Title(UndoDirection direction, UndoStep step)
    {
        var action = Action(step);
        var lower = char.ToLowerInvariant(action[0]) + action[1..];
        return direction == UndoDirection.Undo ? $"Couldn’t undo the {lower}." : $"Couldn’t redo the {lower}.";
    }
}
