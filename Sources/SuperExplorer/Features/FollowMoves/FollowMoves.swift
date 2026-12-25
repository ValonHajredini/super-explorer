import Foundation
import SuperExplorerCore

/// The seam for "everything that remembers a path follows a moved, renamed or trashed folder" (Hap's E2.5 `follow.ts`).
///
/// Every file operation ends with `journal.record(…)`. `FollowMovesFeature` listens to the journal and, for each entry that moved or
/// renamed items — **including the replay of an undo or redo** — calls every registered `onMoves` handler with the `PathMove`s
/// (`from` → `to`); for an entry that sent items to the Trash it calls every `onTrashed` handler with where they were. A store that
/// keeps paths adds ONE line in its own feature's `register(in:)`, never a line in somebody else's file:
///
///     FollowMoves.shared.register("groups") { moves in GroupsStore.shared.rebase(moves) }
///
/// and rebases what it holds with the pure helper `PathRebase.rebase(url, moves)` (SuperExplorerCore: one move applies, the innermost
/// wins, a name that merely starts the same is not inside). Handlers run on the main thread, in registration order, right after the
/// operation landed on disk. Already wired (by `FollowMovesFeature`): every window's panes, their history and selection
/// (`BrowserModel.followMoves`; a pane inside a trashed folder goes to its parent and ends a search it had open there,
/// `BrowserModel.followTrashed`), the view remembered per folder (`FolderViewStore.followMoves`), the sort and columns remembered
/// per folder (`ListSettingsStore.followMoves`), folder groups (`GroupsStore`) and the launcher sets (`LauncherStore`).
/// A folder that was renamed by somebody else while a pane showed it, or something in it, is announced the same way (R1, `Features/Vanished`).
@MainActor
final class FollowMoves {
    static let shared = FollowMoves()

    typealias MovesHandler = @MainActor ([PathMove]) -> Void
    typealias TrashHandler = @MainActor ([URL]) -> Void

    private var moveHandlers: [(id: String, run: MovesHandler)] = []
    private var trashHandlers: [(id: String, run: TrashHandler)] = []

    /// Follow moves and renames. `id` is unique (a second registration with the same id replaces the first), prefix it with your feature.
    func register(_ id: String, onMoves: @escaping MovesHandler) {
        moveHandlers.removeAll { $0.id == id }
        moveHandlers.append((id, onMoves))
    }

    /// Follow items going to the Trash (`trashed` = where they were).
    func register(_ id: String, onTrashed: @escaping TrashHandler) {
        trashHandlers.removeAll { $0.id == id }
        trashHandlers.append((id, onTrashed))
    }

    /// The ids registered, in order (the test driver reports them).
    var registeredIDs: [String] { (moveHandlers.map(\.id) + trashHandlers.map(\.id)).reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }

    /// Tell every store that `moves` happened. `FollowMovesFeature` does it for the journal, and R1 for a folder that somebody else renamed
    /// (`except`: the panes, which each window moves by itself, with a word about it). A story that moves items some other way should record
    /// in the journal instead. Stores must not mind hearing of the same move twice: two windows may each notice it.
    func announce(moves: [PathMove], except: String? = nil) {
        guard !moves.isEmpty else { return }
        for handler in moveHandlers where handler.id != except { handler.run(moves) }
    }

    func announce(trashed: [URL]) {
        guard !trashed.isEmpty else { return }
        for handler in trashHandlers { handler.run(trashed) }
    }

    /// What one journal entry means for paths.
    func follow(_ entry: JournalEntry) {
        announce(moves: PathRebase.moves(of: entry))
        announce(trashed: PathRebase.trashed(of: entry))
    }
}

extension FileJournal {
    /// Hear every entry the journal records (on the main thread, in order). The observer lives for the whole run. A feature that
    /// only reacts to file operations (undo, follow-moves) subscribes here instead of handling `Notification`s itself.
    static func observe(_ handler: @escaping @MainActor (JournalEntry) -> Void) {
        NotificationCenter.default.addObserver(forName: didRecord, object: nil, queue: .main) { note in
            // `Notification` is not `Sendable`, but this closure runs on the main queue and nothing else touches it
            nonisolated(unsafe) let note = note
            MainActor.assumeIsolated { if let entry = note.journalEntry { handler(entry) } }
        }
    }
}
