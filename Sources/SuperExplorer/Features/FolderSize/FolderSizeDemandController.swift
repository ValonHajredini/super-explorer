import AppKit
import SuperExplorerCore

/// Tells the store what ONE window wants measured, and keeps the window's disk card pointed at the right folder. Installed as a hidden
/// `overlays` contribution (the one per-window hook the registry offers, like `FolderMemoryController`).
///
/// - **The selection (always):** the folders the active pane has selected (the first 200) and the folder the disk card names — the one
///   selected folder, else the pane's own. Without a selection the status bar says nothing about folders; this is what makes
///   "1 selected (3.2 GB)", the card and the preview fill in on their own.
/// - **The rows on screen (View ▸ Show Folder Sizes):** the folders of every list pane that are on screen, and — when the list is sorted
///   by Size — the rest of its folders too, because an off-screen folder may belong on top.
/// - **Where to watch:** the pane's folder (a recursive FSEvents stream), so a folder that changes is measured again.
///
/// A window that is not on screen (a background tab, a minimised window) wants nothing: its walks stop, and come back with it.
final class FolderSizeDemandController: NSViewController {
    private weak var context: WindowContext?
    private let owner: String
    private let state: FolderSizeWindowState
    private var loop: ObservationLoop?
    private var observers: [NSObjectProtocol] = []
    private var refreshScheduled = false
    /// The panes this window gave the store rows for (so a closed pane's demand is withdrawn).
    private var paneOwners = Set<String>()
    private var wasShowing = false

    init(context: WindowContext) {
        self.context = context
        self.owner = "window-\(UInt(bitPattern: ObjectIdentifier(context).hashValue))"
        self.state = FolderSizeWindowState.state(for: context)
        super.init(nibName: nil, bundle: nil)
        FolderSizeCoordinator.shared.register(self)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// The hidden view: it only says when it gets a window (the controller's own `viewDidAppear` is not called for a hidden child).
    private final class HostView: NSView {
        var windowChanged: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            windowChanged?(window)
        }
    }

    override func loadView() {
        let host = HostView()
        host.isHidden = true  // never in the way of a click
        host.windowChanged = { [weak self] window in self?.attach(to: window) }
        view = host
        loop = ObservationLoop { [weak self] in self?.refresh() }
        observers.append(
            NotificationCenter.default.addObserver(forName: ListViewHooks.visibleRowsDidChange, object: nil, queue: .main) { [weak self] _ in
                // (the rows matter only while the list shows folder sizes: no work per scroll otherwise)
                MainActor.assumeIsolated { if FolderSizeSettings.shared.showInList { self?.refreshSoon() } }
            })
    }

    private var windowObservers: [NSObjectProtocol] = []
    private var showing: [NSKeyValueObservation] = []

