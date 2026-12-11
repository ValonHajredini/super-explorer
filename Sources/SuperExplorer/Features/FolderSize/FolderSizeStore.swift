import AppKit
import Observation
import Synchronization
import SuperExplorerCore

/// What FS1 knows about one folder, for whoever shows it (the status bar, the disk card, the preview pane — P1 reads this).
struct FolderSizeSnapshot: Sendable, Equatable {
    /// The bytes of the files' data below the folder: the number the list's Size column, the status bar and the disk card show.
    var bytes: Int64
    /// What the folder takes on the disk (Get Info's "on disk").
    var allocatedBytes: Int64
    /// Files, links and folders inside (not the folder itself) — "1,284 items".
    var items: Int
    /// Some folders below could not be read: the numbers are a floor.
    var isPartial: Bool
    /// Nothing at all could be read.
    var isUnreadable: Bool
    /// Something inside changed since this was measured: it is measured again as soon as it has been quiet (shown until then).
    var isStale: Bool
}

/// The thread-safe face of the store: what the status bar's `FolderSizeSource` asks from a background thread, and the sizes a sort
/// off the main thread uses. The store writes it on the main thread, anyone reads it from anywhere.
nonisolated final class PublishedFolderSizes: FolderSizeSource {
    private let state = Mutex<[URL: Int64]>([:])

    func measuredSize(of folder: URL) -> Int64? { state.withLock { $0[folder] } }

    /// Called on the main thread (the status bar's contract): FS1 starts measuring the folders the selection holds.
    func requestMeasurement(of folders: [URL]) {
        MainActor.assumeIsolated { FolderSizeStore.shared.request(folders) }
    }

    /// Every measured folder's bytes — the sort's input. A copy-on-write handle: cheap to take, safe to hand to a background task.
    func snapshot() -> [URL: Int64] { state.withLock { $0 } }
    var count: Int { state.withLock { $0.count } }

    func set(_ bytes: Int64?, for folder: URL) { state.withLock { $0[folder] = bytes } }
    func remove(under root: URL) {
        state.withLock { sizes in
            for key in sizes.keys where key == root || PathUtil.isInside(key, of: root) { sizes[key] = nil }
        }
    }
}

/// The folder-size service: one for the app. It owns the scheduler (Core: which folders to measure, when, at most three at a time), runs the
/// walks off the main thread with `FolderSize.measure` (Get Info's walker — the app's one), keeps the answers and keeps them current:
/// the folders it holds an answer for are watched (`FolderSizeWatcher`), and one that changes is measured again after a quiet moment.
///
/// **Who asks.** Nobody calls "measure this" and waits: the windows say what they *want* — `FolderSizeDemandController` (one per window)
/// sets the selection's folders and the rows on screen — and the store measures what is wanted, cancelling what no longer is. A reader
/// takes what is there (`snapshot(of:)`, `result(of:)`) and is told when it changes (`FolderSizeStore.didChange`).
///
/// **For P1 (the preview pane):** a folder that is selected in the active pane is already wanted by its window, so
/// `FolderSizeStore.shared.snapshot(of: url)` is all the preview needs; it reads `version` inside a SwiftUI body (or observes
/// `didChange`) to stay live. To ask for a folder that is not selected, `request(_:)` (a 15 s lease).
@Observable
final class FolderSizeStore {
    static let shared = FolderSizeStore()

    /// Posted on the main thread, coalesced (≤ every 80 ms), when answers changed. `userInfo["urls"]` = the folders (`Set<URL>`).
    static let didChange = Notification.Name("SuperExplorer.FolderSize.didChange")
    static let urlsKey = "urls"

    /// Counts every change of an answer: read it in a SwiftUI body or an `ObservationLoop` to follow the store.
    private(set) var version = 0
    /// What a running walk of a wanted folder has found so far (bytes), for the disk card's "Calculating… 1.2 GB".
    private(set) var progress: [URL: Int64] = [:]

