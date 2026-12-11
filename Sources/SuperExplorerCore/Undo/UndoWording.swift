import Foundation

/// The words of undo: what Edit ▸ Undo names ("Undo Move of 3 Items"), and what the sheet says when an undo could not be done.
public enum UndoWording {
    /// The name of an operation as the Edit menu shows it after "Undo" / "Redo": `Move of “a.txt”`, `Move of 3 Items`, `Rename`,
    /// `New Folder`, `Duplicate`, `Move to Trash`. (`UndoManager.setActionName`; the system adds "Undo " / "Redo ".)
    public static func actionName(op: JournalOp, items: [JournalItem]) -> String {
        switch op {
        case .move: ofItems(String(localized: "Move"), op: op, items)
        case .copy: ofItems(String(localized: "Copy"), op: op, items)
        case .rename: String(localized: "Rename")
        case .duplicate: String(localized: "Duplicate")
        case .newFolder: String(localized: "New Folder")
        case .newFile: String(localized: "New File")
        case .trash: String(localized: "Move to Trash")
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
        case .trash: String(localized: "move to the Trash")
        }
    }

    private static func ofItems(_ verb: String, op: JournalOp, _ items: [JournalItem]) -> String {
        if items.count == 1, let name = namedURL(op: op, items[0])?.lastPathComponent {
            return String(localized: "\(verb) of “\(name)”")
        }
        return String(localized: "\(verb) of \(items.count) Items")
    }

    /// The item whose name stands for it in the wording: what the user did it to.
    static func namedURL(op: JournalOp, _ item: JournalItem) -> URL? {
        op == .rename || op == .trash ? item.from : (item.to ?? item.from)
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
