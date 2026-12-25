import AppKit
import SuperExplorerCore

/// Watches one window's panes for a folder that vanished under them (R1; Hap's `features/vanished`): deleted, or renamed / moved
/// by something other than Super Explorer. The listing says `ENOENT` (or `ENOTDIR`: a file took the name); after a short settle the
/// pane steps to where the folder went — a rename in place is found by file identity, and followed like one of the app's own (U1's
/// rules: path, history and selection) — or to the nearest folder above it that still exists, the dead places dropped from its
/// history, and a small notice says so.
///
/// **The settle is what keeps this and the app's own moves apart.** Renames, moves and trashes done HERE tell their panes through the
/// file journal (U1's follow-moves) in the same breath, so by the time the settle is over the pane is no longer on the dead path and
/// is left alone. Only a change from outside is still on the dead path after 600 ms. The one operation of the app that takes longer
/// than a breath is a MOVE TO ANOTHER DISK (copy, then delete the originals, then the journal) — and its undo or redo: while a move
/// transfer or an undo step runs nothing steps away — the settle starts over until the operation, its journal entry included, is done.
final class VanishedHostController: NSViewController {
    /// When each folder that had come back was last re-read (a folder that stats fine yet lists as gone must not reload for ever).
    private static var revived: [String: Date] = [:]
    /// Every host's counters, for the test driver.
    private static let live = NSHashTable<VanishedHostController>.weakObjects()

    private struct Settling {
        var path: URL
        var task: Task<Void, Never>
    }

    let context: WindowContext
    private let notice = VanishedNoticeController()
    private var loop: ObservationLoop?
    private var settling: [PaneID: Settling] = [:]
    /// Who each pane's folder, and those above it, were while they were there — a rename leaves the inode.
    private var identities: [PaneID: (path: URL, known: [String: FileIdentity])] = [:]
    private var identityAsked: [PaneID: URL] = [:]
    /// How many times a pane was stepped away (the test driver).
    private(set) var steps = 0
    /// How many times a folder's identity was read (the test driver: a folder that came back is asked about again).
    private(set) var identityReads = 0
    /// How many times a step was put off because the app itself was moving files (the test driver).
    private(set) var heldForMoves = 0

    init(context: WindowContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
        Self.live.add(self)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        addChild(notice)
        view = notice.view
        loop = ObservationLoop { [weak self] in self?.scan() }
    }

    isolated deinit {
        loop?.cancel()
        for entry in settling.values { entry.task.cancel() }
    }

    /// Another feature's message in `context`'s window, in this notice (K2: the folder chosen for new windows is gone).
    static func show(_ message: String, in context: WindowContext) {
        live.allObjects.first { $0.context === context }?.notice.show(message)
    }

    // MARK: watching

    private func scan() {
        let model = context.model
        for pane in model.state.tabs.flatMap(\.panes) {
            switch model.paneEntries(pane.id).loadState {
            case .failed:
                let posix = AppServices.shared.directories.cached(pane.path)?.failurePosix
                if FolderErrors.isGone(posix) { arm(pane) } else { disarm(pane.id) }
            case .loaded:
                // it listed as gone and is back before the settle ended: the folder at this path may be another one now
                if settling[pane.id]?.path == pane.path { forgetIdentity(of: pane.id) }
                disarm(pane.id)
                rememberIdentity(of: pane)
            case .loading:
                // a pane that moved on is not waiting for the folder it left
                if settling[pane.id]?.path != pane.path { disarm(pane.id) }
            }
        }
        // panes that were closed
        let alive = Set(model.state.tabs.flatMap(\.panes).map(\.id))
        for id in settling.keys where !alive.contains(id) { disarm(id) }
        for id in identityAsked.keys where !alive.contains(id) { forgetIdentity(of: id) }
    }

    private func arm(_ pane: PaneState) {
        if settling[pane.id]?.path == pane.path { return }
        arm(pane.id, on: pane.path, after: AtHomeEnvironment.current.settleMilliseconds)
    }

