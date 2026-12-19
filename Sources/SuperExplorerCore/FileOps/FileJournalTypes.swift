import Foundation

/// What an operation did to files (the kinds of `FileJournal` entries).
public enum JournalOp: String, Sendable, Equatable, CaseIterable {
    /// Items copied to another folder (paste, ⌘C ⌘V).
    case copy
    /// Items moved to another folder (⌘X ⌘V, ⌥⌘V, a drag).
    case move
    /// One item given another name in its folder.
    case rename
    /// Items copied next to themselves (⌘D).
    case duplicate
    /// A new empty folder (`from` is nil).
    case newFolder
    /// A new empty file (`from` is nil).
    case newFile
    /// Items moved to the Trash: `from` is where an item was, `to` where the Trash put it (what a put-back needs).
    case trash
    /// An archive unpacked into a new folder next to it (P4): `from` is the archive, `to` the folder that appeared. Like a duplicate it
    /// *creates* an item, so undoing it sends that folder to the Trash while it still holds what the extraction made.
    case extract
    /// Items archived into a new ZIP next to them (I2): `from` is nil, `to` the archive. It creates an item, like a duplicate.
    case compress
    /// A video trimmed into a copy next to it (X18): `from` is the original, `to` the copy. It creates an item, like a duplicate: undoing it
    /// sends the copy to the Trash.
    case trim
    /// Save As (SV1): a copy of one item under a chosen name and place. The LAST item is the copy (`from` the original, `to` where it
    /// was saved); an item before it is what the copy replaced (`from` where it was, `to` where the Trash put it), so that one ⌘Z
    /// removes the copy AND puts the replaced item back.
    case saveAs
    /// A file that arrived over Super Drop (NB2): `from` is nil, `to` the file in Downloads. It creates an item, like a new file: undoing
    /// it sends the file to the Trash while it still holds what arrived.
    case receive
}

/// One item an operation touched: where it was (`from`, nil for a new item) and where it is now (`to`).
public struct JournalItem: Sendable, Equatable, Hashable {
    public var from: URL?
    public var to: URL?

    public init(from: URL?, to: URL?) {
        self.from = from
        self.to = to
    }
}

/// One thing that happened: an operation and every item it touched. Undo (U1), "follow moved folders" and the transfers card (TR1)
/// are built on a list of these.
public struct JournalEntry: Sendable, Equatable, Identifiable {
    /// 1, 2, 3 … in the order they were recorded; never reused within a run.
    public let id: Int
    public let op: JournalOp
    public let items: [JournalItem]
    public let date: Date
    /// The entry is the replay of an earlier one (an undo / redo): it must not become undoable itself.
    public let isReplay: Bool

    public init(id: Int, op: JournalOp, items: [JournalItem], date: Date = Date(), isReplay: Bool = false) {
        self.id = id
        self.op = op
        self.items = items
        self.date = date
        self.isReplay = isReplay
    }
}
