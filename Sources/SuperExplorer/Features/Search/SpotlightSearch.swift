import AppKit
import SuperExplorerCore

/// "This Mac": the search goes through Spotlight (`NSMetadataQuery`) and matches NAMES (`kMDItemFSName` contains the text, case
/// and accents ignored by Spotlight itself) — and, with S2's "Name and contents", the indexed text (`kMDItemTextContent`). Results arrive
/// in batches like the folder walk's — the same `SearchEvent`s — so the results view does not know the difference. Hits carry their own
/// absolute folder in `relativeFolder` (there is no root). S2's filters are applied to every hit as it is turned into an entry.
enum SpotlightSearch {
    /// Runs on the main actor (an `NSMetadataQuery` works on the run loop of the thread that starts it). Cancelling the consumer
    /// stops the query.
    static func run(
        query: String, includeHidden: Bool, skipNames: Set<String>, home: URL, maxResults: Int, contents: ContentSearchOptions? = nil, filters: [SearchFilter] = []
    ) -> AsyncStream<SearchEvent> {
        if let stub = AppServices.shared.environment.spotlightRoot {
            return walkStub(stub, query: query, includeHidden: includeHidden, skipNames: skipNames, maxResults: maxResults, contents: contents, filters: filters)
        }
        let reader = contents.flatMap { ContentReader(query: query, options: $0) }
        let judge = SpotlightJudge(matcher: NameMatcher(query: query), reader: reader, filters: SearchFilterSet(filters))
        return AsyncStream(bufferingPolicy: .unbounded) { continuation in
            let chunks = AsyncStream<[String]>.makeStream(bufferingPolicy: .unbounded)
            let host = SpotlightQueryHost(text: query, contents: contents != nil, sink: chunks.continuation)
            let consumer = Task {
                let started = ContinuousClock.now
                var total = 0
                var truncated = false
                for await paths in chunks.stream {
                    if Task.isCancelled { break }
                    let room = max(0, maxResults - total)
                    // one more than there is room for says "truncated"; Spotlight's chunk may hold tens of thousands of paths, and each hit
                    // past the cap would still cost a stat — and, for "Name and contents", the read for its snippet
                    let hits = await spotlightHits(paths, includeHidden: includeHidden, skipNames: skipNames, judge: judge, limit: room + 1)
                    if hits.count > room { truncated = true }
                    let taken = Array(hits.prefix(room))
                    total += taken.count
                    if !taken.isEmpty { continuation.yield(.hits(taken)) }
                    if truncated {
                        host.stop()
                        break
                    }
                }
                let elapsed = ContinuousClock.now - started
                let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                // no "files over 8 MB were not searched inside" here: Spotlight's index did search them — the reader only fetches snippets,
                // and what it leaves unread is a hit without a snippet, not a file the search missed
                continuation.yield(.finished(SearchSummary(total: total, truncated: truncated, elapsed: seconds, cancelled: Task.isCancelled)))
                continuation.finish()
            }
            continuation.onTermination = { _ in
                consumer.cancel()
                Task { @MainActor in host.stop() }
            }
            host.start()
        }
    }
}

