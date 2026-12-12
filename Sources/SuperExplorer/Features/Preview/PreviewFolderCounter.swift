import Foundation
import SuperExplorerCore

/// Counts the entries of one folder, live: "Folder · 12 items" follows a file that appears or goes away while the card is up.
/// Rides the shared directory service (one ref-counted FSEvents watch per folder) and lets it go when the folder changes.
final class PreviewFolderCounter {
    private var subscription: DirectoryListing.Subscription?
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
        self.url = url
        self.showHidden = showHidden
        guard let url else {
            onChange(nil)
            return
        }
        let listing = AppServices.shared.directories.listing(for: url)
        publish(listing)  // a folder visited a moment ago answers from the cache at once
        subscription = listing.subscribe { [weak self, weak listing] in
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