    struct Stats: Equatable {
        var started = 0
        var finished = 0
        var cancelled = 0
        /// Walks whose task really ended early (cancelled while waiting or while walking) — what `cancelled` asked for, seen from the walk.
        var stopped = 0
        /// The most walks that ever ran at once.
        var peak = 0
    }
    @ObservationIgnored private(set) var stats = Stats()

    /// The answers and the sizes a sort uses; readable from any thread.
    @ObservationIgnored let published = PublishedFolderSizes()

    @ObservationIgnored private var scheduler = FolderSizeScheduler()
    private struct Walk {
        let id: Int
        let task: Task<Void, Never>
    }
    @ObservationIgnored private var walks: [URL: Walk] = [:]
    @ObservationIgnored private var nextWalkID = 0
    @ObservationIgnored private var wake: Task<Void, Never>?
    @ObservationIgnored private var wakeAt: TimeInterval?
    @ObservationIgnored private var leases: [URL: TimeInterval] = [:]
    @ObservationIgnored private var changed = Set<URL>()
    @ObservationIgnored private var notifyScheduled = false
    /// The folders each window selected / shows on its card: their walks report progress.
    @ObservationIgnored private var selectedByOwner: [String: Set<URL>] = [:]
    @ObservationIgnored private var watcher: FolderSizeWatcher?
    @ObservationIgnored private var watchRoots: [String: Set<String>] = [:]
    @ObservationIgnored private(set) var watchBatches = 0
    @ObservationIgnored private(set) var invalidations = 0
    @ObservationIgnored private var journalObserver: NSObjectProtocol?

    private init() {
        // our own file operations say where they happened: the folders above are out of date at once (the watcher would say so too,
        // half a second later)
        journalObserver = NotificationCenter.default.addObserver(forName: FileJournal.didRecord, object: AppServices.shared.journal, queue: .main) {
            [weak self] note in
            guard let entry = note.journalEntry else { return }
            MainActor.assumeIsolated { self?.noteJournal(entry) }
        }
    }

    // MARK: clock

    private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: reading

    func result(of folder: URL) -> FolderSizeResult? { scheduler.result(of: folder) }

    func snapshot(of folder: URL) -> FolderSizeSnapshot? {
        guard let r = scheduler.result(of: folder) else { return nil }
        return FolderSizeSnapshot(
            bytes: r.bytes, allocatedBytes: r.totals.allocatedBytes, items: r.totals.items, isPartial: r.totals.isPartial,
            isUnreadable: r.isUnreadable, isStale: r.isStale)
    }

    /// A walk for this folder is running (or about to be): the card says "Calculating…".
    func isCalculating(_ folder: URL) -> Bool { scheduler.isRunning(folder) || scheduler.isAwaiting(folder) }
    func isRunning(_ folder: URL) -> Bool { scheduler.isRunning(folder) }
    var runningFolders: [URL] { Array(scheduler.running.keys) }
    var resultCount: Int { scheduler.results.count }
    func progressBytes(of folder: URL) -> Int64? { progress[folder] }

    // MARK: demand

    func setSelected(owner: String, _ folders: [URL]) {
        selectedByOwner[owner] = folders.isEmpty ? nil : Set(folders)
        scheduler.setSelected(owner: owner, folders, now: now())
        reconcile()
    }

    func setPane(owner: String, visible: [URL], listed: [URL], focus: Int) {
        scheduler.setPane(owner: owner, visible: visible, listed: listed, focus: focus, now: now())
        reconcile()
    }

    func removeOwner(_ owner: String) {
        scheduler.removeOwner(owner, now: now())
        selectedByOwner[owner] = nil
        watchRoots[owner] = nil
        applyWatchRoots()
        reconcile()
    }

    /// The folders an owner has on screen need watching: their pane folders (FSEvents is recursive).
    func setWatchRoots(owner: String, _ roots: Set<String>) {
        guard watchRoots[owner] != roots else { return }
        watchRoots[owner] = roots.isEmpty ? nil : roots
        applyWatchRoots()
    }

