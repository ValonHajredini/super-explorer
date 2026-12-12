import AppKit
import SuperExplorerCore

/// Where the app asks "which tags are in use" and "which files have this tag": Spotlight. Behind a protocol so a test can swap the
/// real index for a folder walk (`SE_SPOTLIGHT_ROOT`, e2e only) — Spotlight does not index a temp fixture quickly, and a test must never list
/// the developer's real tags.
@MainActor
protocol TagIndex: AnyObject {
    /// `"spotlight"`, `"walk"` or `"none"` (the test driver reports it).
    var kind: String { get }
    /// The tag names in use with the number of files that carry each.
    func namesInUse() async -> [(name: String, count: Int)]
    /// The files that carry the tag called `name` (at most `limit`).
    func files(tagged name: String, limit: Int) async -> [URL]
}

enum TagIndexes {
    /// The files "Files tagged X" shows at most.
    static let maxFiles = 2_000

    /// The index this run uses (Spotlight; under e2e the `SE_SPOTLIGHT_ROOT` walk, else nothing).
    static let current: any TagIndex = make(for: AppServices.shared.environment)

    static func make(for environment: AppEnvironment) -> any TagIndex {
        if environment.isE2E {
            guard let root = environment.spotlightRoot else { return NoTagIndex() }
            return WalkTagIndex(root: root)
        }
        return SpotlightTagIndex()
    }
}

/// Finds nothing (an e2e app with no `SE_SPOTLIGHT_ROOT`: the sidebar shows the colours only).
final class NoTagIndex: TagIndex {
    let kind = "none"
    func namesInUse() async -> [(name: String, count: Int)] { [] }
    func files(tagged name: String, limit: Int) async -> [URL] { [] }
}

/// The e2e stand-in for Spotlight: walks `root` and reads each file's tags itself (always up to date, which Spotlight is not).
final class WalkTagIndex: TagIndex {
    let kind = "walk"
    private let root: URL
    init(root: URL) { self.root = root }

    func namesInUse() async -> [(name: String, count: Int)] { TagWalk.namesInUse(in: await Self.walk(root)) }

    func files(tagged name: String, limit: Int) async -> [URL] {
        Array(TagWalk.files(tagged: name, in: await Self.walk(root)).prefix(limit))
    }

    @concurrent private static func walk(_ root: URL) async -> [URL: [FinderTag]] { TagWalk.taggedFiles(under: root) }
}

/// Spotlight through `NSMetadataQuery` on `kMDItemUserTags`. Tag names in use come from the query's **value list** (Spotlight
/// aggregates the names with their counts itself — measured 36 ms on a Mac with a few tagged files, no result is read), the files
/// of one tag from a query for that tag, read up to `limit` and no further. Every query is bounded in time and always stopped.
final class SpotlightTagIndex: TagIndex {
    let kind = "spotlight"
    private static let attribute = "kMDItemUserTags"

    func namesInUse() async -> [(name: String, count: Int)] {
        let run = QueryRun(predicate: NSPredicate(format: "%K LIKE '*'", Self.attribute), valueLists: [Self.attribute])
        await run.finished(timeout: .seconds(4))
        defer { run.stop() }
        let tuples = run.query.valueLists[Self.attribute] ?? []
        return tuples.compactMap { tuple in
            guard let name = tuple.value as? String, !name.isEmpty else { return nil }
            return (name: name, count: tuple.count)
        }
    }

    func files(tagged name: String, limit: Int) async -> [URL] {
        let run = QueryRun(predicate: NSPredicate(format: "%K == %@", Self.attribute, name), valueLists: [])
        await run.finished(timeout: .seconds(8))
        defer { run.stop() }
        var urls: [URL] = []
        let count = min(run.query.resultCount, limit * 2)  // a margin for the Trash entries dropped below
        for i in 0..<count {
            guard let item = run.query.result(at: i) as? NSMetadataItem, let path = item.value(forAttribute: NSMetadataItemPathKey) as? String
            else { continue }
            // a file in the Trash is not where anyone looks for a tag
            guard !path.contains("/.Trash/"), !path.contains("/.Trashes/") else { continue }  // the home's Trash, another disk's
            urls.append(URL(fileURLWithPath: path).fileNormalized)
            if urls.count >= limit { break }
        }
        return urls
    }
}

/// One `NSMetadataQuery`, awaited: resolves when Spotlight finished gathering or the timeout passed, whichever is first. A query needs
/// the main run loop, which is where this runs.
@MainActor
final class QueryRun {
    let query = NSMetadataQuery()
    private var continuation: CheckedContinuation<Void, Never>?
    private var observer: NSObjectProtocol?
    private var done = false

    init(predicate: NSPredicate, valueLists: [String]) {
        query.predicate = predicate
        query.searchScopes = [NSMetadataQueryLocalComputerScope]
        if !valueLists.isEmpty { query.valueListAttributes = valueLists }
    }

    func finished(timeout: Duration) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            self.continuation = continuation
            observer = NotificationCenter.default.addObserver(
                forName: .NSMetadataQueryDidFinishGathering, object: query, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.complete() } }
            guard query.start() else { return complete() }
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                self?.complete()
            }
        }
    }

    private func complete() {
        guard !done else { return }
        done = true
        query.disableUpdates()
        continuation?.resume()
        continuation = nil
    }

    func stop() {
        query.stop()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
}
