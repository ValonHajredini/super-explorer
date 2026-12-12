import Foundation
import SuperExplorerCore

/// The seam every later story that cares about file changes hangs on (Hap's `journal.record`). **Every operation that moves,
/// copies, renames, creates or trashes files ends with `record(op, items)`**; the journal keeps the entry and posts ONE
/// notification, `FileJournal.didRecord`, with the `JournalEntry` in `userInfo["entry"]`.
///
/// - U1 (undo) reads `entries` / listens, and records the replay of an undo with `isReplay: true` so it never becomes undoable itself.
/// - "Follow moved folders" listens and rebases panes / favorites for `.move` and `.rename` items (`from` → `to`).
/// - TR1 (the transfers card) wraps the copy engine (`CopyEngine`) and uses the same entries for "what finished".
///
/// A new file operation in the app must call `record` — nothing else needs to change for those stories to see it. In memory only;
/// the last `capacity` entries are kept.
final class FileJournal {
    /// Posted (on the main thread) once per recorded entry; `object` is the journal, `userInfo["entry"]` the `JournalEntry`.
    static let didRecord = Notification.Name("SuperExplorer.FileJournal.didRecord")
    nonisolated static let entryKey = "entry"

    let capacity: Int
    private(set) var entries: [JournalEntry] = []
    private var counter = 0

    init(capacity: Int = 200) { self.capacity = capacity }

    /// Record what an operation did. Empty `items` records nothing (an operation that changed nothing is not an event).
    @discardableResult
    func record(_ op: JournalOp, items: [JournalItem], isReplay: Bool = false) -> JournalEntry? {
        guard !items.isEmpty else { return nil }
        counter += 1
        let entry = JournalEntry(id: counter, op: op, items: items, isReplay: isReplay)
        entries.append(entry)
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
        NotificationCenter.default.post(name: Self.didRecord, object: self, userInfo: [Self.entryKey: entry])
        return entry
    }

    /// The most recent entry, if any.
    var last: JournalEntry? { entries.last }
}

extension Notification {
    /// The `JournalEntry` of a `FileJournal.didRecord` notification.
    nonisolated var journalEntry: JournalEntry? { userInfo?[FileJournal.entryKey] as? JournalEntry }
}
