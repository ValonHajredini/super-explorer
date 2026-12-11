import AppKit
import SuperExplorerCore

/// "Files tagged Red": a pane that lists every file with a tag instead of its folder (Hap's E11.1, Q2.9). The tag is part of the pane's
/// state (`PaneState.taggedFiles`, so Back closes it first and any navigation ends it); the files are this class's answer to
/// `PaneEntrySources`, so the pane's own view — list or icons, with selection, Quick Look, the context menu — shows them.
final class TagPanes {
    static let shared = TagPanes()

    private struct Listing {
        var tag: String
        var entries: [FileEntry] = []
        var isLoading = true
        var task: Task<Void, Never>?
    }

    private var listings: [PaneID: Listing] = [:]
    private(set) var opened = 0

    private init() {
        PaneEntrySources.shared.register(id: "tags") { [unowned self] pane in self.result(for: pane) }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadAll() }
        }
    }

    // MARK: opening and closing

    /// List the files tagged `name` in `paneID`.
    func open(_ name: String, in paneID: PaneID, model: BrowserModel) {
        listings[paneID]?.task?.cancel()
        listings[paneID] = Listing(tag: name)
        opened += 1
        model.setTaggedFiles(paneID, name)
        listings[paneID]?.task = Task { [weak self] in await self?.load(name, in: paneID, quiet: false) }
    }

    /// Back to the folder.
    func close(_ paneID: PaneID, model: BrowserModel) {
        model.setTaggedFiles(paneID, nil)
    }

    /// The tag the pane is listing right now (the sidebar row of that tag is highlighted).
    func tag(of pane: PaneState) -> String? { pane.taggedFiles }

    func count(in paneID: PaneID) -> Int { listings[paneID]?.entries.count ?? 0 }
    func isLoading(_ paneID: PaneID) -> Bool { listings[paneID]?.isLoading ?? false }

    // MARK: the entry source

    private func result(for pane: PaneState) -> PaneEntrySources.Result? {
        guard let tag = pane.taggedFiles else {
            if let stale = listings.removeValue(forKey: pane.id) { stale.task?.cancel() }
            return nil
        }
        if let listing = listings[pane.id], TagNames.same(listing.tag, tag) {
            return PaneEntrySources.Result(entries: listing.entries, isLoading: listing.isLoading)
        }
        return PaneEntrySources.Result(entries: [], isLoading: true)
    }

    // MARK: loading

    private func load(_ name: String, in paneID: PaneID, quiet: Bool) async {
        let urls = await TagIndexes.current.files(tagged: name, limit: TagIndexes.maxFiles)
        guard !Task.isCancelled, let listing = listings[paneID], TagNames.same(listing.tag, name) else { return }
        // Spotlight can be a moment behind the disk: the list is judged by what the files say now
        let found = await Self.describe(urls, tag: name)
        guard !Task.isCancelled, let current = listings[paneID], TagNames.same(current.tag, name) else { return }
        listings[paneID]?.entries = found
        listings[paneID]?.isLoading = false
        PaneEntrySources.shared.changed(paneID)
    }

    /// The entries of the files that really carry the tag, read off the main thread.
    @concurrent private static func describe(_ urls: [URL], tag: String) async -> [FileEntry] {
        var entries: [FileEntry] = []
        for url in urls {
            guard TagStorage.read(url).contains(where: { TagNames.same($0.name, tag) }) else { continue }
            if let entry = DirectoryLister.entry(for: url) { entries.append(entry) }
        }
        return entries
    }

    /// The app came forward: another app may have changed tags meanwhile.
    private func reloadAll() {
        for (paneID, listing) in listings where !listing.isLoading {
            let name = listing.tag
            listings[paneID]?.task?.cancel()
            listings[paneID]?.task = Task { [weak self] in await self?.load(name, in: paneID, quiet: true) }
        }
    }

    /// Tags of these paths changed (a write of ours, a re-read that found a difference): a file that now has the tag joins the list at
    /// once, one that lost it leaves — Spotlight needs a moment to notice, the person does not.
    func tagsChanged(_ paths: Set<String>) {
        guard !paths.isEmpty, !listings.isEmpty else { return }
        for (paneID, listing) in listings where !listing.isLoading {
            var entries = listing.entries
            var changed = false
            for path in paths {
                let url = URL(fileURLWithPath: path)
                let has = TagStore.shared.known(url)?.contains { TagNames.same($0.name, listing.tag) } ?? false
                let at = entries.firstIndex { $0.url.path == path }
                if has, at == nil, let entry = DirectoryLister.entry(for: url) {
                    entries.append(entry)
                    changed = true
                } else if !has, let at {
                    entries.remove(at: at)
                    changed = true
                }
            }
            if changed {
                listings[paneID]?.entries = entries
                PaneEntrySources.shared.changed(paneID)
            }
        }
    }
}
