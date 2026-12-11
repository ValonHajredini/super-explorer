import AppKit
import Observation
import SuperExplorerCore

/// An item of the browser: a folder (a branch whose contents are the next column) or a file / package (a leaf, shown by the
/// preview). One node per URL for as long as the browser needs it, so `NSBrowser` always gets the same object back for the
/// same file — its columns remember items by identity.
final class ColumnNode: NSObject {
    nonisolated let url: URL
    /// What the listing says about it; `nil` for the browser's root folder, which no listing names.
    private(set) var entry: FileEntry?

    init(url: URL, entry: FileEntry?) {
        self.url = url.fileNormalized
        self.entry = entry
    }

    var name: String { entry?.name ?? FileManager.default.displayName(atPath: url.path) }
    /// Folders are branches; packages are files (Hap's Q2.1).
    var isLeaf: Bool { entry.map { !$0.isDirectory } ?? false }

    /// Take a fresh listing entry. Returns whether anything the browser or the preview shows changed.
    @discardableResult
    func update(_ entry: FileEntry) -> Bool {
        guard self.entry != entry else { return false }
        self.entry = entry
        return true
    }

    nonisolated override var hash: Int { url.hashValue }
    nonisolated override func isEqual(_ object: Any?) -> Bool { (object as? ColumnNode)?.url == url }
    nonisolated override var description: String { "ColumnNode(\(url.path))" }
}

/// The nodes of one browser, by URL.
final class ColumnNodes {
    private var byURL: [URL: ColumnNode] = [:]

    /// The node for `entry`, created on first use and updated in place afterwards.
    func node(for entry: FileEntry) -> ColumnNode {
        let key = entry.url.fileNormalized
        if let existing = byURL[key] {
            existing.update(entry)
            return existing
        }
        let node = ColumnNode(url: key, entry: entry)
        byURL[key] = node
        return node
    }

    /// The root folder's node (no entry), or the one the parent listing already made.
    func folderNode(for url: URL) -> ColumnNode {
        let key = url.fileNormalized
        if let existing = byURL[key] { return existing }
        let node = ColumnNode(url: key, entry: nil)
        byURL[key] = node
        return node
    }

    func existing(_ url: URL) -> ColumnNode? { byURL[url.fileNormalized] }


    /// Let go of the nodes of a folder nobody lists any more (a long session must not keep every folder it ever showed).
    func forget(_ nodes: [ColumnNode]) {
        for node in nodes { byURL[node.url] = nil }
    }
}

/// What one column lists: a folder's entries as the list would show them — hidden files dropped unless the pane shows them,
/// the `entryFilters` applied, Finder order by the pane's sort — kept in step with the directory service, which watches the
/// folder while this subscribes. `onChange` fires when the entries (or whether they loaded) changed.
final class ColumnFolder {
    let url: URL
    let node: ColumnNode
    private(set) var entries: [FileEntry] = []
    private(set) var children: [ColumnNode] = []
    /// The rows as they were before the change `onChange` is telling about. The browser still shows THOSE rows until its column
    /// is reloaded, so "which items are selected" has to be read off them — row 3 of the new listing is another file.
    private(set) var childrenBeforeChange: [ColumnNode] = []
    private var rowByURL: [URL: Int] = [:]
    private(set) var isLoaded = false
    private(set) var failure: (message: String, code: Int)?
    var onChange: (@MainActor () -> Void)?

    private let nodes: ColumnNodes
    private let listing: DirectoryListing
    private var subscription: DirectoryListing.Subscription?
    private var pane: PaneState

    init(url: URL, pane: PaneState, nodes: ColumnNodes) {
        self.url = url.fileNormalized
        self.nodes = nodes
        self.pane = pane
        self.node = nodes.folderNode(for: url)
        self.listing = AppServices.shared.directories.listing(for: url)
        // what the cache has, at once; the subscription refreshes underneath
        recompute(notify: false)
        subscription = listing.subscribe { [weak self] in self?.recompute(notify: true) }
    }


    func stop() {
        subscription?.cancel()
        subscription = nil
        onChange = nil
    }

    /// The pane's hidden flag or sort changed.
    func update(pane: PaneState) {
        guard pane.showHidden != self.pane.showHidden || pane.sort != self.pane.sort else { return }
        self.pane = pane
        recompute(notify: true)
    }

    /// The row of `url` in this column, if the column lists it (a dictionary: a type-select over thousands of rows asks a lot).
    func row(of url: URL) -> Int? { rowByURL[url.fileNormalized] }

    /// The entry of `url`, if the column lists it.
    func entry(of url: URL) -> FileEntry? { row(of: url).map { entries[$0] } }

    /// Whether the folder holds `url` on disk as far as its listing knows — shown or not (a hidden folder the pane stands in is
    /// not in `entries`, and is still there).
    func holds(_ url: URL) -> Bool {
        let key = url.fileNormalized
        return listing.entries.contains { $0.url.fileNormalized == key }
    }

    private func recompute(notify: Bool) {
        // a column lists ITS folder, so the filters see a pane standing in it
        let here = PaneState(id: pane.id, path: url, viewMode: pane.viewMode, sort: pane.sort, showHidden: pane.showHidden)
        var raw = listing.entries
        if !pane.showHidden { raw = raw.filter { !$0.isHidden } }
        for contribution in AppRegistry.shared.entryFilters.items {
            if let filter = contribution.filter(here) { raw = filter(raw) }
        }
        let sorted = FinderOrder.sorted(raw, by: pane.sort)
        var changed = false
        childrenBeforeChange = children
        if sorted != entries {
            entries = sorted
            children = sorted.map { nodes.node(for: $0) }
            rowByURL = Dictionary(sorted.enumerated().map { ($1.url.fileNormalized, $0) }, uniquingKeysWith: { first, _ in first })
            changed = true
        }
        let loaded = listing.hasLoaded
        if loaded != isLoaded {
            isLoaded = loaded
            changed = true
        }
        var failed: (message: String, code: Int)?
        if let f = listing.failure, case .message(let m, let code) = f { failed = (m, code) }
        if failed?.message != failure?.message || failed?.code != failure?.code {
            failure = failed
            changed = true
        }
        if changed, notify { onChange?() }
    }
}