    /// Look at `path` again for the pane in `milliseconds` (whoever waited for the pane before is replaced).
    private func arm(_ paneID: PaneID, on path: URL, after milliseconds: Int) {
        settling[paneID]?.task.cancel()
        settling[paneID] = Settling(
            path: path,
            task: Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(milliseconds))
                guard !Task.isCancelled else { return }
                await self?.stepAway(paneID, from: path)
            })
    }

    private func disarm(_ id: PaneID) {
        settling.removeValue(forKey: id)?.task.cancel()
    }

    /// Ask (off the main thread) who the pane's folder is, once per folder the pane shows.
    private func rememberIdentity(of pane: PaneState) {
        if identities[pane.id]?.path == pane.path || identityAsked[pane.id] == pane.path { return }
        identityAsked[pane.id] = pane.path
        let path = pane.path
        let id = pane.id
        Task { [weak self] in
            let known = await Self.identities(of: path)
            guard !known.isEmpty, let self else { return }
            // the pane went on, or the folder was forgotten and asked about again meanwhile: this answer is nobody's
            guard self.identityAsked[id] == path else { return }
            self.identities[id] = (path, known)
            self.identityReads += 1
        }
    }

    private func forgetIdentity(of id: PaneID) {
        identities[id] = nil
        identityAsked[id] = nil
    }

    // MARK: stepping away

    private func stepAway(_ paneID: PaneID, from path: URL) async {
        settling[paneID] = nil
        // the app's own move or trash told the pane first (U1), or the user went somewhere else: leave it alone
        guard context.model.pane(paneID)?.path == path else { return }

        // the listing is the one that said "gone": a pane whose folder lists again (or fails another way) has nothing to step away from
        guard case .failed = context.model.paneEntries(paneID).loadState,
            FolderErrors.isGone(AppServices.shared.directories.cached(path)?.failurePosix)
        else { return }

        // the app itself is moving files to another disk: the originals go one by one, and only when all are gone does the journal
        // tell the panes where they went (U1). Stepping now would take the pane out of the folder that is about to be followed.
        // The same goes for ⌘Z / ⇧⌘Z of such a move: the undo copies back, deletes, and only then replays the journal.
        if Self.appIsMovingFiles {
            heldForMoves += 1
            arm(paneID, on: path, after: AtHomeEnvironment.current.settleMilliseconds)
            return
        }

        switch await Self.lookAt(path) {
        case .folder:
            // it is back: an undo, a volume that mounted, a folder REPLACED at the same path (an editor's atomic save, `git checkout`).
            // The pane stays; its listing is read afresh, or it would keep saying "no longer exists" — once in a while, not for ever:
            // a folder that was re-read a moment ago is looked at again when its turn comes (never dropped: a build that replaces
            // its output folder twice in a row would leave the pane on "no longer exists" beside a folder that is there).
            let now = Date()
            Self.revived = Self.revived.filter { now.timeIntervalSince($0.value) * 1000 < Double(VanishedFolder.reviveAgainMilliseconds) }
            if let last = Self.revived[path.path] {
                let left = Double(VanishedFolder.reviveAgainMilliseconds) - now.timeIntervalSince(last) * 1000
                arm(paneID, on: path, after: max(1, Int(left.rounded(.up))))
                return
            }
            Self.revived[path.path] = now
            // a folder REPLACED at the path is not the one remembered: ask again who it is once it lists, or a later rename of the
            // new folder could not be followed
            forgetIdentity(of: paneID)
            AppServices.shared.directories.refresh(path)
            return
        case .unreadable:
            return  // not gone: the pane says why itself (Features/Access)
        case .gone:
            break
        }

        let environment = AppServices.shared.environment
        let identity = identity(known: path)
        let mountRoots = SessionSanitizer.mountRoots + [environment.volumesDir].compactMap { $0 }
        let resolution = await Self.resolve(path, identity: identity, home: environment.home, mountRoots: mountRoots)
        // what a rename took where: the pane's own folder, or one above it — this pane's folder went along then
        var rename = resolution.moved.map { PathMove(from: path, to: $0) }
        let above = VanishedFolder.goneFolder(path, above: resolution.ancestor)
        if rename == nil, above.path != path.path, let known = self.identity(known: above),
            let moved = await Self.renamed(known, in: resolution.ancestor)
        {
            rename = PathMove(from: above, to: moved)
        }

        // the world moved on while the disk was asked: only if a pane of this window still shows the dead folder
        let model = context.model
        let before = model.state.tabs.flatMap(\.panes)
        guard before.contains(where: { $0.path == path }) else { return }
        // a delete names the folder that went (the pane may have been deep inside it)
        let gone = VanishedFolder.goneFolder(path, above: resolution.ancestor)
        if let rename {
            // renamed: the same folder under another name. Whatever else the app remembers by its path goes along first — its view and
            // order, its "Open here" apps, the setups saved in it, the folder new windows open in: they stayed behind, and the folder came
            // back without them (X28). The panes follow it the way they follow the app's own renames (U1): what they show, their
            // history (Back still leads into it) and their selection point at the new name — never a navigation
            FollowMoves.shared.announce(moves: [rename], except: "panes")
            model.followMoves([rename])
        } else if PathUtil.isInside(path, of: resolution.ancestor) {
            // deleted, with everything in it: every pane of this window inside the dead tree goes to the folder above it, and the
            // dead places leave their histories — Back never leads into one, and two entries that became one folder are one
            // (what the panes do when the app itself trashes a folder, U1)
            model.followTrashed([gone])
        } else {
            // the disk it was on is gone: home, in place of the dead entry
            for pane in before where pane.path == path { model.navigate(pane.id, to: resolution.target, replace: true) }
        }
        let after = model.state.tabs.flatMap(\.panes)
        steps += after.filter { pane in before.first { $0.id == pane.id }?.path != pane.path }.count
        // a rename is "Followed “A” to “B”"
        notice.show(VanishedFolder.message(for: rename?.from ?? gone, moved: rename?.to))
    }

    /// Who the folder at `url` was, when any pane of this window saw it there, or was in it.
    private func identity(known url: URL) -> FileIdentity? {
        identities.values.lazy.compactMap { $0.known[url.path] }.first
    }

    /// Is the app itself in the middle of an operation that takes originals away before its journal entry says where they went?
    /// A move transfer (to another disk: copy, delete, then the journal) or an undo / redo step (the same, backwards).
    private static var appIsMovingFiles: Bool {
        TransferCenter.shared.transfers.contains { $0.kind == .move } || FileUndo.shared.isBusy
    }

    private enum Look { case folder, gone, unreadable }

    /// What is at `path` now: a folder again, nothing (or a file), or something that cannot be looked at (not gone).
    @concurrent
    private static func lookAt(_ path: URL) async -> Look {
        var info = stat()
        if stat(path.path, &info) == 0 { return (info.st_mode & S_IFMT) == S_IFDIR ? .folder : .gone }
        return FolderErrors.isGone(errno) ? .gone : .unreadable
    }

    @concurrent
    private static func resolve(_ path: URL, identity: FileIdentity?, home: URL, mountRoots: [URL]) async -> VanishedFolder.Resolution {
        VanishedFolder.resolve(path, identity: identity, home: home, mountRoots: mountRoots)
    }

    @concurrent
    private static func renamed(_ identity: FileIdentity, in ancestor: URL) async -> URL? {
        VanishedFolder.renamedFolder(identity, in: ancestor)
    }

    @concurrent
    private static func identities(of path: URL) async -> [String: FileIdentity] { VanishedFolder.identities(of: path) }

    // MARK: test driver

    static var testState: [String: Any] {
        let hosts = live.allObjects
        return [
            "steps": hosts.map(\.steps).reduce(0, +),
            "settling": hosts.flatMap { $0.settling.values.map(\.path.path) },
            // the folders whose identity is known: a rename of one of them can be followed
            "identified": hosts.flatMap { $0.identities.values.map(\.path.path) },
            "identityReads": hosts.map(\.identityReads).reduce(0, +),
            "heldForMoves": hosts.map(\.heldForMoves).reduce(0, +),
            "notices": hosts.flatMap(\.notice.shownMessages),
            "noticeOnScreen": hosts.compactMap(\.notice.current),
        ]
    }
}
