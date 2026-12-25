import Foundation
import Observation
import SuperExplorerCore

/// What a pane's list shows: the folder's listing with hidden entries dropped, the `entryFilters` applied and the pane's
/// sort. Every view of the pane reads `entries` (never the raw listing), so a feature that hides or adds entries needs no
/// edit in the views. Driven by `BrowserModel` — it calls `bind` after every change to the pane.
@Observable
final class PaneEntries {
    enum LoadState: Equatable {
        case loading
        case loaded
        case failed(message: String, code: Int)
    }

    /// Sorted, filtered entries — exactly the rows to draw, in order.
    private(set) var entries: [FileEntry] = [] {
        didSet { entriesVersion += 1 }
    }
    /// Counts every replacement of `entries` (a cache of something computed from them knows when it is stale).
    @ObservationIgnored private(set) var entriesVersion = 0
    @ObservationIgnored private var indexStore: (version: Int, index: EntryIndex)?
    /// URL → row of `entries`: a big listing brings it from the background with its rows; a small one builds it on first use.
    /// Turning a selection into rows or entries goes through it (one lookup per selected item, never a pass over every row).
    var index: EntryIndex {
        if let stored = indexStore, stored.version == entriesVersion { return stored.index }
        let built = EntryIndex(entries)
        indexStore = (entriesVersion, built)
        return built
    }
    private(set) var loadState: LoadState = .loading

    @ObservationIgnored private let paneID: PaneID
    @ObservationIgnored private weak var model: BrowserModel?
    @ObservationIgnored private var boundPath: URL?
    @ObservationIgnored private var listing: DirectoryListing?
    @ObservationIgnored private var subscription: DirectoryListing.Subscription?
    @ObservationIgnored private var refreshesAtSubscribe = 0
    @ObservationIgnored private var lastPane: PaneState?
    /// While a search is open (S1) the pane shows its results, not its folder: the results ARE the entries (so the selection,
    /// the status bar, Open, Copy and Quick Look work on them like on any row). `nil` = the folder's own listing.
    @ObservationIgnored private var override: [FileEntry]?
    /// A `PaneEntrySources` provider answers for this pane (T1's tagged files): `entries` are its, not the folder's.
    @ObservationIgnored private var showsSource = false
    /// Listings at least this long are filtered and sorted off the main thread (100,000 entries sort in ~0.2 s).
    static let backgroundThreshold = 3_000
    /// Which `recompute` is the newest; an answer from the background is used only if nothing newer has been applied since.
    @ObservationIgnored private var requested = 0
    @ObservationIgnored private var applied = 0
    /// The folder `entries` belongs to (a result for another folder is never shown).
    @ObservationIgnored private var entriesPath: URL?
    /// A check of the selection that was asked for and has not been made yet — its result was overtaken by a newer one, or the
    /// user changed the selection while it was worked out. The next result makes it (a stronger check covers a weaker one).
    @ObservationIgnored private var owedPrune: EntryPipeline.PruneMode = .none
    /// How long the last filter + sort took, in ms (the test driver reports it; the list's 100,000-file budget is measured with it).
    @ObservationIgnored private(set) var lastProcessMilliseconds: Double = 0
    @ObservationIgnored private var filtersObserver: NSObjectProtocol?

    /// FS1 (folder sizes): the measured size of every folder, for a pane whose list is sorted by Size with View ▸ Show Folder Sizes on —
    /// the folders then sort by their real size, the ones not measured yet last (`FolderSizeRanking`). `nil` = the folders sort by
    /// what the listing says. Set once by `FolderSizeFeature`; when what it answers changes, post `folderSizesDidChange`.
    static var folderSizesForSort: ((PaneState) -> [URL: Int64]?)?

    /// The answers of `folderSizesForSort` changed: only the panes sorted by Size compute their order again.
    static let folderSizesDidChange = Notification.Name("SuperExplorer.PaneEntries.folderSizesDidChange")
    @ObservationIgnored private var folderSizesObserver: NSObjectProtocol?

    /// Post this when what an `entryFilters` contribution answers changed on its own (a group was made: its folders leave every list
    /// of its folder): every bound pane computes what it shows again, and lets go of a selected entry it now hides (G1).
    static let filtersDidChange = Notification.Name("SuperExplorer.PaneEntries.filtersDidChange")

    init(paneID: PaneID, model: BrowserModel) {
        self.paneID = paneID
        self.model = model
        PaneEntrySources.shared.add(self, for: paneID)
    }

