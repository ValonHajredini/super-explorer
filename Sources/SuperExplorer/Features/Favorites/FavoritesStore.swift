import AppKit
import Observation
import SuperExplorerCore

/// The sidebar's Favorites: what the user pinned (or the five defaults until they change something), kept in settings
/// namespace `favorites` and found again by bookmark after a move or rename. One store for the app — every window shows it.
///
/// - The defaults are shown, not saved: only a change the user makes writes `favorites.json` (an unreadable file also
///   shows the defaults and is left alone until then).
/// - A pin whose folder is gone stays, dimmed (`isMissing`); the Trash does not count as a place.
/// - Looking pins up again (`refresh`) runs off the main thread: when the app comes forward and every 2 s while it is
///   active with a window on screen (no timer at all otherwise), so a folder renamed in a shell shows its new name within a moment.
@Observable
final class FavoritesStore {
    static let shared = FavoritesStore()

    struct Pin: Identifiable, Equatable {
        let id: String
        let path: String
        let title: String
        let symbol: String
        let isMissing: Bool
        var url: URL { PathUtil.url(path) }
    }

    private(set) var pins: [Pin] = []
    /// Nothing the user changed yet: the list is the defaults and nothing is saved.
    private(set) var isDefault = true
    /// Whether `favorites.json` was written (the test state reports it).
    private(set) var hasSavedFile = false

    @ObservationIgnored private var folders = PinnedFolders()
    @ObservationIgnored private var missing = Set<String>()
    @ObservationIgnored private var started = false
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var refreshAgain = false
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var home: URL { AppServices.shared.environment.home }

    private init() {}

    // MARK: start

    /// Load the list and start following the folders. Idempotent; called once at launch by `FavoritesFeature`.
    func start() {
        guard !started else { return }
        started = true
        let services = AppServices.shared
        let file: FavoritesFile? = services.settings.get("favorites")
        if let restored = PinnedFolders.restored(from: file) {
            folders = restored
            isDefault = false
            hasSavedFile = true
        } else {
            folders = PinnedFolders.defaults(home: services.environment.home)
            isDefault = true
        }
        // nothing touches the disk here (a pin on a hung network share must not stall the launch): the first `refresh` below
        // looks every folder up off the main thread and dims the ones that are gone
        publish()
        Task { await refresh() }
        // looking the pins up every 2 s is only worth it while somebody can see the sidebar: the timer exists while the app is
        // in front with a window on screen, and not at all otherwise (no wakeups for a hidden or minimised app)
        let center = NotificationCenter.default
        for name in [
            NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
            NSApplication.didChangeOcclusionStateNotification,
        ] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.updatePolling() }
            }
        }
        updatePolling()
    }

    private func updatePolling() {
        // an e2e app is never the active one (it must not steal the focus), so it always follows
        let wanted = AppServices.shared.environment.isE2E || (NSApp.isActive && NSApp.occlusionState.contains(.visible))
        if wanted, timer == nil {
            let timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                Task { @MainActor in await self?.refresh() }
            }
            timer.tolerance = 0.5
            self.timer = timer
            Task { await refresh() }  // what changed while nobody was looking
        } else if !wanted, let timer {
            timer.invalidate()
            self.timer = nil
        }
    }

    // MARK: asking

    /// The list as it is now.
    var pinned: PinnedFolders { folders }

    func isPinned(_ url: URL) -> Bool { folders.contains(url.path) }

    /// Is at least one of these folders not pinned yet? (No file system access: what menus ask while they validate.)
    func hasUnpinned(_ urls: [URL]) -> Bool { !folders.unpinned(urls.map { $0.path }).isEmpty }

    func pin(forPath path: String) -> Pin? {
        let key = PinnedFolders.key(path)
        return pins.first { $0.id == key }
    }

    /// The folders among `urls` that could be pinned: directories on disk, not packages, not pinned yet.
    func pinnable(_ urls: [URL]) -> [URL] {
        let candidates = urls.filter { FavoriteBookmarks.isFolder($0.path) && !Packages.isPackageName($0.lastPathComponent) }
        let fresh = Set(folders.unpinned(candidates.map { $0.path }).map { PinnedFolders.key($0) })
        var seen = Set<String>()
        return candidates.filter { fresh.contains(PinnedFolders.key($0.path)) && seen.insert(PinnedFolders.key($0.path)).inserted }
    }

    // MARK: changing

    /// Pin the folders among `urls` at `slot` (nil = the end). Returns the ones that went in.
    @discardableResult
    func add(_ urls: [URL], at slot: Int? = nil) -> [URL] {
        let wanted = pinnable(urls)
        guard !wanted.isEmpty else { return [] }
        leaveDefaults()
        folders.add(wanted.map(\.path), at: slot)
        changed()
        return wanted
    }

    /// Pin folders that were looked at already (the Finder import), at the end. Nothing here touches the disk.
    func importFolders(_ wanted: [PinnedFolder]) {
        leaveDefaults()
        guard !folders.append(wanted).isEmpty else { return }
        changed()
    }

    func remove(_ path: String) {
        leaveDefaults()
        guard folders.remove(path) else { return }
        missing.remove(PinnedFolders.key(path))
        changed()
    }

    func move(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        leaveDefaults()
        guard folders.move(fromOffsets: offsets, toOffset: destination) else { return }
        changed()
    }

    private func leaveDefaults() { isDefault = false }

    private func changed() {
        publish()
        save()
        Task { await self.refresh() }  // bookmarks for what is new
    }

    // MARK: following the disk

    /// Look every pin up again (off the main thread) and fold in what moved, what is gone and what is back.
    func refresh() async {
        guard started else { return }
        if refreshing {
            refreshAgain = true  // the list changed while a pass was running: one more pass picks the change up
            return
        }
        refreshing = true
        defer { refreshing = false }
        repeat {
            refreshAgain = false
            let resolutions = await Self.resolve(folders.items)
            let result = folders.applying(resolutions)
            let missingChanged = result.missing != missing
            folders = result.folders
            missing = result.missing
            if result.changed || missingChanged { publish() }
            if result.changed, !isDefault { save() }
        } while refreshAgain
    }

    @concurrent
    private nonisolated static func resolve(_ pins: [PinnedFolder]) async -> [String: PinResolution] {
        FavoriteBookmarks.resolveAll(pins)
    }

    // MARK: publishing and saving

    private func publish() {
        let home = self.home
        let next = folders.items.map { item in
            Pin(
                id: item.key, path: item.path, title: item.title, symbol: SidebarSymbols.folder(item.path, home: home),
                isMissing: missing.contains(item.key))
        }
        if next != pins { pins = next }
    }

    private func save() {
        guard !isDefault else { return }
        do {
            try AppServices.shared.settings.set("favorites", folders.file)
            hasSavedFile = true
        } catch {
            NSLog("favorites: could not save: \(error)")
        }
    }
}
