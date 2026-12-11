import AppKit
import Observation
import SuperExplorerCore

/// Every group of every folder — one store for the app, so every window and tab shows the same ones. Kept in settings namespace
/// `groups` (`GroupFile`); the rules are `GroupBook` (Core). A group is a way of SHOWING folders: nothing here touches the disk
/// except looking the folders up again.
///
/// **Following the disk.** Each folder carries a file-ID bookmark (made right after it joined, off the main thread), so a folder
/// that was renamed or moved by anybody — this app, the Finder, a shell — is still the same member, and one that was deleted drops
/// out — and since a bookmark looks the path up first, its recorded file ID makes sure a NEW folder that took the old name is never
/// taken for ours (`GroupBookmarks.resolve`). `refresh(in:)` looks the folders up again: the groups of one folder when its listing
/// changes (the strip listens while it is on screen), all of them when the app comes forward, a disk comes or goes, and after a change. Moves and renames made inside the app are folded in at once from
/// the `FileJournal` (so the folder never flashes back into the list), trashes the same way.
@Observable
final class GroupsStore {
    static let shared = GroupsStore()

    private(set) var book = GroupBook()
    /// Whether `groups.json` was written (the test state reports it).
    private(set) var hasSavedFile = false
    /// How many look-ups ran (the test state reports it: a quiet app looks nothing up).
    private(set) var refreshCount = 0
    /// `GroupBook.key`s of the folders groups live in that the last look-up could not find and no folder of the group led to (a
    /// disk that is not connected): the sidebar dims those groups, the way Favorites dims a pin that is away.
    private(set) var awayParents = Set<String>()

    var groups: [FolderGroup] { book.groups }

    @ObservationIgnored private var started = false
    @ObservationIgnored private var refreshing = false
    /// What the next look-up pass covers: every group, or only the groups living in these folders (`GroupBook.key`s).
    @ObservationIgnored private var queuedAll = false
    @ObservationIgnored private var queuedParents = Set<String>()
    /// What the lists' filter last saw (`GroupBook.hidingSignature`): only a change of it makes every pane filter again.
    @ObservationIgnored private var hiding: [String: Set<String>] = [:]

    private init() {}

    // MARK: start

    /// Load the saved groups and start following the disk. Idempotent; called once at launch by `GroupsFeature`.
    func start() {
        guard !started else { return }
        started = true
        let file: GroupFile? = AppServices.shared.settings.get("groups")
        book = GroupBook(restoring: file)
        hiding = book.hidingSignature
        hasSavedFile = file != nil
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await GroupsStore.shared.refresh() }
        }
        // a disk that comes or goes: the groups on it come back (or wait for it)
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in await GroupsStore.shared.refresh() }
            }
        }
        // inside the app a move, a rename or a trash is known the moment it happened (the folder must not flash back into the list
        // while a bookmark is being resolved); U1's `FollowMoves` takes this over when it lands
        // (the entry is taken out of the note here, as a Sendable value: the note itself must not cross into the main actor, and
        // `Notification.journalEntry` / `FileJournal.entryKey` are main-actor isolated — "entry" is that key)
        center.addObserver(forName: FileJournal.didRecord, object: nil, queue: .main) { note in
            guard let entry = note.userInfo?["entry"] as? JournalEntry else { return }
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

    /// Look the folders up again (off the main thread) and fold in what moved and what is gone: every group, or with `parent` only
    /// the groups living in that folder (its listing changed — the strip asks — so a busy folder never makes every group of the app
    /// be looked at). Coalesced: what is asked for while a pass runs makes exactly one more pass, a beat later.
    func refresh(in parent: String? = nil) async {
        guard started, !book.groups.isEmpty else { return }
        if let parent { queuedParents.insert(GroupBook.key(parent)) } else { queuedAll = true }
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        var again = false
        while queuedAll || !queuedParents.isEmpty {
            if again { try? await Task.sleep(for: .milliseconds(250)) }  // a folder that changes all the time is looked at a few times a second
            again = true
            let all = queuedAll
            let parents = queuedParents
            queuedAll = false
            queuedParents = []
            let groups = all ? book.groups : book.groups.filter { parents.contains(GroupBook.key($0.parent)) }
            guard !groups.isEmpty else { continue }
            let answers = await Self.lookUp(groups)
            refreshCount += 1
            var away = all ? Set<String>() : awayParents.subtracting(groups.map { GroupBook.key($0.parent) })
            if book.apply(answers) {
                GroupsWindowState.pruneOpen(keeping: Set(book.groups.map(\.id)))
                changed(lookUp: false)
            }
            // what is still missing after the book followed its folders (a moved parent is not missing any more)
            let living = Set(book.groups.map { GroupBook.key($0.parent) })
            away.formUnion(answers.missingParents.intersection(living))
            if away != awayParents { awayParents = away }
        }
    }

    /// Is this group's folder away (its disk is not connected, or it is gone and none of its folders led anywhere)?
    func isAway(_ group: FolderGroup) -> Bool { awayParents.contains(GroupBook.key(group.parent)) }

    @concurrent
    private nonisolated static func lookUp(_ groups: [FolderGroup]) async -> GroupLookup {
        GroupBookmarks.lookUp(groups)
    }

    // MARK: saving

    private func changed(lookUp: Bool = true) {
        // every list of a folder with a group in it shows (or stops showing) the folders it holds — only when that changed: a new
        // name, colour or bookmark must not make every pane (a folder of 100,000 files among them) filter and sort again
        let signature = book.hidingSignature
        if signature != hiding {
            hiding = signature
            NotificationCenter.default.post(name: PaneEntries.filtersDidChange, object: nil)
        }
        do {
            try AppServices.shared.settings.set("groups", book.file)
            hasSavedFile = true
        } catch {
            NSLog("groups: could not save: \(error)")
        }
        if lookUp { Task { await refresh() } }  // bookmarks for what is new
    }
}
