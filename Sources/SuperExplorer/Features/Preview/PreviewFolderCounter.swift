import Foundation
import SuperExplorerCore

/// Counts the entries of one folder, live: "Folder · 12 items" follows a file that appears or goes away while the card is up.
/// Rides the shared directory service (one ref-counted FSEvents watch per folder) and lets it go when the folder changes.
final class PreviewFolderCounter {
    private var subscription: DirectoryListing.Subscription?
    private var url: URL?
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

    private func publish(_ listing: DirectoryListing) {
        guard listing.failure == nil, listing.hasLoaded else {
            onChange(nil)
            return
        }
        onChange(listing.entries.lazy.filter { self.showHidden || !$0.isHidden }.count)
    }

    func stop() { watch(nil, showHidden: false) }
}
