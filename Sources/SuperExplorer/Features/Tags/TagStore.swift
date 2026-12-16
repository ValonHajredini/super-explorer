import AppKit
import Observation
import SuperExplorerCore

/// What the app knows about Finder tags: the tags of every file a view has asked about, kept in memory and read off the main
/// thread; the colours of named tags; the writes. **The seam every view that draws a file name uses** (see `TagDotsView`):
/// `TagStore.shared.tags(for: url)` answers at once from the cache (`nil` = not read yet — a read is queued and
/// `TagStore.didChange` / the `TagDotsView`s tell you when it lands).
@Observable
final class TagStore {
    static let shared = TagStore()

    /// Posted on the main thread after tags changed (a write of ours, another app's, a re-read that found a difference).
    /// `userInfo["paths"]` is the `Set<String>` of the normalised paths that changed.
    @ObservationIgnored static let didChange = Notification.Name("app.superexplorer.tags.didChange")

    /// The standard tags' names in the user's language (`NSWorkspace.fileLabels`).
    @ObservationIgnored private(set) var standard = StandardTags(names: NSWorkspace.shared.fileLabels)
    @ObservationIgnored private(set) var colorBook: TagColorBook

    /// Normalised path → the tags with their colours resolved (`[]` = read, untagged).
    @ObservationIgnored private var cache: [String: [FinderTag]] = [:]
    @ObservationIgnored private var pending = Set<String>()
    @ObservationIgnored private var flushScheduled = false
    /// Folder → the cached paths in it, and one subscription per folder so a tag changed behind our back (Finder, a terminal)
    /// is noticed: the listing re-lists on any change to a child (FSEvents says "xattr modified") and we re-read what we hold.
    @ObservationIgnored private var byFolder: [String: Set<String>] = [:]
    @ObservationIgnored private var subscriptions: [String: DirectoryListing.Subscription] = [:]
    @ObservationIgnored private var subscriptionOrder: [String] = []
    @ObservationIgnored private var paneLoop: ObservationLoop?
    /// A read started before a write of the same path finished must not undo it.
    @ObservationIgnored private var clock = 0
    @ObservationIgnored private var writtenAt: [String: Int] = [:]
    @ObservationIgnored private let writer = TagWriter()
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private var saveScheduled = false

    // test counters (`features.tags`)
    @ObservationIgnored private(set) var readBatches = 0
    @ObservationIgnored private(set) var filesRead = 0
    @ObservationIgnored private(set) var writes = 0
    @ObservationIgnored private(set) var rereads = 0
    /// Items whose tags could not be written (each one also said so in a sheet).
    @ObservationIgnored private(set) var failures = 0
    /// Undos / redos of tag edits that ran (the test driver).
    @ObservationIgnored private(set) var undoRestores = 0

    /// Bumped after every change a SwiftUI body might show (the sidebar's rows).
    private(set) var generation = 0

    static let maxCachedPaths = 20_000
    static let maxTrackedFolders = 8

    private struct Stored: Codable { var colors: [String: Int] }

