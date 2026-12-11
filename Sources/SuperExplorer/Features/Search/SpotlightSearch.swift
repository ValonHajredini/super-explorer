import AppKit
import SuperExplorerCore

/// "This Mac": the search goes through Spotlight (`NSMetadataQuery`) and matches NAMES (`kMDItemFSName` contains the text, case
/// and accents ignored by Spotlight itself). Results arrive in batches like the folder walk's — the same `SearchEvent`s — so the
/// results view does not know the difference. Hits carry their own absolute folder in `relativeFolder` (there is no root).
enum SpotlightSearch {
    /// Runs on the main actor (an `NSMetadataQuery` works on the run loop of the thread that starts it). Cancelling the consumer
    /// stops the query.
    static func run(query: String, includeHidden: Bool, skipNames: Set<String>, home: URL, maxResults: Int) -> AsyncStream<SearchEvent> {
        if let stub = AppServices.shared.environment.spotlightRoot { return walkStub(stub, query: query, includeHidden: includeHidden, skipNames: skipNames, maxResults: maxResults) }
        return AsyncStream(bufferingPolicy: .unbounded) { continuation in
            let chunks = AsyncStream<[String]>.makeStream(bufferingPolicy: .unbounded)
            let host = SpotlightQueryHost(text: query, sink: chunks.continuation)
            let consumer = Task {
                let started = ContinuousClock.now
                var total = 0
                var truncated = false
                for await paths in chunks.stream {
                    if Task.isCancelled { break }
                    let hits = await spotlightHits(paths, includeHidden: includeHidden, skipNames: skipNames)
                    let room = max(0, maxResults - total)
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
    static func walkStub(_ root: URL, query: String, includeHidden: Bool, skipNames: Set<String>, maxResults: Int) -> AsyncStream<SearchEvent> {
        let request = SearchRequest(root: root, query: query, scope: .subfolders, skipNames: skipNames, includeHidden: includeHidden, maxResults: maxResults)
        let inner = SearchEngine.run(request)
        return AsyncStream { continuation in
            let task = Task {
                for await event in inner {
                    switch event {
                    case .hits(let hits):
                        continuation.yield(.hits(hits.map { SearchHit(entry: $0.entry, relativeFolder: $0.entry.url.parentFolder.path) }))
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
    private let sink: AsyncStream<[String]>.Continuation
    private var observers: [NSObjectProtocol] = []
    private var processed = 0
    private var stopped = false

    init(text: String, sink: AsyncStream<[String]>.Continuation) {
        self.text = text
        self.sink = sink
    }

    func start() {
        // matches the name, ignoring case and diacritics
        query.predicate = NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemFSNameKey, text)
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
func spotlightHits(_ paths: [String], includeHidden: Bool, skipNames: Set<String>) async -> [SearchHit] {
    var hits: [SearchHit] = []
    for path in paths {
        let components = path.split(separator: "/").map(String.init)
        guard let name = components.last else { continue }
        let ancestors = components.dropLast()
        if ancestors.contains(where: { skipNames.contains($0) || Packages.isPackageName($0) || (!includeHidden && $0.hasPrefix(".")) }) { continue }
        if !includeHidden, name.hasPrefix(".") { continue }
        guard let entry = DirectoryLister.entry(for: URL(fileURLWithPath: path)) else { continue }
        if (entry.isDirectory || entry.isSymlink) && skipNames.contains(name) { continue }
        if !includeHidden, entry.isHidden { continue }
        hits.append(SearchHit(entry: entry, relativeFolder: "/" + ancestors.joined(separator: "/")))
    }
    return hits
}
