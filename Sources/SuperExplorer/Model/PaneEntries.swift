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

    init(paneID: PaneID, model: BrowserModel) {
        self.paneID = paneID
        self.model = model
    }

    /// Point at the pane's folder (subscribing to its listing when it changed) and recompute `entries`.
    func bind(_ pane: PaneState) {
        lastPane = pane
        if boundPath != pane.path {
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
    }

    private func listingChanged() {
        guard let pane = lastPane else { return }
        recompute(pane)
        // a listing finished AFTER we subscribed is fresh: entries the selection names that are gone can be dropped
        if let listing, listing.hasLoaded, listing.completedRefreshes > refreshesAtSubscribe, listing.failure == nil {
            model?.pruneSelection(paneID, keeping: Set(entries.map(\.url)), allListed: Set(listing.entries.map(\.url)))
        }
    }

    private func recompute(_ pane: PaneState) {
        guard let listing else { return }
        var raw = listing.entries
        if !pane.showHidden { raw = raw.filter { !$0.isHidden } }
        for contribution in AppRegistry.shared.entryFilters.items {
            if let filter = contribution.filter(pane) { raw = filter(raw) }
        }
        let sorted = FinderOrder.sorted(raw, by: pane.sort)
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