    private init() {
        settings = AppServices.shared.settings
        let stored: Stored? = settings.get("tags")
        colorBook = TagColorBook(learned: stored?.colors ?? [:])
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshUntracked() }
        }
    }

    // MARK: reading

    /// The tags of `url` (colours resolved), `[]` when it has none, `nil` while they are being read — never blocks.
    func tags(for url: URL) -> [FinderTag]? {
        let path = url.fileNormalized.path
        if let known = cache[path] { return known }
        if pending.insert(path).inserted { scheduleFlush() }
        return nil
    }

    /// What is cached for `url`, with no side effect.
    func known(_ url: URL) -> [FinderTag]? { cache[url.fileNormalized.path] }

    /// How many tags `tagsNow` reads on the spot (on the main thread, a few microseconds each) before it answers "not known".
    static let readNowBudget = 1_000

    /// The tags of every URL, reading the ones not cached yet right now — for menus and popovers that need the answer this instant (the
    /// selection's coverage when a right-click menu is built). At most `readNowBudget` files are read here: past that an item is `nil`
    /// (not known — a ⌘A of 100,000 files must not stall the menu), and `TagCoverage.of(_:inPartlyKnown:)` then never offers to take
    /// a tag off everything. Callers ask once and keep the answer (the popover does), not once per line they draw.
    func tagsNow(for urls: [URL]) -> [[FinderTag]?] {
        var budget = Self.readNowBudget
        return urls.map { url in
            let path = url.fileNormalized.path
            if let known = cache[path] { return known }
            guard budget > 0 else { return nil }
            budget -= 1
            let resolved = TagStorage.read(url).map { colorBook.resolved($0, standard: standard) }
            store(path, resolved)
            return resolved
        }
    }

    /// The colour to draw for a tag known only by its name: a standard colour, else what a file once showed, else none.
    func color(named name: String) -> TagColor { colorBook.color(named: name, standard: standard) }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(8))
            self?.flush()
        }
    }

    private func flush() {
        flushScheduled = false
        guard !pending.isEmpty else { return }
        let batch = Array(pending.prefix(400))
        pending.subtract(batch)
        let started = clock
        readBatches += 1
        Task { [weak self] in
            let read = await Self.read(paths: batch)
            guard let self else { return }
            self.filesRead += batch.count
            self.merge(read, startedAt: started)
            if !self.pending.isEmpty { self.scheduleFlush() }
        }
    }

    /// Reads the tags of `paths` off the main thread.
    @concurrent private static func read(paths: [String]) async -> [String: [FinderTag]] {
        var out: [String: [FinderTag]] = [:]
        out.reserveCapacity(paths.count)
        for path in paths { out[path] = TagStorage.read(URL(fileURLWithPath: path)) }
        return out
    }

    /// Takes what a read found; posts the paths whose tags are not what the cache said. `startedAt`: reads that began before a
    /// write of the same path finished are dropped for that path.
    private func merge(_ read: [String: [FinderTag]], startedAt: Int) {
        var changed = Set<String>()
        var learned = false
        for (path, raw) in read {
            if let wrote = writtenAt[path], wrote > startedAt { continue }
            learned = colorBook.learn(raw) || learned
        }
        for (path, raw) in read {
            if let wrote = writtenAt[path], wrote > startedAt { continue }
            let resolved = raw.map { colorBook.resolved($0, standard: standard) }
            if cache[path] != resolved { changed.insert(path) }
            store(path, resolved)
        }
        if learned { saveColorsSoon() }
        if !changed.isEmpty { post(changed) }
    }

    /// Reads one file's tags to learn the colours of its named tags (the sidebar's probe); the cache is not touched.
    func learnColor(from url: URL) async {
        let read = await Self.read(paths: [url.fileNormalized.path])
        for raw in read.values where colorBook.learn(raw) { saveColorsSoon() }
    }

    private func store(_ path: String, _ tags: [FinderTag]) {
        if cache.count >= Self.maxCachedPaths { forgetFarthest() }
        cache[path] = tags
        let folder = (path as NSString).deletingLastPathComponent
        byFolder[folder, default: []].insert(path)
        track(folder: folder)
    }

    /// The cache is full: drop everything but what the tracked folders hold.
    private func forgetFarthest() {
        let keep = Set(subscriptionOrder)
        cache = cache.filter { keep.contains(($0.key as NSString).deletingLastPathComponent) }
        byFolder = byFolder.filter { keep.contains($0.key) }
    }

    private func post(_ paths: Set<String>) {
        generation += 1
        TagDotsView.refresh(paths)
        NotificationCenter.default.post(name: Self.didChange, object: self, userInfo: ["paths": paths])
    }

    // MARK: following changes made behind our back

    /// Follow `folder` — but only a folder some pane shows: its listing is already kept up to date for that pane (one more subscription
    /// costs nothing), whereas a folder only a "files tagged X" list reaches would be listed just for this, hundreds of times over. Those
    /// files are read again when the app comes forward (`refreshUntracked`).
    private func track(folder: String) {
        if subscriptions[folder] != nil {
            if let i = subscriptionOrder.firstIndex(of: folder), i != subscriptionOrder.count - 1 {
                subscriptionOrder.remove(at: i)
                subscriptionOrder.append(folder)
            }
            return
        }
        guard shownFolders().contains(folder) else { return }
        let listing = AppServices.shared.directories.listing(for: URL(fileURLWithPath: folder, isDirectory: true))
        subscriptions[folder] = listing.subscribe(refreshing: false) { [weak self] in self?.folderChanged(folder) }
        subscriptionOrder.append(folder)
        startWatchingPanes()
        while subscriptionOrder.count > Self.maxTrackedFolders { release(subscriptionOrder[0]) }
    }

    /// Stop following `folder` and forget its tags (they are read again when it is shown again).
    private func release(_ folder: String) {
        subscriptions[folder]?.cancel()
        subscriptions[folder] = nil
        subscriptionOrder.removeAll { $0 == folder }
        for path in byFolder[folder] ?? [] { cache[path] = nil }
        byFolder[folder] = nil
    }

    /// The folders some pane of some window shows now (normalised paths). Reads the model, so inside `ObservationLoop` it re-runs on a
    /// navigation.
    private func shownFolders() -> Set<String> {
        var shown = Set<String>()
        for controller in AppServices.shared.windows.controllers {
            for tab in controller.context.model.state.tabs {
                for pane in tab.panes { shown.insert(pane.path.fileNormalized.path) }
            }
        }
        return shown
    }

    /// A followed folder keeps its FSEvents stream alive (a subscribed listing is a watched one), and the app promises that only the
    /// folders on screen are watched (S0.1 `watchesDoNotLeak`): the moment no pane shows a folder any more it is let go.
    private func startWatchingPanes() {
        guard paneLoop == nil else { return }
        paneLoop = ObservationLoop { [weak self] in
            guard let self else { return }
            let shown = self.shownFolders()
            for folder in self.subscriptionOrder where !shown.contains(folder) { self.release(folder) }
        }
        // a window that closes takes its panes with it (the window list is not observable)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let shown = self.shownFolders()
                for folder in self.subscriptionOrder where !shown.contains(folder) { self.release(folder) }
            }
        }
    }

    /// The app came forward: another program may have changed tags of files no pane's folder covers (a tag list's files).
    private func refreshUntracked() {
        let untracked = cache.keys.filter { subscriptions[($0 as NSString).deletingLastPathComponent] == nil }
        guard !untracked.isEmpty else { return }
        let batch = Array(untracked.prefix(2_000))
        let started = clock
        rereads += 1
        Task { [weak self] in
            let read = await Self.read(paths: batch)
            self?.merge(read, startedAt: started)
        }
    }

    /// The folder's listing finished again (something in it changed on disk): read the tags we hold for its children once more.
    private func folderChanged(_ folder: String) {
        guard let paths = byFolder[folder], !paths.isEmpty else { return }
        let batch = Array(paths.prefix(2_000))
        let started = clock
        rereads += 1
        Task { [weak self] in
            let read = await Self.read(paths: batch)
            self?.merge(read, startedAt: started)
        }
    }

    // MARK: colours

    private func saveColorsSoon() {
        TagSidebarModel.shared.colorsChanged()  // a colour was learned: the sidebar's rows follow
        guard !saveScheduled else { return }
        saveScheduled = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self else { return }
            self.saveScheduled = false
            try? self.settings.set("tags", Stored(colors: self.colorBook.learned))
        }
    }

    // MARK: writing

    enum Operation: Sendable {
        /// Add the tag to every item that lacks it (it keeps the item's other tags).
        case add(FinderTag)
        /// Take the tag called this off every item that has it.
        case remove(String)
        /// Make these names the item's tags exactly (the "Tags…" field): existing entries keep their colours.
        case set([String])
        /// Folder Color (X16): the standard colour tags go, the chosen colour's standard tag is put LAST so it wins (`FolderColor.setting`);
        /// `nil` = No Color. Every other tag stays.
        case folderColor(TagColor?)
    }

    struct Outcome {
        var changed: [URL] = []
        var failed: [URL] = []
        /// An undo / redo only: the items left alone because their tags were changed since (or they are gone).
        var leftAlone: [URL] = []
    }

    /// Applies `operation` to `urls` off the main thread, one write at a time for the whole app, then updates the cache and tells
    /// everybody. A file whose tags cannot be changed is reported, never half-written. Returns what changed and what failed.
    @discardableResult
    func apply(_ operation: Operation, to urls: [URL], alertOn window: NSWindow? = nil) async -> Outcome {
        let targets = urls.map(\.fileNormalized)
        guard !targets.isEmpty else { return Outcome() }
        let standard = standard
        let book = colorBook
        let edit: @Sendable ([String]) -> [String]
        switch operation {
        case .add(let tag):
            let colored = FinderTag(name: tag.name, color: tag.color == .none ? book.color(named: tag.name, standard: standard) : tag.color)
            edit = { TagEdit.adding(colored, to: $0) }
        case .remove(let name):
            edit = { TagEdit.removing(name, from: $0) }
        case .set(let names):
            edit = { TagEdit.making($0, hold: names) { book.color(named: $0, standard: standard) } }
        case .folderColor(let color):
            edit = { FolderColor.setting(color, in: $0, standard: standard) }
        }
        let results = await writer.perform(targets, edit)
        // what each file held before and holds now: one step of the app's undo history (U1's `UndoManager`), Finder's wording
        let steps = results.compactMap { url, before, change -> TagUndoStep.File? in
            guard let before, case .done(let after) = change, after != before else { return nil }
            return TagUndoStep.File(url: url, before: before, after: after)
        }
        if !steps.isEmpty { TagUndo.record(TagUndoStep(files: steps, actionName: TagUndo.actionName(operation, files: steps))) }
        return absorb(results.map { ($0.0, $0.2) }, names: operation, alertOn: window)
    }

    /// Undo or redo of a tag edit (`TagUndo`): each file gets `wanted` back while it still holds `expected`; a file whose tags were
    /// changed since is left alone. One write at a time with every other tag write, then the cache and everybody learn of it.
    @discardableResult
    func restore(_ files: [(url: URL, expected: [String], wanted: [String])], alertOn window: NSWindow?) async -> Outcome {
        let (results, leftAlone) = await writer.restore(files)
        undoRestores += 1
        let names = Set(files.flatMap { ($0.expected + $0.wanted).map(TagCodec.name(ofRaw:)) })
        var outcome = absorb(results, names: .set(Array(names)), alertOn: window)
        outcome.leftAlone = leftAlone
        return outcome
    }

    /// The cache, the colour book, the lists and the sidebar take in what a write left on each file.
    private func absorb(_ results: [(URL, TagStorage.Change)], names operation: Operation, alertOn window: NSWindow?) -> Outcome {
        writes += 1
        clock += 1
        var outcome = Outcome()
        var changed = Set<String>()
        var learned = false
        for (url, result) in results {
            let path = url.path
            switch result {
            case .done(let raws):
                let tags = raws.map(TagCodec.parse)
                learned = colorBook.learn(tags) || learned
                let resolved = tags.map { colorBook.resolved($0, standard: standard) }
                writtenAt[path] = clock
                if cache[path] != resolved { changed.insert(path) }
                store(path, resolved)
                outcome.changed.append(url)
            case .failed:
                outcome.failed.append(url)
            }
        }
        if learned { saveColorsSoon() }
        if writtenAt.count > 5_000 { writtenAt.removeAll() }
        if !changed.isEmpty { post(changed) }
        if !outcome.failed.isEmpty {
            failures += outcome.failed.count
            TagAlerts.cannotChange(outcome.failed, on: window)
        }
        TagSidebarModel.shared.tagsWereWritten(operation)
        TagPanes.shared.tagsChanged(changed)
        return outcome
    }

    /// For the test driver.
    var cachedCount: Int { cache.count }
    var trackedFolders: [String] { subscriptionOrder }
    /// How many listings each followed folder has finished (the test driver: following a folder's tags must not list it again).
    var trackedListingRefreshes: [String: Int] {
        Dictionary(uniqueKeysWithValues: subscriptionOrder.map {
            ($0, AppServices.shared.directories.listing(for: URL(fileURLWithPath: $0, isDirectory: true)).completedRefreshes)
        })
    }
}

