import AppKit
import Observation
import SuperExplorerCore

/// Every group of every folder — one store for the app, so every window and tab shows the same ones. Kept in settings namespace
/// `groups` (`GroupFile`); the rules are `GroupBook` (Core). A group is a way of SHOWING folders: nothing here touches the disk
/// except looking the folders up again.
///
/// **Following the disk.** Each folder carries a file-ID bookmark (made right after it joined, off the main thread), so a folder
/// that was renamed or moved by anybody — this app, the Finder, a shell — is still the same member, and one that was deleted drops
/// out. `refresh()` looks every folder up again: when the folder a group lives in changes on disk (the strip listens while it is on
/// screen), when the app comes forward, and when a group opens. Moves and renames made inside the app are folded in at once from
/// the `FileJournal` (so the folder never flashes back into the list), trashes the same way.
@Observable
final class GroupsStore {
    static let shared = GroupsStore()

    private(set) var book = GroupBook()
    /// Whether `groups.json` was written (the test state reports it).
    private(set) var hasSavedFile = false
    /// How many look-ups ran (the test state reports it: a quiet app looks nothing up).
    private(set) var refreshCount = 0

    var groups: [FolderGroup] { book.groups }

    @ObservationIgnored private var started = false
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var refreshAgain = false

    private init() {}

    // MARK: start

    /// Load the saved groups and start following the disk. Idempotent; called once at launch by `GroupsFeature`.
    func start() {
        guard !started else { return }
        started = true
        let file: GroupFile? = AppServices.shared.settings.get("groups")
        book = GroupBook(restoring: file)
        hasSavedFile = file != nil
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await GroupsStore.shared.refresh() }
        }
        // inside the app a move, a rename or a trash is known the moment it happened (the folder must not flash back into the list
        // while a bookmark is being resolved); U1's `FollowMoves` takes this over when it lands
        center.addObserver(forName: FileJournal.didRecord, object: nil, queue: .main) { note in
            guard let entry = note.journalEntry else { return }
            MainActor.assumeIsolated { GroupsStore.shared.follow(entry) }
        }
        Task { await refresh() }
    }

    // MARK: asking

    func group(_ id: String) -> FolderGroup? { book.group(id) }

    /// The groups the pane's folder shows above its list (none while its view is not one that shows them).
    func groups(in folder: URL) -> [FolderGroup] { book.groups(in: folder.path) }

    // MARK: changing

    /// Make a group in `parent` holding `folders` (their bookmarks follow). Returns it.
    @discardableResult
    func create(name: String? = nil, parent: URL, folders: [URL]) -> FolderGroup {
        let id = "grp-" + UUID().uuidString.prefix(8).lowercased()
        let made = book.create(
            id: id, name: name ?? book.uniqueName(in: parent.path), color: book.suggestedColor(in: parent.path), parent: parent.path,
            folders: folders.map(\.path))
        changed()
        return made
    }

    func rename(_ id: String, to name: String) { if book.rename(id, to: name) { changed() } }
    func recolor(_ id: String, to color: GroupColor) { if book.recolor(id, to: color) { changed() } }
    func setShowInSidebar(_ id: String, _ show: Bool) { if book.setShowInSidebar(id, show) { changed() } }

    /// Put folders in a group (they leave any other group that held them). Returns the paths that were new to it.
    @discardableResult
    func add(_ urls: [URL], to id: String) -> [String] {
        let added = book.addFolders(id, urls.map { GroupFolder(path: $0.path) })
        if !added.isEmpty { changed() }
        return added
    }

    func remove(_ url: URL, from id: String) { if book.removeFolder(id, path: url.path) { changed() } }

    func ungroup(_ id: String) {
        if book.ungroup(id) {
            GroupsWindowState.groupGone(id)
            changed()
        }
    }

    // MARK: following moves

    /// What a journal entry means for the groups: a move or rename carries every path under it, a trash lets go.
    private func follow(_ entry: JournalEntry) {
        switch entry.op {
        case .move, .rename:
            followMoves(entry.items.compactMap { item in item.from.flatMap { from in item.to.map { (from.path, $0.path) } } })
        case .trash:
            let gone = entry.items.compactMap { $0.from?.path }
            if book.forget(trashed: gone) {
                GroupsWindowState.pruneOpen(keeping: Set(book.groups.map(\.id)))
                changed()
            }
        default: break
        }
    }

    /// Folders went `from` → `to` (a move or rename: everything under them follows; the innermost move wins). `FollowMoves` (U1) calls
    /// it once it is on main; until then `follow(_:)` does, from the journal.
    func followMoves(_ moves: [(from: String, to: String)]) {
        guard !moves.isEmpty else { return }
        if book.rebase({ GroupMoves.rebase($0, moves) }) { changed() }
    }

    // MARK: following the disk

    /// Look every folder up again (off the main thread) and fold in what moved and what is gone. Coalesced: a call while a pass
    /// runs makes exactly one more pass.
    func refresh() async {
        guard started, !book.groups.isEmpty else { return }
        if refreshing {
            refreshAgain = true
            return
        }
        refreshing = true
        defer { refreshing = false }
        repeat {
            if refreshAgain { try? await Task.sleep(for: .milliseconds(250)) }  // a folder that changes all the time is looked at a few times a second
            refreshAgain = false
            let answers = await Self.lookUp(book)
            refreshCount += 1
            if book.apply(answers) {
                GroupsWindowState.pruneOpen(keeping: Set(book.groups.map(\.id)))
                changed(lookUp: false)
            }
        } while refreshAgain
    }

    @concurrent
    private nonisolated static func lookUp(_ book: GroupBook) async -> [String: GroupFolderResolution] {
        GroupBookmarks.resolveAll(book)
    }

    // MARK: saving

    private func changed(lookUp: Bool = true) {
        // every list of a folder with a group in it shows (or stops showing) the folders it holds
        NotificationCenter.default.post(name: PaneEntries.filtersDidChange, object: nil)
        do {
            try AppServices.shared.settings.set("groups", book.file)
            hasSavedFile = true
        } catch {
            NSLog("groups: could not save: \(error)")
        }
        if lookUp { Task { await refresh() } }  // bookmarks for what is new
    }
}
