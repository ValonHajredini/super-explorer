import Foundation
import Observation
import SuperExplorerCore

/// Puts the hits in the order they are drawn, off the main thread (5,000 Finder-order comparisons are too slow for it).
/// With a `folder` ("Results by folder"), only the hits below that top-level folder.
@concurrent
func orderSearchHits(_ hits: [SearchHit], query: String, sort: SearchSort?, folder: String? = nil) async -> [SearchHit] {
    let kept = folder.map { name in hits.filter { SearchOrdering.topFolder(of: $0) == name } } ?? hits
    return SearchOrdering.sorted(kept, query: query, sort: sort)
}

/// The hits whose item is no longer on disk (deleted or moved away by another app), off the main thread: one `lstat` each.
@concurrent
func vanishedSearchHits(_ hits: [SearchHit]) async -> Set<URL> {
    var gone: Set<URL> = []
    var st = stat()
    for hit in hits where lstat(hit.entry.url.path, &st) != 0 && errno == ENOENT { gone.insert(hit.entry.url) }
    return gone
}

/// One pane's open search: what it looks for, what the walk has found so far and in which order it is drawn. `SearchStore` owns
/// the sessions (one per searching pane) and feeds them; the results view, the scope bar and the test state read them.
@Observable
final class SearchSession {
    enum Status: Equatable {
        /// The typing debounce has not elapsed yet (or the walk has not produced anything).
        case waiting
        case running
        case done
    }

    let paneID: PaneID
    /// The folder searched: the pane's folder (navigating away ends the search; a renamed folder is followed — `SearchStore`).
    var root: URL
    /// What the pane asked for (`PaneState.search`).
    var spec: SearchSpec
    private(set) var status: Status = .waiting
    private(set) var summary: SearchSummary?
    /// Hits as they arrived.
    private(set) var hits: [SearchHit] = []
    /// The hits in the order they are drawn: relevance, or the column the user clicked.
    private(set) var ordered: [SearchHit] = []
    /// "Results by folder": the top-level folders that hold hits and how many. Refreshed with `ordered` (not with every batch), so the
    /// sidebar is not redrawn dozens of times while a big walk streams in.
    private(set) var folderGroups: [(name: String, count: Int)] = []
    /// The column the user sorted by; `nil` = relevance.
    var sort: SearchSort? {
        didSet { if sort != oldValue { scheduleOrdering(urgent: true) } }
    }
    /// "Results by folder" (the sidebar, Hap's E5.2): only the hits below this top-level folder are drawn; `nil` = all of them.
    var folderFilter: String? {
        didSet { if folderFilter != oldValue { scheduleOrdering(urgent: true) } }
    }
    /// The query's results are still those of the PREVIOUS query: the first batch of the new walk replaces them (no empty flash
    /// between two keystrokes).
    private(set) var isStale = false
    /// The pane's selection when the search began; Esc / Back / clearing the field bring it back.
    let selectionBefore: [URL]
    /// Bumped whenever `ordered` was REPLACED by a new query's results (not appended to): the store drops selected paths that
    /// are no longer in the list.
    private(set) var replacedCount = 0

    @ObservationIgnored var task: Task<Void, Never>?
    /// Watches the searched tree while the results are shown (not for This Mac): hits deleted by another app leave the list.
    @ObservationIgnored var watcher: SearchTreeWatcher? {
        didSet { if oldValue !== watcher { oldValue?.stop() } }
    }
    @ObservationIgnored var runKey: SearchRunKey?
    @ObservationIgnored private var orderingTask: Task<Void, Never>?
    /// Which ordering pass `orderingTask` is (see `scheduleOrdering`).
    @ObservationIgnored private var orderingRun = 0
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var urgent = false
    @ObservationIgnored private var waiter: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var replaceNextOrdering = false
    /// Called on the main actor after `ordered` changed.
    @ObservationIgnored var onOrdered: ((SearchSession, _ replaced: Bool) -> Void)?

    init(paneID: PaneID, root: URL, spec: SearchSpec, selectionBefore: [URL]) {
        self.paneID = paneID
        self.root = root
        self.spec = spec
        self.selectionBefore = selectionBefore
    }

    var query: String { spec.trimmedText }
    var scope: SearchScope { spec.scope }
    var rootName: String { PathUtil.folderTitle(root, rootName: String(localized: "Macintosh HD")) }
    var entries: [FileEntry] { ordered.map(\.entry) }

    // MARK: a run's life

    /// A new walk is about to start (after its debounce): the old results stay until the new ones arrive.
    func beginRun() {
        status = .waiting
        summary = nil
        isStale = !hits.isEmpty
    }