extension SpotlightSearch {
    /// `SE_SPOTLIGHT_ROOT` (e2e only): the folder walk over a fixture stands in for the index, and its hits say where they are the
    /// way Spotlight's do (the absolute folder in `relativeFolder`), so a test sees the whole "This Mac" path of the app.
    static func walkStub(
        _ root: URL, query: String, includeHidden: Bool, skipNames: Set<String>, maxResults: Int, contents: ContentSearchOptions? = nil, filters: [SearchFilter] = []
    ) -> AsyncStream<SearchEvent> {
        let request = SearchRequest(
            root: root, query: query, scope: .subfolders, skipNames: skipNames, includeHidden: includeHidden, maxResults: maxResults, contents: contents, filters: filters)
        let inner = SearchEngine.run(request)
        return AsyncStream { continuation in
            let task = Task {
                for await event in inner {
                    switch event {
                    case .hits(let hits):
                        continuation.yield(
                            .hits(
                                hits.map {
                                    SearchHit(
                                        entry: $0.entry, relativeFolder: $0.entry.url.parentFolder.path, note: $0.note, matchCount: $0.matchCount, matchLine: $0.matchLine)
                                }))
                    case .finished: continuation.yield(event)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// The query itself, on the main actor: hands over the paths it has found so far, in chunks, and ends the chunk stream when
/// Spotlight says it has gathered everything.
final class SpotlightQueryHost {
    private let query = NSMetadataQuery()
    private let text: String
    private let contents: Bool
    private let sink: AsyncStream<[String]>.Continuation
    private var observers: [NSObjectProtocol] = []
    private var processed = 0
    private var stopped = false

    init(text: String, contents: Bool = false, sink: AsyncStream<[String]>.Continuation) {
        self.text = text
        self.contents = contents
        self.sink = sink
    }

    /// Spotlight's own name for the text of a document (an importer reads it out of text files, PDFs, Word documents…).
    static let textContentKey = "kMDItemTextContent"

    func start() {
        // matches the name, ignoring case and diacritics — and, for "Name and contents", the indexed text the same way: CONTAINS, like the
        // folder walk (BEGINSWITH would only match the start of a word — measured: "yrigh" 7 hits against 155,000 for CONTAINS — so "auth"
        // would find "OAuth" in a folder and not on this Mac)
        let byName = NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemFSNameKey, text)
        query.predicate =
            contents
            ? NSCompoundPredicate(orPredicateWithSubpredicates: [byName, NSPredicate(format: "%K CONTAINS[cd] %@", Self.textContentKey, text)])
            : byName
        query.searchScopes = [NSMetadataQueryLocalComputerScope]
        let center = NotificationCenter.default
        for name in [NSNotification.Name.NSMetadataQueryGatheringProgress, NSNotification.Name.NSMetadataQueryDidUpdate] {
            observers.append(
                center.addObserver(forName: name, object: query, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.drain() }
                })
        }
        observers.append(
            center.addObserver(forName: NSNotification.Name.NSMetadataQueryDidFinishGathering, object: query, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.drain()
                    self?.stop()
                }
            })
        if !query.start() { stop() }
    }

    /// The paths gathered since the last call.
    private func drain() {
        guard !stopped else { return }
        query.disableUpdates()
        defer { query.enableUpdates() }
        let count = query.resultCount
        guard count > processed else { return }
        var paths: [String] = []
        paths.reserveCapacity(count - processed)
        for index in processed..<count {
            if let item = query.result(at: index) as? NSMetadataItem, let path = item.value(forAttribute: NSMetadataItemPathKey) as? String {
                paths.append(path)
            }
        }
        processed = count
        sink.yield(paths)
    }

    /// Stops the query and ends the chunk stream (idempotent).
    func stop() {
        guard !stopped else { return }
        stopped = true
        query.stop()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        sink.finish()
    }
}

/// Turns Spotlight's paths into hits (a stat each), off the main thread. Leaves out what a folder search never shows: hidden
/// entries and anything below a hidden or skipped folder, anything inside a package (a package is a file).
@concurrent
func spotlightHits(_ paths: [String], includeHidden: Bool, skipNames: Set<String>, judge: SpotlightJudge? = nil, limit: Int = .max) async -> [SearchHit] {
    var hits: [SearchHit] = []
    for path in paths {
        if hits.count >= limit || Task.isCancelled { break }
        let components = path.split(separator: "/").map(String.init)
        guard let name = components.last else { continue }
        let ancestors = components.dropLast()
        if ancestors.contains(where: { skipNames.contains($0) || Packages.isPackageName($0) || (!includeHidden && $0.hasPrefix(".")) }) { continue }
        if !includeHidden, name.hasPrefix(".") { continue }
        guard let entry = DirectoryLister.entry(for: URL(fileURLWithPath: path)) else { continue }
        if (entry.isDirectory || entry.isSymlink) && skipNames.contains(name) { continue }
        if !includeHidden, entry.isHidden { continue }
        var hit = SearchHit(entry: entry, relativeFolder: "/" + ancestors.joined(separator: "/"))
        if let judge {
            if !judge.filters.accepts(entry) { continue }
            judge.addSnippet(to: &hit)
        }
        hits.append(hit)
    }
    return hits
}


/// S2's part of a Spotlight hit: the filters it must pass, and — for "Name and contents" — the snippet Spotlight does not give: the
/// file is read like the walk reads one (same limits), so the match is shown the same way. A hit whose text only Spotlight's importers
/// could read (a PDF, a Word document) has no snippet.
nonisolated final class SpotlightJudge: Sendable {
    let matcher: NameMatcher
    let reader: ContentReader?
    let filters: SearchFilterSet

    init(matcher: NameMatcher, reader: ContentReader?, filters: SearchFilterSet) {
        self.matcher = matcher
        self.reader = reader
        self.filters = filters
    }

    func addSnippet(to hit: inout SearchHit) {
        guard let reader, !hit.entry.isDirectoryOnDisk, !hit.entry.isSymlink else { return }
        guard let found = reader.probe(path: hit.entry.url.path, name: hit.entry.name, filters: filters) else { return }
        hit.note = found.snippet
        hit.matchCount = found.count
        hit.matchLine = found.line
    }
}
