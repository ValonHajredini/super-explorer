import Foundation
import Observation
import SuperExplorerCore

/// Puts the hits in the order they are drawn, off the main thread (5,000 Finder-order comparisons are too slow for it).
@concurrent
func orderSearchHits(_ hits: [SearchHit], query: String, sort: SearchSort?) async -> [SearchHit] {
    SearchOrdering.sorted(hits, query: query, sort: sort)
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
    /// The folder the search started in (the pane's folder: leaving it ends the search).
    let root: URL
    /// What the pane asked for (`PaneState.search`).
    var spec: SearchSpec
    private(set) var status: Status = .waiting
    private(set) var summary: SearchSummary?
    /// Hits as they arrived.
    private(set) var hits: [SearchHit] = []
    /// The hits in the order they are drawn: relevance, or the column the user clicked.
    private(set) var ordered: [SearchHit] = []
    /// The column the user sorted by; `nil` = relevance.
    var sort: SearchSort? {
        didSet { if sort != oldValue { scheduleOrdering() } }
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
    @ObservationIgnored var runKey: SearchRunKey?
    @ObservationIgnored private var orderingTask: Task<Void, Never>?
    @ObservationIgnored private var dirty = false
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

    /// Orders the hits off the main thread; batches that arrive meanwhile are folded into the next pass.
    private func scheduleOrdering() {
        dirty = true
        guard orderingTask == nil else { return }
        orderingTask = Task { [weak self] in
            while let self, self.dirty, !Task.isCancelled {
                self.dirty = false
                let replacing = self.replaceNextOrdering
                self.replaceNextOrdering = false
                let snapshot = self.hits, query = self.query, sort = self.sort
                let sorted = await orderSearchHits(snapshot, query: query, sort: sort)
                guard !Task.isCancelled else { break }
                self.ordered = sorted
                if replacing { self.replacedCount += 1 }
                self.onOrdered?(self, replacing)
            }
            self?.orderingTask = nil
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
}