    private func attach(to window: NSWindow?) {
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers = []
        showing = window?.observeShown { [weak self] in self?.refreshSoon() } ?? []
        guard let window else { return }
        // a window that is minimised or brought back, a tab that comes forward: what it wants changes with it
        let center = NotificationCenter.default
        for name in [
            NSWindow.didBecomeMainNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
            NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification,
        ] {
            windowObservers.append(
                center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refreshSoon() }
                })
        }
        windowObservers.append(
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.withdraw() }
            })
        refreshSoon()
    }

    isolated deinit {
        loop?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        let store = FolderSizeStore.shared
        let owners = paneOwners
        let mine = owner
        Task { @MainActor in
            store.removeOwner(mine)
            for pane in owners { store.removeOwner(pane) }
        }
    }

    private func refreshSoon() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        Task { @MainActor [weak self] in
            self?.refreshScheduled = false
            self?.refresh()
        }
    }

    /// The tab shows (a locked screen or a window behind another still counts: it is not minimised, not closed and no tab in the background).
    private var isShowing: Bool { view.window?.isShown == true }

    /// Withdraw everything this window wanted (it is closing, or it is not on screen).
    private func withdraw() {
        let store = FolderSizeStore.shared
        store.removeOwner(owner)
        for pane in paneOwners { store.removeOwner(pane) }
        paneOwners = []
        wasShowing = false
    }

    /// The folders among the first 4,000 selected items — looked up once per selection and listing, not again on every scroll (an
    /// unchanged selection is the same array, which compares in O(1)).
    private var selectionCache: (version: Int, selection: [URL], folders: [URL])?

    private func foldersAmong(_ selection: [URL], in listed: PaneEntries, of pane: PaneID) -> [URL] {
        let entries = listed.entries  // (read on a cache hit too: the observation loop must follow it)
        // ⌘A (as many selected as listed): every folder there is, from the list's own cache — no URL is compared or looked up, also
        // while a re-sort has the selection in another order than the rows
        if selection.count == entries.count { return foldersOf(pane: pane, listed, skippingRoots: false, mounts: []).urls }
        if let hit = selectionCache, hit.version == listed.entriesVersion, hit.selection == selection { return hit.folders }
        // (the row index of a big list is built in the background once something is selected; with nothing selected it is not
        // touched, or this would build it on the main thread)
        let index = listed.index
        var folders: [URL] = []
        for url in selection.prefix(4_000) {
            guard let row = index.row(of: url), row < entries.count, entries[row].hasMeasurableSize else { continue }
            folders.append(url)
        }
        selectionCache = (listed.entriesVersion, selection, folders)
        return folders
    }

    /// Every folder of a list in display order, and the row of each — rebuilt only when the list's entries are other ones.
    private var folderCache: [PaneID: (version: Int, skipping: Bool, urls: [URL], rows: [Int])] = [:]

    private func foldersOf(pane: PaneID, _ listed: PaneEntries, skippingRoots: Bool, mounts: [String]) -> (urls: [URL], rows: [Int]) {
        let version = listed.entriesVersion
        if let hit = folderCache[pane], hit.version == version, hit.skipping == skippingRoots { return (hit.urls, hit.rows) }
        let (urls, rows) = FolderSizeRanking.measurableFolders(in: listed.entries, skippingRootsOf: skippingRoots ? mounts : nil)
        folderCache[pane] = (version, skippingRoots, urls, rows)
        return (urls, rows)
    }

    /// Binary search: how many of the ascending `rows` are before `row`.
    private static func firstIndex(in rows: [Int], atOrAfter row: Int) -> Int {
        var low = 0, high = rows.count
        while low < high {
            let mid = (low + high) / 2
            if rows[mid] < row { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// A list of this window is sorted by Size with sizes on: answers coming in re-sort it (`FolderSizeCoordinator`).
    /// How many entries the sorted list has (the re-sort's pace follows it).
    private(set) var sortedListCount = 0
    private(set) var sortsBySize = false
    /// More folders are selected than are measured at once: as answers come in, the next ones take their place.
    private(set) var selectionIsTruncated = false

    /// The store has new answers.
    func answersChanged() {
        if selectionIsTruncated { refreshSoon() }
    }

    // MARK: what the window wants

    /// Runs now, whenever something it reads changes (the active pane, its listing, the setting, the volumes) and when the list scrolls.
    private func refresh() {
        guard let context else { return }
        let model = context.model
        let showInList = FolderSizeSettings.shared.showInList
        let active = model.activePane
        let volumes = VolumesStore.shared.volumes  // the volumes' roots are never measured on their own
        let store = FolderSizeStore.shared

        // ---- the selection and the disk card's folder ----
        let paneEntries = model.paneEntries(active.id)
        let entries = paneEntries.entries
        let selection = active.selection
        var selectedEntry: FileEntry?
        var selectedFolders: [URL] = []
        if !selection.isEmpty {
            if selection.count == 1, let row = paneEntries.index.row(of: selection[0]), row < entries.count { selectedEntry = entries[row] }
            if selection.count > 1 { selectedFolders = foldersAmong(selection, in: paneEntries, of: active.id) }
        }
        // more folders than are measured at once: the ones without a fresh answer first
        selectionIsTruncated = selectedFolders.count > FolderSizePolicy.selectionLimit
        if selectionIsTruncated {
            selectedFolders = Array(
                selectedFolders.lazy.filter { store.result(of: $0)?.isStale ?? true }.prefix(FolderSizePolicy.selectionLimit))
        }
        let target = FolderSizePolicy.target(paneFolder: active.path, selectedEntry: selectedEntry)
        let mounts = volumes.flatMap(\.mountPaths)
        let manualOnly = FolderSizePolicy.isManualOnly(target.url, mounts: mounts)
        let cardVolume = VolumeList.volume(for: active.path.path, in: volumes)
        let sameVolume = VolumeList.volume(for: target.url.path, in: volumes)?.path == cardVolume?.path
        state.update(target: target, manualOnly: manualOnly, onCardVolume: sameVolume)

        // everything above was read so the observation loop follows it; a window nobody can see wants nothing measured
        guard isShowing else {
            if wasShowing || !paneOwners.isEmpty { withdraw() }
            return
        }
        wasShowing = true

        var demand = FolderSizePolicy.selectionDemand(target: target.url, selectedFolders: selectedFolders, mounts: mounts)
        if let manual = state.manualRequest, !demand.contains(manual) { demand.insert(manual, at: 0) }
        store.setSelected(owner: owner, demand)

        // ---- the rows of every list ----
        var live = Set<String>()
        let tab = model.activeTab
        // a folder is measured on its own only when it is not a volume's root; those sit directly in these folders
        let manualParents = Set(mounts.map { PathUtil.normalize(URL(fileURLWithPath: $0).deletingLastPathComponent().path) })
        for pane in tab.panes where pane.viewMode == "list" && showInList {
            let key = "\(owner).\(pane.id)"
            live.insert(key)
            let listed = model.paneEntries(pane.id)
            let mayHoldRoots = manualParents.contains(PathUtil.normalize(pane.path.path))
            let handle = ListViews.handle(for: pane.id)
            let shownRows = handle?.visibleRows() ?? 0..<0
            let shown = handle?.visibleEntries() ?? []
            let visible = shown.filter { $0.hasMeasurableSize && !(mayHoldRoots && FolderSizePolicy.isManualOnly($0.url, mounts: mounts)) }.map(\.url)
            var folders: [URL] = []
            var focus = 0
            if pane.sort.key == .size {
                let cache = foldersOf(pane: pane.id, listed, skippingRoots: mayHoldRoots, mounts: mounts)
                folders = cache.urls
                if !shownRows.isEmpty { focus = Self.firstIndex(in: cache.rows, atOrAfter: shownRows.lowerBound) }
            }
            store.setPane(owner: key, visible: visible, listed: folders, focus: focus)
        }
        let sortedPanes = showInList ? tab.panes.filter { $0.viewMode == "list" && $0.sort.key == .size } : []
        sortedListCount = sortedPanes.map { model.paneEntries($0.id).entries.count }.max() ?? 0
        sortsBySize = !sortedPanes.isEmpty
        for stale in paneOwners.subtracting(live) { store.removeOwner(stale) }
        paneOwners = live
        for gone in folderCache.keys where !live.contains("\(owner).\(gone)") && gone != active.id { folderCache[gone] = nil }

        // ---- where to watch ----
        // the folders of every pane being measured for: the stream is recursive, so the pane's folder covers its rows and its selection
        var roots = Set<String>()
        for pane in tab.panes where pane.id == active.id || (pane.viewMode == "list" && showInList) {
            if !FolderSizePolicy.isManualOnly(pane.path, mounts: mounts) { roots.insert(pane.path.path) }
        }
        if state.targetIsMeasured, manualOnly { roots.insert(target.url.path) }
        store.setWatchRoots(owner: owner, roots)
    }
}