    /// Somebody (the status bar, the preview) wants these measured: kept for 15 s, measured with the selected folders' priority. A folder
    /// a window has selected is wanted for as long as it is selected anyway, so it needs no lease (and is dropped the moment it is
    /// deselected, not 15 s later).
    func request(_ folders: [URL]) {
        let until = now() + 15
        for folder in folders where !FolderSizeStore.isManualOnly(folder) && !isSelectedInAWindow(folder) { leases[folder] = until }
        if leases.count > FolderSizePolicy.selectionLimit {  // keep the newest
            let keep = leases.sorted { $0.value > $1.value }.prefix(FolderSizePolicy.selectionLimit)
            leases = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        applyLeases()
    }

    private func isSelectedInAWindow(_ folder: URL) -> Bool { selectedByOwner.values.contains { $0.contains(folder) } }

    private func applyLeases() {
        let t = now()
        leases = leases.filter { $0.value > t }
        scheduler.setSelected(owner: "requests", leases.keys.sorted { $0.path < $1.path }, now: t)
        reconcile()
    }

    /// A volume's root: measured only when the person says so (`measureNow`).
    static func isManualOnly(_ folder: URL) -> Bool {
        var mounts = VolumesStore.shared.volumes.flatMap(\.mountPaths)
        mounts.append("/")
        return FolderSizePolicy.isManualOnly(folder, mounts: mounts)
    }

    // MARK: changes

    /// The folders where something changed (the watcher's batch). `rescan` = events were lost: everything below it is out of date.
    func noteChanges(_ folders: [URL], rescan: URL?) {
        watchBatches += 1
        let t = now()
        if let rescan { scheduler.invalidate(under: rescan, now: t) }
        // only a folder with an answer (or a walk) has anything to go stale: look the ancestors up by their path before making URLs
        for folder in folders {
            var path = folder.path
            while true {
                if let known = knownURL(path) { scheduler.invalidate(under: known, now: t); invalidations += 1; break }
                guard let slash = path.lastIndex(of: "/"), slash != path.startIndex else { break }
                path = String(path[..<slash])
            }
        }
        reconcile()
    }

    private func knownURL(_ path: String) -> URL? {
        let url = PathUtil.url(path)
        return scheduler.result(of: url) != nil || scheduler.isRunning(url) ? url : nil
    }

    private func noteJournal(_ entry: JournalEntry) {
        let t = now()
        for item in entry.items {
            for url in [item.from, item.to].compactMap({ $0 }) {
                scheduler.invalidate(under: url.parentFolder, now: t)
                if entry.op == .trash || entry.op == .move || entry.op == .rename, url == item.from {
                    scheduler.forget(under: url)
                    published.remove(under: url)
                }
            }
        }
        reconcile()
    }

    /// The folder is gone (its volume was ejected, it was trashed): forget it and everything below.
    func forget(under folder: URL) {
        scheduler.forget(under: folder)
        published.remove(under: folder)
        version += 1
    }

    // MARK: walking

    private func reconcile() {
        let t = now()
        if !leases.isEmpty, leases.contains(where: { $0.value <= t }) {
            leases = leases.filter { $0.value > t }
            scheduler.setSelected(owner: "requests", leases.keys.sorted { $0.path < $1.path }, now: t)
        }
        let plan = scheduler.plan(now: t)
        for folder in plan.cancel {
            if let walk = walks.removeValue(forKey: folder) {
                walk.task.cancel()
                stats.cancelled += 1
                progress[folder] = nil
            }
        }
        for folder in plan.start { startWalk(folder) }
        stats.peak = max(stats.peak, walks.count)
        var due = plan.wakeAt
        if let lease = leases.values.min() { due = min(due ?? lease, lease) }
        scheduleWake(at: due)
    }

    private func scheduleWake(at moment: TimeInterval?) {
        guard let moment else {
            wake?.cancel()
            wake = nil
            wakeAt = nil
            return
        }
        if wakeAt == moment, wake != nil { return }
        wake?.cancel()
        wakeAt = moment
        let delay = max(0.01, moment - now())
        wake = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.wake = nil
            self.wakeAt = nil
            self.reconcile()
        }
    }