    func started() { status = .running }

    func append(_ batch: [SearchHit]) {
        if isStale {
            hits = batch
            isStale = false
            replaceNextOrdering = true
        } else {
            hits += batch
        }
        scheduleOrdering()
    }

    func finish(_ summary: SearchSummary) {
        if isStale {  // the new query found nothing: the old results go
            hits = []
            isStale = false
            replaceNextOrdering = true
        }
        self.summary = summary
        status = .done
        clearFolderFilterIfEmpty()
        scheduleOrdering()
        wake()
    }

    /// A "Results by folder" filter whose folder holds no hit any more (a new query, a deleted file) shows them all again.
    private func clearFolderFilterIfEmpty() {
        if let folder = folderFilter, !hits.contains(where: { SearchOrdering.topFolder(of: $0) == folder }) { folderFilter = nil }
    }

    /// Something changed on disk below the root (another app deleted or moved files): the hits that are gone leave the list.
    /// (New files are not added — the next keystroke or a file operation of this app searches again.)
    func dropVanished() async {
        guard !hits.isEmpty else { return }
        let gone = await vanishedSearchHits(hits)
        guard !gone.isEmpty else { return }
        hits.removeAll { gone.contains($0.entry.url) }
        if var summary { summary.total = max(0, summary.total - gone.count); self.summary = summary }
        if status == .done { clearFolderFilterIfEmpty() }
        scheduleOrdering()
    }

    /// The query changed while a walk ran / waited: whatever it was doing is moot.
    func cancel() {
        task?.cancel()
        task = nil
        orderingTask?.cancel()
        orderingTask = nil
        dirty = false
    }

    // MARK: order

    /// While a walk runs, the hits are put in order (and shown: the list, the sidebar, the status bar) at most this often — a walk that
    /// finds thousands of files delivers a batch every few milliseconds, and drawing each one would keep the main thread busy.
    static let orderingInterval: Duration = .milliseconds(200)

    /// Waits `orderingInterval`, or until `wake()` — the walk ended, or a user's click needs the next pass now.
    private func waitForInterval() async {
        guard status != .done, !urgent else { return }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                wake()  // a waiter left by a pass that was cancelled is let go first: a continuation is always resumed
                waiter = continuation
                Task { [weak self] in
                    try? await Task.sleep(for: Self.orderingInterval)
                    self?.wake()
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.wake() }
        }
    }

    private func wake() {
        let continuation = waiter
        waiter = nil
        continuation?.resume()
    }

    /// Orders the hits off the main thread; batches that arrive meanwhile are folded into the next pass.
    private func scheduleOrdering(urgent now: Bool = false) {
        dirty = true
        if now {
            urgent = true
            wake()
        }
        guard orderingTask == nil else { return }
        // a pass cancelled by `cancel()` may still be waiting (or ordering) when the next run starts its own: it must not clear the new
        // one's handle on its way out — the new pass could then no longer be cancelled, and a third could run beside it and draw an
        // older snapshot over a newer one
        orderingRun &+= 1
        let run = orderingRun
        orderingTask = Task { [weak self] in
            while let self, self.dirty, !Task.isCancelled {
                self.dirty = false
                self.urgent = false
                let replacing = self.replaceNextOrdering
                self.replaceNextOrdering = false
                let snapshot = self.hits, query = self.query, sort = self.sort, folder = self.folderFilter
                let sorted = await orderSearchHits(snapshot, query: query, sort: sort, folder: folder)
                guard !Task.isCancelled else { break }
                self.ordered = sorted
                self.folderGroups = SearchOrdering.topFolders(snapshot)
                if replacing { self.replacedCount += 1 }
                self.onOrdered?(self, replacing)
                // the next pass waits a little while the walk is still running (the first batch is shown at once); the end of the walk,
                // a click on a column header or on a folder in the sidebar never waits
                if self.status != .done, self.dirty, !self.urgent { await self.waitForInterval() }
            }
            if let self, self.orderingRun == run { self.orderingTask = nil }
        }
    }
}

/// What makes two runs the same run: when none of it changed, a walk in flight (or its results) is still right.
struct SearchRunKey: Equatable {
    var query: String
    var scope: SearchScope
    var root: URL
    var includeHidden: Bool
    var skipHeavyFolders: Bool
    /// Bumped by a file operation: the results may be stale, search again.
    var generation: Int
    /// S2: names or names and contents, and the filters — a change of either searches again at once.
    var match: SearchMatch = .name
    var filters: [SearchFilter] = []
}
