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

        /// The check that does the work of both (`goneAndHidden` drops everything `hiddenOnly` drops).
        public func covering(_ other: PruneMode) -> PruneMode {
            if self == .goneAndHidden || other == .goneAndHidden { return .goneAndHidden }
            if self == .hiddenOnly || other == .hiddenOnly { return .hiddenOnly }
            return .none
        }
    }

    public struct Output: Sendable {
        /// The rows to show, in order.
        public var entries: [FileEntry]
        /// `entries` is exactly what the caller already shows: it keeps its own array (and everything that follows it).
        public var unchanged: Bool
        /// The selection without the entries that are gone; `nil` when nothing was asked or nothing changed.
        public var prunedSelection: [URL]?
        /// URL → row of `entries`, when it was asked for (`buildIndex`) and the rows changed.
        public var index: EntryIndex?
        /// Every row was selected, in the old order, and the same rows came back in a new one (⌘A, then a sort): the selection in
        /// the new order, so that whoever reads it next sees "all of them" at a glance instead of looking up 100,000 URLs.
        public var reorderedSelection: [URL]?
    }

    /// - Parameters:
    ///   - source: the entries to filter and sort (the raw listing, or what the `entryFilters` left of it).
    ///   - listed: the raw listing — what exists on disk, for pruning the selection.
    ///   - previous: what the caller shows now, to tell `unchanged`.
    ///   - selection: the current selection; with a `prune` mode it is cut down (see `PruneMode`).
    ///   - buildIndex: also build the rows' `EntryIndex` (a big list, prepared off the main thread: the index then costs the main thread nothing).
    ///   - folderSizes: FS1 — the measured size of every folder, when the list is sorted by Size with Show Folder Sizes on: folders then
    ///     sort by it (`FolderSizeRanking`), unmeasured ones last. `nil` = the folders sort by what the listing says.
    public static func prepare(
        source: [FileEntry], listed: [FileEntry], hideHidden: Bool, sort: SortSpec, previous: [FileEntry],
        selection: [URL], prune: PruneMode, buildIndex: Bool = false, folderSizes: [URL: Int64]? = nil
    ) -> Output {
        let visible = hideHidden ? source.filter { !$0.isHidden } : source
        let sorted: [FileEntry]
        if let folderSizes, sort.key == .size {
            sorted = FolderSizeRanking.sorted(visible, by: sort, sizes: folderSizes)
        } else {
            sorted = FinderOrder.sorted(visible, by: sort)
        }
        var pruned: [URL]?
        if prune != .none, !selection.isEmpty {
            // What the view leaves out of the listing is usually nothing or a handful of dot-files, so the check is "is it one of those?" —
            // never a set of all 100,000 shown rows, which costs more than the sort (a re-sort with ⌘A selected must stay cheap).
            let excluded = excludedURLs(source: source, listed: listed, hideHidden: hideHidden)
            var kept = selection
            if prune == .goneAndHidden {
                let existing = Set(listed.lazy.map(\.url))
                kept = selection.filter { existing.contains($0) && !excluded.contains($0) }
            } else if !excluded.isEmpty {
                kept = selection.filter { !excluded.contains($0) }
            }
            if kept.count != selection.count { pruned = kept }
        }
        let unchanged = sorted == previous
        let index = buildIndex && !unchanged ? EntryIndex(sorted) : nil
        var reordered: [URL]?
        if pruned == nil, !unchanged, sorted.count == previous.count, RowSelection.isWholeList(selection, of: previous) {
            let rows = index ?? EntryIndex(sorted)
            if previous.allSatisfy({ rows.row(of: $0.url) != nil }) { reordered = sorted.map(\.url) }
        }
        return Output(entries: sorted, unchanged: unchanged, prunedSelection: pruned, index: index, reorderedSelection: reordered)
    }

    /// The entries of the raw listing the view does not show: the hidden ones (when hidden files are off) and whatever an
    /// `entryFilters` contribution dropped (`source` is the listing after the filters ran).
    private static func excludedURLs(source: [FileEntry], listed: [FileEntry], hideHidden: Bool) -> Set<URL> {
        var out = Set<URL>()
        if hideHidden { for entry in source where entry.isHidden { out.insert(entry.url) } }
        if source.count != listed.count {
            let kept = Set(source.lazy.map(\.url))
            for entry in listed where !kept.contains(entry.url) { out.insert(entry.url) }
        }
        return out
    }

    @concurrent
    public static func prepareInBackground(
        source: [FileEntry], listed: [FileEntry], hideHidden: Bool, sort: SortSpec, previous: [FileEntry],
        selection: [URL], prune: PruneMode, folderSizes: [URL: Int64]? = nil
    ) async -> Output {
        prepare(
            source: source, listed: listed, hideHidden: hideHidden, sort: sort, previous: previous, selection: selection,
            prune: prune, buildIndex: true, folderSizes: folderSizes)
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
