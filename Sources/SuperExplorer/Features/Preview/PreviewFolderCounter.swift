import Foundation
import SuperExplorerCore

/// Counts the entries of one folder, live: "Folder · 12 items" follows a file that appears or goes away while the card is up.
/// Rides the shared directory service and lets it go when the folder changes. **The folder you are in is never listed or watched a
/// second time for its card**: the counter joins the pane's own `DirectoryListing` (one listing, one ref-counted FSEvents watch) and
/// starts no list of its own — a second one would load every tile of the folder again and ask Quick Look for every thumbnail twice
/// (`T1_TagsTests.followingTagsDoesNotRelist`, `P1_PreviewPaneTests.theFolderCardSharesThePanesListing`). Only a folder nobody
/// shows (a selected subfolder) is listed and watched for the card, until the selection moves on or the pane is put away.
final class PreviewFolderCounter {
    private var subscription: DirectoryListing.Subscription?
    private weak var listing: DirectoryListing?
    /// How often the counted folder has been listed (the driver's `features.preview.countedListings`): the folder on screen is
    /// listed once, by its pane.
    var listings: Int? { url == nil ? nil : listing?.completedRefreshes }
    /// The folder being counted (and so watched): the driver's `features.preview.countedFolder`.
    private(set) var url: URL?
    private var showHidden = false
    private let onChange: @MainActor (Int?) -> Void

    init(onChange: @escaping @MainActor (Int?) -> Void) { self.onChange = onChange }

    /// Watch `url` (a folder), or stop with `nil`.
    func watch(_ url: URL?, showHidden: Bool) {
        if url == self.url, showHidden == self.showHidden { return }
        subscription?.cancel()
        subscription = nil
        listing = nil
        self.url = url
        self.showHidden = showHidden
        guard let url else {
            onChange(nil)
            return
        }
        let listing = AppServices.shared.directories.listing(for: url)
        self.listing = listing
        publish(listing)  // a folder visited a moment ago answers from the cache at once
        // a folder some pane shows is listed and watched already: join that, and list only a folder nobody keeps current
        subscription = listing.subscribe(refreshing: !listing.isKeptCurrent) { [weak self, weak listing] in
            guard let self, let listing else { return }
            publish(listing)
        }
    }

    private var countTask: Task<Void, Never>?
    private var generation = 0

    private func publish(_ listing: DirectoryListing) {
        countTask?.cancel()
        generation += 1
        guard listing.failure == nil, listing.hasLoaded else {
            onChange(nil)
            return
        }
        let entries = listing.entries
        if showHidden || entries.count <= Self.inlineLimit {
            onChange(showHidden ? entries.count : Self.visible(in: entries))
            return
        }
        // a folder of 100,000 files: the pass that leaves out the hidden ones runs off the main thread (the count stays meanwhile)
        let mine = generation
        countTask = Task { [weak self] in
            let count = await Self.countVisible(entries)
            guard !Task.isCancelled, let self, mine == generation else { return }
            onChange(count)
        }
    }

    /// Up to this many entries are counted at once on the main thread.
    static let inlineLimit = 5_000

    nonisolated static func visible(in entries: [FileEntry]) -> Int {
        var count = 0
        for entry in entries where !entry.isHidden { count += 1 }
        return count
    }

    @concurrent private static func countVisible(_ entries: [FileEntry]) async -> Int { visible(in: entries) }

    func stop() {
        countTask?.cancel()
        watch(nil, showHidden: false)
    }
}
