import Foundation

/// One item of an undoable operation, with what an undo needs to be safe: which item it was (`node`) and, for what the operation
/// created, what it held when the operation finished (`stamp`).
public struct UndoItem: Sendable, Equatable {
    /// Where the item was (`nil` for a new item).
    public var from: URL?
    /// Where it is now (for a trashed item: where the Trash put it, see `trashedURL`).
    public var to: URL?
    /// The item's identity, where it is *now* (`to`; for a trashed item: its place in the Trash). Updated each time an undo / redo
    /// moves it.
    public var node: FileNode?
    /// What the item held when the operation put it where it is (`FileStamp`). Taken for what an operation *created* and for what
    /// an undo put back — the items a later undo / redo would send to the Trash, which it only does while the stamp still holds.
    public var stamp: String?
    /// Where the item is in the Trash while it is there: the exact URL `FileManager.trashItem(at:resultingItemURL:)` reported
    /// when the item went. A put-back looks there first — `lstat` / `rename` on a known path need no listing of the Trash, which
    /// macOS (TCC) forbids without Full Disk Access. `nil` when the system did not say (the put-back then searches by inode).
    public var trashedURL: URL?
    /// Save As only: this item is the one the copy replaced (it went to the Trash at `trashedURL`); it is undone like a trash.
    public var replaced = false

    public init(from: URL? = nil, to: URL? = nil, node: FileNode? = nil, stamp: String? = nil, trashedURL: URL? = nil, replaced: Bool = false) {
        self.replaced = replaced
        self.from = from
        self.to = to
        self.node = node
        self.stamp = stamp
        self.trashedURL = trashedURL
    }

    /// What the journal and the follow logic are told of the item: paths only.
    var journalItem: JournalItem { JournalItem(from: from, to: to) }
}

/// A journal entry as the undo machinery keeps it: the operation, its items with their identities, and whether it is undone now.
public struct UndoRecord: Sendable, Equatable {
    public let entryID: Int
    public let op: JournalOp
    public var items: [UndoItem]
    /// `true` after an undo (so a redo is what is possible), `false` while the operation stands.
    public var undone = false

    public init(entryID: Int, op: JournalOp, items: [UndoItem], undone: Bool = false) {
        self.entryID = entryID
        self.op = op
        self.items = items
        self.undone = undone
    }

    /// The operations that put a new item at `to`: undoing them sends that item to the Trash.
    public static func creates(_ op: JournalOp) -> Bool {
        switch op {
        case .copy, .duplicate, .newFolder, .newFile, .extract, .compress, .trim, .saveAs, .receive: true
        case .move, .rename, .trash: false
        }
    }

    /// Capture what an undo will need to know — identities and stamps — right after the operation. Blocking (a stamp reads the
    /// whole of a created folder, up to `FileStamp.limit` names): call it off the main thread.
    public static func capture(_ entry: JournalEntry) -> UndoRecord {
        let items = entry.items.enumerated().map { index, item -> UndoItem in
            // Save As: what stands before the copy is what it replaced — now in the Trash, like a trashed item
            if entry.op == .saveAs, index < entry.items.count - 1 {
                return UndoItem(from: item.from, to: nil, node: item.to.flatMap(FileNode.of), stamp: nil, trashedURL: item.to, replaced: true)
            }
            switch entry.op {
            case .trash:
                // the item now sits in the Trash at `to`; that is the identity an undo looks for there
                return UndoItem(from: item.from, to: nil, node: item.to.flatMap(FileNode.of), stamp: nil, trashedURL: item.to)
            case .move, .rename:
                return UndoItem(from: item.from, to: item.to, node: item.to.flatMap(FileNode.of))
            case .copy, .duplicate, .newFolder, .newFile, .extract, .compress, .trim, .saveAs, .receive:
                return UndoItem(from: item.from, to: item.to, node: item.to.flatMap(FileNode.of), stamp: item.to.flatMap { FileStamp.of($0) })
            }
        }
        return UndoRecord(entryID: entry.id, op: entry.op, items: items)
    }
}
