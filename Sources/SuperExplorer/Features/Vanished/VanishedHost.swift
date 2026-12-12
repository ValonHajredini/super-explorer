import AppKit
import SuperExplorerCore

/// Watches one window's panes for a folder that vanished under them (R1; Hap's `features/vanished`): deleted, or renamed / moved
/// by something other than Super Explorer. The listing says `ENOENT` (or `ENOTDIR`: a file took the name); after a short settle the
/// pane steps to where the folder went — a rename in place is found by file identity — or to the nearest folder above it that still
/// exists, replacing its history entry, and a small notice says so.
///
/// **The settle is what keeps this and the app's own moves apart.** Renames, moves and trashes done HERE tell their panes through the
/// file journal (U1's follow-moves) in the same breath, so by the time the settle is over the pane is no longer on the dead path and
/// is left alone. Only a change from outside is still on the dead path after 600 ms.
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
    /// Who each pane's folder was while it was there — a rename leaves the inode.
    private var identities: [PaneID: (path: URL, identity: FileIdentity)] = [:]
    private var identityAsked: [PaneID: URL] = [:]
    /// How many times a pane was stepped away (the test driver).
    private(set) var steps = 0
    /// How many times a folder's identity was read (the test driver: a folder that came back is asked about again).
    private(set) var identityReads = 0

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
    }

    private func arm(_ pane: PaneState) {
        if let waiting = settling[pane.id] {
            if waiting.path == pane.path { return }
            waiting.task.cancel()
        }
        let paneID = pane.id
        let path = pane.path
        let milliseconds = AtHomeEnvironment.current.settleMilliseconds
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
            guard let identity = await Self.identity(of: path), let self else { return }
            // the pane went on, or the folder was forgotten and asked about again meanwhile: this answer is nobody's
            guard self.identityAsked[id] == path else { return }
            self.identities[id] = (path, identity)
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

        switch await Self.lookAt(path) {
        case .folder:
            // it is back: an undo, a volume that mounted, a folder REPLACED at the same path (an editor's atomic save, `git checkout`).
            // The pane stays; its listing is read afresh, or it would keep saying "no longer exists" — once in a while, not for ever.
            let last = Self.revived[path.path] ?? .distantPast
            guard Date().timeIntervalSince(last) * 1000 >= Double(VanishedFolder.reviveAgainMilliseconds) else { return }
            Self.revived[path.path] = Date()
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
        let identity = identities[paneID].flatMap { $0.path == path ? $0.identity : nil }
        let mountRoots = SessionSanitizer.mountRoots + [environment.volumesDir].compactMap { $0 }
        let resolution = await Self.resolve(path, identity: identity, home: environment.home, mountRoots: mountRoots)

        // the world moved on while the disk was asked: every pane of this window that still shows the dead folder goes
        let panes = context.model.state.tabs.flatMap(\.panes).filter { $0.path == path }
        guard !panes.isEmpty else { return }
        for pane in panes { context.model.navigate(pane.id, to: resolution.target, replace: true) }
        steps += panes.count
        // a rename is "Followed “A” to “B”"; a delete names the folder that went (the pane may have been deep inside it)
        let said = resolution.moved == nil ? VanishedFolder.goneFolder(path, above: resolution.ancestor) : path
        notice.show(VanishedFolder.message(for: said, moved: resolution.moved))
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
    private static func identity(of path: URL) async -> FileIdentity? { FileIdentity.of(at: path) }

    // MARK: test driver

    static var testState: [String: Any] {
        let hosts = live.allObjects
        return [
            "steps": hosts.map(\.steps).reduce(0, +),
            "settling": hosts.flatMap { $0.settling.values.map(\.path.path) },
            // the folders whose identity is known: a rename of one of them can be followed
            "identified": hosts.flatMap { $0.identities.values.map(\.path.path) },
            "identityReads": hosts.map(\.identityReads).reduce(0, +),
            "notices": hosts.flatMap(\.notice.shownMessages),
            "noticeOnScreen": hosts.compactMap(\.notice.current),
        ]
    }
}