/// The only place tags are written: one write at a time for the whole app (two quick toggles would each read, change and write, and
/// one change would be lost), off the main thread.
actor TagWriter {
    func perform(_ urls: [URL], _ edit: @Sendable ([String]) -> [String]) -> [(URL, [String]?, TagStorage.Change)] {
        urls.map { url in
            let (before, change) = TagStorage.changeKeepingBefore(url, edit)
            return (url, before, change)
        }
    }

    /// An undo / redo: a file whose tags changed since is left alone (neither done nor failed: it comes back in `leftAlone`).
    func restore(_ files: [(url: URL, expected: [String], wanted: [String])]) -> (results: [(URL, TagStorage.Change)], leftAlone: [URL]) {
        var results: [(URL, TagStorage.Change)] = []
        var leftAlone: [URL] = []
        for file in files {
            switch TagStorage.restore(file.url, expected: file.expected, wanted: file.wanted) {
            case .done: results.append((file.url, .done(file.wanted)))
            case .failed: results.append((file.url, .failed))
            case .changedSince: leftAlone.append(file.url)
            }
        }
        return (results, leftAlone)
    }
}

enum TagAlerts {
    /// "The tags of “a.txt” can’t be changed." + why, in plain words (a read-only disk, a locked item), as a sheet on the window.
    static func cannotChange(_ urls: [URL], on window: NSWindow?) {
        let reasons = urls.map(reason)
        let text = TagWriteFailure.message(names: urls.map(\.lastPathComponent), reasons: reasons)
        PlainAlert.present(on: window, title: text.title, detail: text.detail, buttons: [String(localized: "OK")], style: .warning) { _ in }
    }

    /// Why a write failed — asked only after it did (a couple of resource values per failed item).
    private static func reason(_ url: URL) -> TagWriteFailure {
        var url = url
        url.removeAllCachedResourceValues()
        let values = try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey, .volumeLocalizedNameKey, .isUserImmutableKey])
        if values?.volumeIsReadOnly == true { return .readOnlyVolume(volume: values?.volumeLocalizedName ?? url.lastPathComponent) }
        if values?.isUserImmutable == true { return .locked }
        return .other
    }
}
