import Foundation

/// From a folder's raw listing to the rows a pane shows: hidden files dropped, then sorted — and the selection checked against
/// what is still there. Pure, so a pane can run it off the main thread when the folder is big (100,000 entries take ~0.2 s to
/// sort; the main thread must never wait for that).
public enum EntryPipeline {
    /// What to do with the selection once the rows are known.
    public enum PruneMode: Sendable {
        case none
        /// A fresh listing: drop what the folder no longer has and what the view hides.
        case goneAndHidden
        /// The pane only changed what it shows of the same folder (hidden files off, a filter): drop what the folder has but the
        /// view now hides; a selected path the listing does not have (yet) stays — the next fresh listing decides about it.
        case hiddenOnly
    }

    public struct Output: Sendable {
        /// The rows to show, in order.
        public var entries: [FileEntry]
        /// `entries` is exactly what the caller already shows: it keeps its own array (and everything that follows it).
        public var unchanged: Bool
        /// The selection without the entries that are gone; `nil` when nothing was asked or nothing changed.
        public var prunedSelection: [URL]?
    }

    /// - Parameters:
    ///   - source: the entries to filter and sort (the raw listing, or what the `entryFilters` left of it).
    ///   - listed: the raw listing — what exists on disk, for pruning the selection.
    ///   - previous: what the caller shows now, to tell `unchanged`.
    ///   - selection: the current selection; with a `prune` mode it is cut down (see `PruneMode`).
    public static func prepare(
        source: [FileEntry], listed: [FileEntry], hideHidden: Bool, sort: SortSpec, previous: [FileEntry],
        selection: [URL], prune: PruneMode
    ) -> Output {
        let visible = hideHidden ? source.filter { !$0.isHidden } : source
        let sorted = FinderOrder.sorted(visible, by: sort)
        var pruned: [URL]?
        if prune != .none, !selection.isEmpty {
            let shown = Set(sorted.lazy.map(\.url))
            let existing = Set(listed.lazy.map(\.url))
            let kept: [URL]
            switch prune {
            case .goneAndHidden: kept = selection.filter { existing.contains($0) && shown.contains($0) }
            case .hiddenOnly: kept = selection.filter { !existing.contains($0) || shown.contains($0) }
            case .none: kept = selection
            }
            if kept.count != selection.count { pruned = kept }
        }
        return Output(entries: sorted, unchanged: sorted == previous, prunedSelection: pruned)
    }

    @concurrent
    public static func prepareInBackground(
        source: [FileEntry], listed: [FileEntry], hideHidden: Bool, sort: SortSpec, previous: [FileEntry],
        selection: [URL], prune: PruneMode
    ) async -> Output {
        prepare(
            source: source, listed: listed, hideHidden: hideHidden, sort: sort, previous: previous, selection: selection,
            prune: prune)
    }
}

extension RowSelection {
    /// The rows of `entries` whose URL is in `urls` (the model's selection → the table's). A handful of URLs are looked up one by
    /// one; many go through a set, so a 100,000-row selection costs one pass.
    public static func rows(of urls: [URL], in entries: [FileEntry]) -> IndexSet {
        if urls.isEmpty || entries.isEmpty { return [] }
        var rows = IndexSet()
        if urls.count <= 4 {
            for url in urls { if let i = entries.firstIndex(where: { $0.url == url }) { rows.insert(i) } }
            return rows
        }
        let wanted = Set(urls)
        for (i, entry) in entries.enumerated() where wanted.contains(entry.url) { rows.insert(i) }
        return rows
    }
}