    private func startWalk(_ folder: URL) {
        nextWalkID += 1
        let id = nextWalkID
        stats.started += 1
        let report = reporter(for: folder, id: id)
        let task = Task(priority: .utility) { [weak self] in
            let totals = await Self.walk(folder, report: report)
            self?.walkEnded(folder, id: id, totals: totals)
        }
        walks[folder] = Walk(id: id, task: task)
    }

    /// What a walk calls (off the main thread) to say how many bytes it has met — only for folders a window selected.
    private func reporter(for folder: URL, id: Int) -> @Sendable (Int64) -> Void {
        guard selectedByOwner.values.contains(where: { $0.contains(folder) }) || leases[folder] != nil else { return { _ in } }
        return { bytes in
            Task { @MainActor in FolderSizeStore.shared.noteProgress(folder, id: id, bytes: bytes) }
        }
    }

    @concurrent private nonisolated static func walk(_ folder: URL, report: @escaping @Sendable (Int64) -> Void) async -> FolderTotals? {
        await FolderSizeWalkGate.shared.waitWhileHeld()
        return FolderSize.measure(folder, progressInterval: 0.25, isCancelled: { Task.isCancelled }, progress: { report($0.logicalBytes) })
    }

    private func noteProgress(_ folder: URL, id: Int, bytes: Int64) {
        guard walks[folder]?.id == id else { return }
        progress[folder] = bytes
    }

    private func walkEnded(_ folder: URL, id: Int, totals: FolderTotals?) {
        if totals == nil { stats.stopped += 1 }
        // a walk that was cancelled and replaced by a newer one for the same folder is nothing to the scheduler any more
        guard walks[folder]?.id == id else { return }
        walks[folder] = nil
        progress[folder] = nil
        if totals == nil { stats.cancelled += 1 } else { stats.finished += 1 }
        if scheduler.finished(folder, totals: totals, now: now()), let result = scheduler.result(of: folder) {
            published.set(result.isUnreadable ? nil : result.bytes, for: folder)
            version += 1
            changed.insert(folder)
            scheduleNotification()
        }
        reconcile()
    }

    private func scheduleNotification() {
        guard !notifyScheduled else { return }
        notifyScheduled = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard let self else { return }
            self.notifyScheduled = false
            let urls = self.changed
            self.changed = []
            NotificationCenter.default.post(name: Self.didChange, object: self, userInfo: [Self.urlsKey: urls])
        }
    }

    // MARK: watching

    private func applyWatchRoots() {
        let wanted = Set(watchRoots.values.joined())
        guard !wanted.isEmpty else {
            watcher?.stopAll()
            return
        }
        if watcher == nil {
            watcher = FolderSizeWatcher { [weak self] folders, rescan in self?.noteChanges(folders, rescan: rescan) }
        }
        watcher?.setRoots(wanted)
    }

    var watchedRoots: [String] { watcher?.roots ?? [] }
    var liveWatchedRoots: [String] { watcher?.liveRoots ?? [] }
}

/// e2e only (`SE_E2E=1`): holds every walk before it starts, so a test can look at the "Calculating…" state, scroll a row away while its
/// walk is still waiting, and count how many walks run at once.
nonisolated final class FolderSizeWalkGate: Sendable {
    static let shared = FolderSizeWalkGate()
    private let state = Mutex(false)
    private let waiting = Mutex(0)

    func hold() { state.withLock { $0 = true } }
    func release() { state.withLock { $0 = false } }
    var isHeld: Bool { state.withLock { $0 } }
    /// Walks that have been started and are waiting at the gate.
    var waitingCount: Int { waiting.withLock { $0 } }

    func waitWhileHeld() async {
        guard isHeld else { return }
        waiting.withLock { $0 += 1 }
        defer { waiting.withLock { $0 -= 1 } }
        while isHeld, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
    }
}
