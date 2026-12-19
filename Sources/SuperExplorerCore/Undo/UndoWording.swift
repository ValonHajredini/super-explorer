import Foundation

/// The words of undo: what Edit ▸ Undo names ("Undo Move of 3 Items"), and what the sheet says when an undo could not be done.
public enum UndoWording {
    /// The name of an operation as the Edit menu shows it after "Undo" / "Redo" — **Finder's own wording on this macOS** (read from
    /// Finder's `LocalizableMerged.strings`: "Undo Move of “^1”" / "Undo Move of ^0 Items", "Undo Copy of …", "Undo Duplicate of …",
    /// "Undo New Folder", "Undo Rename"): `Move of “a.txt”`, `Move of 3 Items`, `Copy of “a.txt”`, `Duplicate of “a.txt”` (the item
    /// that was duplicated, not the copy: "a copy.txt" is the duplicate OF "a.txt"), `Rename`, `New Folder`. Moving to the Trash is a
    /// **move** in Finder ("Undo Move of “a.txt”"), so it is one here; Finder has no New File, ours follows New Folder.
    /// (`UndoManager.setActionName`; the system adds "Undo " / "Redo ".)
    public static func actionName(op: JournalOp, items: [JournalItem]) -> String {
        switch op {
        case .move, .trash: ofItems(String(localized: "Move"), op: op, items)
        case .copy: ofItems(String(localized: "Copy"), op: op, items)
        // a batch rename is one step: "Undo Rename of 4 Items"
        case .rename: items.count > 1 ? ofItems(String(localized: "Rename"), op: op, items) : String(localized: "Rename")
        case .duplicate: ofItems(String(localized: "Duplicate"), op: op, items)
        case .newFolder: String(localized: "New Folder")
        case .newFile: String(localized: "New File")
        case .extract: ofItems(String(localized: "Extract"), op: op, items)
        case .compress: ofItems(String(localized: "Compress"), op: op, items)
        case .trim: ofItems(String(localized: "Trim"), op: op, items)
        // one item, or one item and what it replaced: the menu says what the user did, as for New Folder
        case .saveAs: String(localized: "Save As")
        case .receive: ofItems(String(localized: "Receive"), op: op, items)
        }
    }

    /// The operation in a sentence ("move of “a.txt”", "rename", "move to the Trash"): what "Couldn’t undo …" names.
    public static func sentenceName(op: JournalOp, items: [JournalItem]) -> String {
        switch op {
        case .move: ofItems(String(localized: "move"), op: op, items)
        case .copy: ofItems(String(localized: "copy"), op: op, items)
        default: plainName(op: op)
        }
    }

    /// The operation without its subject ("move", "rename", "move to the Trash").
    public static func plainName(op: JournalOp) -> String {
        switch op {
        case .move: String(localized: "move")
        case .copy: String(localized: "copy")
        case .rename: String(localized: "rename")
        case .duplicate: String(localized: "duplicate")
        case .newFolder: String(localized: "new folder")
        case .newFile: String(localized: "new file")
        case .extract: String(localized: "extract")
        case .compress: String(localized: "compress")
        case .trim: String(localized: "trim")
        case .saveAs: String(localized: "Save As")
        case .receive: String(localized: "receive")
        case .trash: String(localized: "move to the Trash")
        }
    }

    private static func ofItems(_ verb: String, op: JournalOp, _ items: [JournalItem]) -> String {
        if items.count == 1, let name = namedURL(op: op, items[0])?.lastPathComponent {
            return String(localized: "\(verb) of “\(name)”")
        }
        return String(localized: "\(verb) of \(items.count) Items")
    }

    /// The item whose name stands for it in the wording: what the user did it to — the original of a copy or duplicate (whose
    /// copy may be "a 2.txt" / "a copy.txt"), a trashed item as it was named before the Trash renamed it.
    static func namedURL(op: JournalOp, _ item: JournalItem) -> URL? {
        item.from ?? item.to
    }

    /// "“a.txt”" or "3 items" — the subject of a sentence about `urls`.
    static func subject(_ names: [String]) -> String {
        names.count == 1 ? "“\(names[0])”" : String(localized: "\(names.count) items")
    }

    // MARK: when an undo could not be done

    /// What the sheet says about a finished attempt: `nil` when everything was done cleanly (nothing to say — Finder is silent too).
    /// `total` = items the entry had, `done` = items that were done.
    public static func alert(
        direction: UndoDirection, op: JournalOp, items: [JournalItem], done: Int, failures: [UndoFailure]
    ) -> (title: String, detail: String)? {
        guard !failures.isEmpty else { return nil }
        let verb = direction == .undo ? String(localized: "undo") : String(localized: "redo")
        let past = direction == .undo ? String(localized: "Undid") : String(localized: "Redid")
        let detail = reasons(of: failures)
        if done == 0 {
            return (String(localized: "Couldn’t \(verb) the \(sentenceName(op: op, items: items))."), detail)
        }
        if done < items.count {
            // a Save As that replaced something is two steps, not two items the user picked
            if op == .saveAs { return (String(localized: "\(past) only part of the \(plainName(op: op))."), detail) }
            return (String(localized: "\(past) the \(plainName(op: op)) for \(done) of \(items.count) items."), detail)
        }
        return (String(localized: "\(past) the \(sentenceName(op: op, items: items)), with a warning."), detail)
    }

    /// The distinct sentences of `failures`, one per line (the same reason for many items is said once).
    static func reasons(of failures: [UndoFailure]) -> String {
        var seen: [String] = []
        for failure in failures where !seen.contains(failure.sentence) { seen.append(failure.sentence) }
        return seen.joined(separator: "\n")
    }
}