    /// Point at the pane's folder (subscribing to its listing when it changed) and recompute `entries`.
    func bind(_ pane: PaneState) {
        lastPane = pane
        // a provider (`PaneEntrySources`) fills the pane instead of its folder: the folder's listing is left alone underneath
        if let source = PaneEntrySources.shared.result(for: pane) {
            showsSource = true
            showSource(source, pane)
            return
        }
        showsSource = false
        if filtersObserver == nil {
            filtersObserver = NotificationCenter.default.addObserver(forName: Self.filtersDidChange, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.filtersChanged() }
            }
            folderSizesObserver = NotificationCenter.default.addObserver(forName: Self.folderSizesDidChange, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated {
                    if self?.lastPane?.sort.key == .size, self?.showsSource == false { self?.filtersChanged() }
                }
            }
        }
        if boundPath != pane.path {
            override = nil  // another folder cannot be showing the results of a search in the old one
            boundPath = pane.path
            owedPrune = .none  // another folder: its first fresh listing decides about the selection
            subscription?.cancel()
            let listing = AppServices.shared.directories.listing(for: pane.path)
            self.listing = listing
            refreshesAtSubscribe = listing.completedRefreshes
            // show what the cache has right away; the subscription refreshes underneath
            recompute(pane)
            subscription = listing.subscribe { [weak self] in self?.listingChanged() }
            return
        }
        // the pane changed what it shows of the SAME folder (hidden files off, a filter): an entry the folder has but the pane now
        // hides must not stay selected — the status bar would say "1 selected" with nothing highlighted. No listing will ever say so
        // (nothing changed on disk), so the pane lets go of it here; a selected path the listing does not have (yet) is not touched.
        let settled = listing.map { $0.hasLoaded && $0.failure == nil } ?? false
        recompute(pane, prune: settled ? .hiddenOnly : .none)
    }

    /// Show `entries` instead of the folder's listing (a search's results, in the order they are drawn), or — `nil` — the folder
    /// again. The one who sets them keeps the selection in step: nothing here prunes it (hits live in other folders); when the
    /// folder comes back, only what it has but the pane hides leaves the selection.
    func setOverride(_ entries: [FileEntry]?) {
        override = entries
        // a tag's files (a `PaneEntrySources` provider) are on screen: a search that is ending in the same breath (the pane opened a
        // tag's list over it) must not put the folder back — the entries are the provider's until the pane leaves its state
        guard let pane = lastPane, !showsSource else { return }
        let settled = listing.map { $0.hasLoaded && $0.failure == nil } ?? false
        recompute(pane, prune: entries == nil && settled ? .hiddenOnly : .none)
    }

    var hasOverride: Bool { override != nil }

    /// What a `PaneEntrySources` provider answers for the pane: shown like a listing (hidden entries, filters, the pane's sort); a
    /// selected item that is no longer in it is let go.
    private func showSource(_ source: PaneEntrySources.Result, _ pane: PaneState) {
        // like a search's results: work on the folder's listing that is still in flight must not replace these entries
        requested += 1
        applied = requested
        owedPrune = .none
        entriesPath = nil
        let shown = Self.display(source.entries, for: pane)
        if shown != entries { entries = shown }
        let state: LoadState = source.isLoading ? .loading : .loaded
        if state != loadState { loadState = state }
        if !source.isLoading, !pane.selection.isEmpty {
            let urls = Set(shown.map(\.url))
            model?.pruneSelection(paneID, keeping: urls, allListed: urls)
        }
    }

    /// The provider's answer for this pane changed (`PaneEntrySources.changed`).
    func sourceChanged() {
        guard let pane = model?.pane(paneID) else { return }
        bind(pane)
    }

    /// What an `entryFilters` contribution answers changed on its own (`filtersDidChange`): the same as the pane changing what it shows
    /// of the same folder — what a filter now hides leaves the selection too.
    private func filtersChanged() {
        guard let pane = lastPane else { return }
        if showsSource {  // a tag's list is filtered like a folder (`display`): show it again with the new filters
            bind(pane)
            return
        }
        guard let listing else { return }
        recompute(pane, prune: listing.hasLoaded && listing.failure == nil ? .hiddenOnly : .none)
    }

    private func listingChanged() {
        guard let pane = lastPane, !showsSource else { return }
        // a listing finished AFTER we subscribed is fresh: entries the selection names that are gone can be dropped
        var fresh = false
        if let listing, listing.hasLoaded, listing.completedRefreshes > refreshesAtSubscribe, listing.failure == nil { fresh = true }
        recompute(pane, prune: fresh ? .goneAndHidden : .none)
    }

    private func recompute(_ pane: PaneState, prune asked: EntryPipeline.PruneMode = .none) {
        if let override {
            // a search's results (S1) take the folder's place as they are, in their order: no sort, no selection check (the hits
            // live in other folders), and a listing of the folder still worked out in the background must not replace them
            requested += 1
            applied = requested
            owedPrune = .none
            entriesPath = nil
            if override != entries { entries = override }
            if loadState != .loaded { loadState = .loaded }
            return
        }
        guard let listing else { return }
        let prune = asked.covering(owedPrune)
        owedPrune = prune
        let state = Self.loadState(of: listing)
        // a terminal shows no files: they are not sorted for it, too, each time a program writes one into its folder (X28)
        let raw = pane.listsFolder ? listing.entries : []
        // `entryFilters` are main-actor closures: they run here, on whatever the hidden-files rule leaves
        let filters = AppRegistry.shared.entryFilters.items.compactMap { $0.filter(pane) }
        var source = raw
        var hide = !pane.showHidden
        if !filters.isEmpty {
            if hide { source = source.filter { !$0.isHidden } }
            hide = false
            for filter in filters { source = filter(source) }
        }
        requested += 1
        let ticket = requested
        let path = pane.path
        let sort = pane.sort
        let selection = prune != .none ? (model?.pane(paneID)?.selection ?? []) : []
        let folderSizes = sort.key == .size ? Self.folderSizesForSort?(pane) : nil
        let previous = entriesPath == path ? entries : []
        // `Output.unchanged` compares with `previous`; it only means "keep what is shown" while what is shown still IS `previous`
        let shownVersion = entriesVersion

        if source.count < Self.backgroundThreshold {
            let started = ContinuousClock.now
            let out = EntryPipeline.prepare(
                source: source, listed: raw, hideHidden: hide, sort: sort, previous: previous, selection: selection,
                prune: prune, folderSizes: folderSizes)
            lastProcessMilliseconds = started.duration(to: .now).milliseconds
            apply(out, state: state, path: path, ticket: ticket, pane: pane.id, selection: selection, prune: prune, shownVersion: shownVersion)
            return
        }
        // a big folder: nothing is shown for a folder we are only now arriving in (its rows would be the old folder's)
        if entriesPath != path {
            entriesPath = nil
            if !entries.isEmpty { entries = [] }
            if loadState != .loading { loadState = .loading }
        }
        let started = ContinuousClock.now
        Task { [weak self] in
            let out = await EntryPipeline.prepareInBackground(
                source: source, listed: raw, hideHidden: hide, sort: sort, previous: previous, selection: selection,
                prune: prune, folderSizes: folderSizes)
            guard let self else { return }
            self.lastProcessMilliseconds = started.duration(to: .now).milliseconds
            self.apply(out, state: state, path: path, ticket: ticket, pane: pane.id, selection: selection, prune: prune, shownVersion: shownVersion)
        }
    }

    /// What a view of `pane` shows of a raw listing: hidden entries dropped unless the pane shows them, the `entryFilters`
    /// applied, Finder-sorted by the pane's sort. `PaneEntries` uses it for the pane's own folder; a view that lists OTHER
    /// folders too (the column view's parent columns) uses it for those, so every column obeys the same rules.
    static func display(_ raw: [FileEntry], for pane: PaneState) -> [FileEntry] {
        var shown = pane.showHidden ? raw : raw.filter { !$0.isHidden }
        for contribution in AppRegistry.shared.entryFilters.items {
            if let filter = contribution.filter(pane) { shown = filter(shown) }
        }
        return FinderOrder.sorted(shown, by: pane.sort)
    }

    /// Show a result — unless the pane went to another folder meanwhile, or a newer result is already on screen.
    private func apply(
        _ out: EntryPipeline.Output, state: LoadState, path: URL, ticket: Int, pane id: PaneID, selection: [URL],
        prune: EntryPipeline.PruneMode, shownVersion: Int
    ) {
        guard boundPath == path, ticket > applied else { return }
        applied = ticket
        // "unchanged" was judged against the rows shown when the work began. If another result went on screen since (two header
        // clicks in a row on a big folder: descending is shown, and ascending comes back "same as before"), it says nothing.
        let sameAsShown = out.unchanged && entriesVersion == shownVersion && entriesPath == path
        // the folder went away (an agent renames it, or writes it anew): should it be back in a moment, the files are where they were (X28)
        if case .failed = state, !sameAsShown, !entries.isEmpty { model?.staysWhereItIs(id) }
        if !sameAsShown {
            entries = out.entries
            if let index = out.index { indexStore = (entriesVersion, index) }
        }
        entriesPath = path
        if state != loadState { loadState = state }
        guard prune != .none else { return }
        if let current = model?.pane(id), current.selection == selection {
            if let kept = out.prunedSelection {
                model?.setSelection(id, kept, normalized: true, byUser: false)
            } else if let reordered = out.reorderedSelection {
                model?.setSelection(id, reordered, anchor: current.anchor, normalized: true, byUser: false)
            }
            if ticket == requested { owedPrune = .none }  // (a newer request in flight carries the check itself)
        } else if ticket == requested, let pane = lastPane, pane.path == path {
            // the user changed the selection while this was worked out — on rows that may be gone now. Theirs is kept as it is
            // and checked against the rows that are shown, in a round of its own.
            recompute(pane, prune: prune)
        }
    }

    private static func loadState(of listing: DirectoryListing) -> LoadState {
        if let f = listing.failure, case .message(let m, let code) = f { return .failed(message: m, code: code) }
        return listing.hasLoaded ? .loaded : .loading
    }

    /// Release the listing (the pane went away).
    func unbind() {
        PaneEntrySources.shared.remove(paneID)
        if let filtersObserver { NotificationCenter.default.removeObserver(filtersObserver) }
        filtersObserver = nil
        if let folderSizesObserver { NotificationCenter.default.removeObserver(folderSizesObserver) }
        folderSizesObserver = nil
        subscription?.cancel()
        subscription = nil
        listing = nil
        boundPath = nil
        entriesPath = nil
    }
}

extension Duration {
    /// The duration in milliseconds.
    var milliseconds: Double {
        let (seconds, attoseconds) = components
        return Double(seconds) * 1000 + Double(attoseconds) / 1e15
    }
}
