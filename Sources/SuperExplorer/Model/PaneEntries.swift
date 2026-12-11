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
    private(set) var entries: [FileEntry] = []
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

    init(paneID: PaneID, model: BrowserModel) {
        self.paneID = paneID
        self.model = model
    }

    /// Point at the pane's folder (subscribing to its listing when it changed) and recompute `entries`.
    func bind(_ pane: PaneState) {
        lastPane = pane
        if boundPath != pane.path {
            override = nil  // another folder cannot be showing the results of a search in the old one
            boundPath = pane.path
            subscription?.cancel()
            let listing = AppServices.shared.directories.listing(for: pane.path)
            self.listing = listing
            refreshesAtSubscribe = listing.completedRefreshes
            // show what the cache has right away; the subscription refreshes underneath
            recompute(pane)
            subscription = listing.subscribe { [weak self] in self?.listingChanged() }
            return
        }
        recompute(pane)
        dropHiddenSelection()
    }

    /// Show `entries` instead of the folder's listing (a search's results, in the order they are drawn), or — `nil` — the folder
    /// again. The one who sets them keeps the selection in step: nothing here prunes it (hits live in other folders).
    func setOverride(_ entries: [FileEntry]?) {
        override = entries
        guard let pane = lastPane else { return }
        recompute(pane)
        if entries == nil { dropHiddenSelection() }
    }

    var hasOverride: Bool { override != nil }

    private func listingChanged() {
        guard let pane = lastPane else { return }
        recompute(pane)
        guard override == nil else { return }  // results are not the folder: its listing prunes nothing
        // a listing finished AFTER we subscribed is fresh: entries the selection names that are gone can be dropped
        if let listing, listing.hasLoaded, listing.completedRefreshes > refreshesAtSubscribe, listing.failure == nil {
            model?.pruneSelection(paneID, keeping: Set(entries.map(\.url)), allListed: Set(listing.entries.map(\.url)))
        }
    }

    /// The pane changed what it shows of the SAME folder (hidden files off, a filter): an entry the folder has but the pane
    /// now hides must not stay selected — the status bar would say "1 selected" with nothing highlighted. No listing will
    /// ever say so (nothing changed on disk), so the pane lets go of it here. A selected path the listing does not have
    /// (yet) is not touched: the next fresh listing decides about it, as before.
    private func dropHiddenSelection() {
        guard override == nil, let listing, listing.hasLoaded, listing.failure == nil, let model,
            let selection = model.pane(paneID)?.selection, !selection.isEmpty
        else { return }
        let listed = Set(listing.entries.map(\.url))
        let pending = selection.filter { !listed.contains($0) }
        model.pruneSelection(paneID, keeping: Set(entries.map(\.url)).union(pending), allListed: listed.union(pending))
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

    private func recompute(_ pane: PaneState) {
        if let override {
            if override != entries { entries = override }
            if loadState != .loaded { loadState = .loaded }
            return
        }
        guard let listing else { return }
        let sorted = Self.display(listing.entries, for: pane)
        if sorted != entries { entries = sorted }
        let state: LoadState
        if let f = listing.failure, case .message(let m, let code) = f {
            state = .failed(message: m, code: code)
        } else if listing.hasLoaded {
            state = .loaded
        } else {
            state = .loading
        }
        if state != loadState { loadState = state }
    }

    /// Release the listing (the pane went away).
    func unbind() {
        subscription?.cancel()
        subscription = nil
        listing = nil
        boundPath = nil
    }
}
