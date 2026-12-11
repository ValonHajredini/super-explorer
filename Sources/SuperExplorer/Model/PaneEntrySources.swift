import Foundation
import SuperExplorerCore

/// A pane whose entries are not its folder's listing: T1's "files tagged Red" (S1's search results are pushed with `PaneEntries.setOverride` instead,
/// because they come in ranked order and need no pane state to follow). A feature
/// registers a provider; while it answers for a pane, **`PaneEntries.entries` holds those entries** — so every view (list, icons,
/// columns), the selection, the status bar, Quick Look, the preview and the context menu work on them with no code of their own — and
/// the pane's folder listing is left alone underneath (it comes back, fresh, the moment the provider stops answering).
///
///     PaneEntrySources.shared.register(id: "tags") { pane in pane.taggedFiles == nil ? nil : .init(entries: …, isLoading: false) }
///     PaneEntrySources.shared.changed(paneID)      // the provider's answer for this pane is different now
///
/// A provider says `nil` for a pane it has nothing to do with; the first one that answers wins. The provider is asked on every
/// `PaneEntries.bind` (every change of the pane), so keep it a dictionary lookup.
final class PaneEntrySources {
    static let shared = PaneEntrySources()

    struct Result {
        var entries: [FileEntry]
        /// Still gathering: the status bar and views show their loading state.
        var isLoading = false
    }

    private final class Box { weak var entries: PaneEntries?; init(_ entries: PaneEntries) { self.entries = entries } }

    private var providers: [(id: String, provide: (PaneState) -> Result?)] = []
    private var targets: [PaneID: Box] = [:]

    func register(id: String, _ provide: @escaping (PaneState) -> Result?) {
        providers.removeAll { $0.id == id }
        providers.append((id, provide))
    }

    func result(for pane: PaneState) -> Result? {
        for provider in providers { if let result = provider.provide(pane) { return result } }
        return nil
    }

    /// `PaneEntries` registers itself so a provider can say "my answer changed".
    func add(_ entries: PaneEntries, for pane: PaneID) { targets[pane] = Box(entries) }

    func remove(_ pane: PaneID) { targets[pane] = nil }

    /// The provider's answer for `pane` changed: the pane shows it again.
    func changed(_ pane: PaneID) { targets[pane]?.entries?.sourceChanged() }

    /// Does a provider answer for this pane right now?
    func isActive(for pane: PaneState) -> Bool { result(for: pane) != nil }
}
