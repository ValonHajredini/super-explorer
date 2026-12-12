import Foundation
import Synchronization

// Search (S1, Hap's E5.1 / E5.2): the query a pane carries, the walk that answers it, the order and the wording of the results.
// Pure and Foundation-only — the app side (`Features/Search`) only shows what this decides.

// MARK: the query

/// Where a search looks.
public enum SearchScope: String, Sendable, Codable, CaseIterable {
    /// The pane's folder and everything below it. The default: search is scoped to where you are.
    case subfolders
    /// The pane's own entries only.
    case folder
    /// The whole Mac, through Spotlight.
    case mac
}

/// What a pane is searching for. `PaneState.search` is non-nil while a search is open. S2 (contents, kind / date / size filters)
/// adds its fields here; everything that reads a spec uses the ones it knows, so a new field with a default breaks nobody.
public struct SearchSpec: Sendable, Equatable {
    /// The text as typed (the walk trims it).
    public var text: String
    public var scope: SearchScope
    /// S2: names only, or also the text inside files.
    public var match: SearchMatch
    /// S2: Kind / Date Modified / Size, all of which a result must meet (AND).
    public var filters: [SearchFilter]

    public init(text: String, scope: SearchScope = .subfolders, match: SearchMatch = .name, filters: [SearchFilter] = []) {
        self.text = text
        self.scope = scope
        self.match = match
        self.filters = filters
    }

    public var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Nothing but blanks: no search.
    public var isBlank: Bool { trimmedText.isEmpty }
}

// MARK: the results

/// One result: the entry, and where it sits relative to the folder that was searched.
public struct SearchHit: Sendable, Hashable, Identifiable {
    public var id: URL { entry.url }
    public let entry: FileEntry
    /// The folder that holds the entry, relative to the search root, `/`-separated; `""` = the root itself. For a Spotlight
    /// search (no root) it is the entry's absolute folder path.
    public let relativeFolder: String
    /// S2: the line of text around the first match inside the file ("…ship Quick Look next week…"); `nil` for a name match.
    public var note: String?
    /// S2: how many times the text occurs in the file, and the line of the first (both `nil` for a name match).
    public var matchCount: Int?
    public var matchLine: Int?

    public init(entry: FileEntry, relativeFolder: String, note: String? = nil, matchCount: Int? = nil, matchLine: Int? = nil) {
        self.entry = entry
        self.relativeFolder = relativeFolder
        self.note = note
        self.matchCount = matchCount
        self.matchLine = matchLine
    }

    /// How many folders below the root the entry sits (0 = directly in it).
    public var depth: Int { relativeFolder.isEmpty ? 0 : relativeFolder.split(separator: "/").count }
}

/// What a finished (or cancelled) search did.
public struct SearchSummary: Sendable, Equatable {
    public var total = 0
    public var foldersScanned = 0
    /// More matches existed than `maxResults`.
    public var truncated = false
    public var elapsed: TimeInterval = 0
    /// The search was stopped before it ran out of folders; the numbers are partial.
    public var cancelled = false
    /// S2: files not read for their text because they were over the size limit, and whether the reading budget ran out.
    public var contentTooLarge = 0
    public var contentLimited = false

    public init(
        total: Int = 0, foldersScanned: Int = 0, truncated: Bool = false, elapsed: TimeInterval = 0, cancelled: Bool = false,
        contentTooLarge: Int = 0, contentLimited: Bool = false
    ) {
        self.total = total
        self.foldersScanned = foldersScanned
        self.truncated = truncated
        self.elapsed = elapsed
        self.cancelled = cancelled
        self.contentTooLarge = contentTooLarge
        self.contentLimited = contentLimited
    }
}

public enum SearchEvent: Sendable {
    /// A batch of new hits, shallowest folders first.
    case hits([SearchHit])
    case finished(SearchSummary)
}

public struct SearchRequest: Sendable {
    /// The folder to search (the pane's folder as the pane names it, so every hit's URL is `<root>/…`).
    public var root: URL
    public var query: String
    /// `.subfolders` or `.folder` (`.mac` is Spotlight's, not walked).
    public var scope: SearchScope
    /// Folder names (also symlinks of that name) that are neither listed nor walked.
    public var skipNames: Set<String>
    /// Walk and list hidden entries too (the pane shows hidden files, or the query itself starts with a dot).
    public var includeHidden: Bool
    public var maxResults: Int
    /// S2's seam: a further per-entry test after the name matched (the filters below are applied as well).
    public var accepts: (@Sendable (FileEntry) -> Bool)?
    /// S2: look inside text files too (a file whose name does not match is a hit when its text does); `nil` = names only.
    public var contents: ContentSearchOptions?
    /// S2: Kind / Date Modified / Size, all of which a hit must meet. Applied before a hit counts against `maxResults`.
    public var filters: [SearchFilter]
    /// Hits are handed over in batches of at most this many, at most `batchInterval` apart.
    public var batchSize: Int
    public var batchInterval: TimeInterval
    /// Folders read at the same time.
    public var workers: Int

    public init(
        root: URL, query: String, scope: SearchScope = .subfolders, skipNames: Set<String> = SearchEngine.defaultSkipNames,
        includeHidden: Bool = false, maxResults: Int = SearchEngine.defaultMaxResults, accepts: (@Sendable (FileEntry) -> Bool)? = nil,
        contents: ContentSearchOptions? = nil, filters: [SearchFilter] = [],
        batchSize: Int = 64, batchInterval: TimeInterval = 0.05, workers: Int = 6
    ) {
        self.root = root
        self.query = query
        self.scope = scope
        self.skipNames = skipNames
        self.includeHidden = includeHidden
        self.maxResults = maxResults
        self.accepts = accepts
        self.contents = contents
        self.filters = filters
        self.batchSize = max(1, batchSize)
        self.batchInterval = batchInterval
        self.workers = max(1, workers)
    }
}

// MARK: the walk

public enum SearchEngine {
    /// "Skip node_modules, .git, build" (Hap's E5.2 toggle, on by default): folders nobody searches into.
    public static let defaultSkipNames: Set<String> = ["node_modules", ".git", "build", "dist", ".next", "Pods", "DerivedData"]
    /// The walk stops, and says so, after this many hits ("Showing the first 5,000 results").
    public static let defaultMaxResults = 5000

    /// Searches `request.root` by name, off the main thread. Results arrive as batches, the shallowest folders first; the stream
    /// ends with `.finished`. Cancelling the consuming task (or dropping the stream) stops the walk within a folder.
    ///
    /// Never follows a symlink, never looks inside a package (a package is a file: it can be a hit, never searched into), skips
    /// unreadable folders, hidden entries (dot-names and the hidden flag — `~/Library`) unless asked for, and `skipNames`.
    public static func run(_ request: SearchRequest) -> AsyncStream<SearchEvent> {
        AsyncStream(bufferingPolicy: .unbounded) { continuation in
            let task = Task.detached(priority: .userInitiated) {
                let summary = await walk(request) { continuation.yield(.hits($0)) }
                continuation.yield(.finished(summary))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The walk itself: breadth-first, level by level, each level read by up to `workers` tasks at once.
    @concurrent
    static func walk(_ request: SearchRequest, emit: @escaping @Sendable ([SearchHit]) -> Void) async -> SearchSummary {
        let started = ContinuousClock.now
        func elapsed() -> TimeInterval {
            let d = ContinuousClock.now - started
            return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
        }
        let matcher = NameMatcher(query: request.query)
        guard !matcher.isEmpty else { return SearchSummary(elapsed: elapsed()) }  // nothing (or only accents) typed: nothing matches

        let context = WalkContext(
            matcher: matcher, skip: request.skipNames.map { Array($0.utf8) },
            includeHidden: request.includeHidden || request.query.trimmingCharacters(in: .whitespaces).hasPrefix("."),
            descends: request.scope == .subfolders, accepts: request.accepts, maxResults: request.maxResults,
            batchSize: request.batchSize, batchInterval: request.batchInterval,
            contents: request.contents.flatMap { ContentReader(query: request.query, options: $0) },
            filters: SearchFilterSet(request.filters))
        let rootPath = request.root.path.count > 1 && request.root.path.hasSuffix("/") ? String(request.root.path.dropLast()) : request.root.path

        var level = [Folder(path: rootPath, relative: "")]
        while !level.isEmpty, !Task.isCancelled, !context.isCapped {
            let folders = level
            let cursor = Cursor()
            var following: [Folder] = []
            await withTaskGroup(of: [Folder].self) { group in
                for _ in 0..<min(request.workers, folders.count) {
                    group.addTask {
                        var batch = Batcher(size: context.batchSize, interval: context.batchInterval, emit: emit)
                        var children: [Folder] = []
                        while !Task.isCancelled, !context.isCapped {
                            let i = cursor.next()
                            guard i < folders.count else { break }
                            children += scan(folders[i], context, &batch)
                        }
                        batch.flush()
                        return children
                    }
                }
                for await children in group { following += children }
            }
            level = following
        }
        let counts = context.counts()
        let unread = context.contents?.skipped ?? (0, false)
        return SearchSummary(
            total: counts.total, foldersScanned: counts.folders, truncated: counts.truncated, elapsed: elapsed(), cancelled: Task.isCancelled,
            contentTooLarge: unread.0, contentLimited: unread.1)
    }

    // MARK: one folder

    struct Folder: Sendable {
        let path: String
        let relative: String
    }

    /// The next folder of a level for whichever reader asks first (the readers share one level).
    final class Cursor: Sendable {
        private let index = Atomic<Int>(0)
        func next() -> Int { index.add(1, ordering: .relaxed).oldValue }
    }

    /// Everything one walk shares between its readers. The counters are behind a `Mutex`; the rest never changes.
    final class WalkContext: Sendable {
        let matcher: NameMatcher
        let skip: [[UInt8]]
        let includeHidden: Bool
        let descends: Bool
        let accepts: (@Sendable (FileEntry) -> Bool)?
        let maxResults: Int
        let batchSize: Int
        let batchInterval: TimeInterval
        /// S2: reads files for their text (`nil` = names only) and the filters every hit must pass.
        let contents: ContentReader?
        let filters: SearchFilterSet
        private struct Counters {
            var total = 0
            var folders = 0
            var truncated = false
        }
        private let state = Mutex(Counters())

        init(
            matcher: NameMatcher, skip: [[UInt8]], includeHidden: Bool, descends: Bool, accepts: (@Sendable (FileEntry) -> Bool)?,
            maxResults: Int, batchSize: Int, batchInterval: TimeInterval, contents: ContentReader? = nil, filters: SearchFilterSet = SearchFilterSet([])
        ) {
            self.contents = contents
            self.filters = filters
            self.matcher = matcher
            self.skip = skip
            self.includeHidden = includeHidden
            self.descends = descends
            self.accepts = accepts
            self.maxResults = maxResults
            self.batchSize = batchSize
            self.batchInterval = batchInterval
        }

        var isCapped: Bool { state.withLock { $0.truncated } }
        func folderRead() { state.withLock { $0.folders += 1 } }

        /// Takes one place among the results; `false` when they are full (and the walk must stop).
        func reserveHit() -> Bool {
            state.withLock {
                if $0.total >= maxResults {
                    $0.truncated = true
                    return false
                }
                $0.total += 1
                return true
            }
        }

        func counts() -> (total: Int, folders: Int, truncated: Bool) { state.withLock { ($0.total, $0.folders, $0.truncated) } }
    }

    /// Hands hits over in batches: when `size` have piled up, or `interval` has passed since the last batch.
    struct Batcher {
        private var pending: [SearchHit] = []
        private var last = ContinuousClock.now
        private let size: Int
        private let interval: Duration
        private let emit: @Sendable ([SearchHit]) -> Void

        init(size: Int, interval: TimeInterval, emit: @escaping @Sendable ([SearchHit]) -> Void) {
            self.size = size
            self.interval = .seconds(interval)
            self.emit = emit
        }

        mutating func add(_ hit: SearchHit) {
            pending.append(hit)
            if pending.count >= size || ContinuousClock.now - last >= interval { flush() }
        }

        /// Between two folders: a slow walk still shows what it has.
        mutating func flushIfDue() {
            if !pending.isEmpty, ContinuousClock.now - last >= interval { flush() }
        }

        mutating func flush() {
            last = ContinuousClock.now
            guard !pending.isEmpty else { return }
            let out = pending
            pending = []
            emit(out)
        }
    }

    /// Reads one folder: matching entries go to `batch`, the folders to read next are returned.
    static func scan(_ folder: Folder, _ context: WalkContext, _ batch: inout Batcher) -> [Folder] {
        guard let dir = opendir(folder.path) else { return [] }  // unreadable (permissions, vanished, not a folder)
        defer { closedir(dir) }
        context.folderRead()
        let parent = folder.path == "/" ? "" : folder.path
        var parentURL: URL?
        var children: [Folder] = []
        var seen = 0

        while let ent = readdir(dir) {
            seen += 1
            if seen & 0xFF == 0, Task.isCancelled || context.isCapped { break }
            let length = Int(ent.pointee.d_namlen)
            guard length > 0 else { continue }
            var type = ent.pointee.d_type

            let raw: Raw = withUnsafePointer(to: &ent.pointee.d_name) { tuple in
                tuple.withMemoryRebound(to: UInt8.self, capacity: length) { bytes in
                    let name = UnsafeBufferPointer(start: bytes, count: length)
                    if name[0] == 0x2E {  // "."
                        if length == 1 || (length == 2 && name[1] == 0x2E) { return Raw.skipped }
                        if !context.includeHidden { return Raw.skipped }
                    }
                    if type == UInt8(DT_UNKNOWN) {  // some network volumes: ask the file system
                        var st = stat()
                        guard lstat(parent + "/" + String(decoding: name, as: UTF8.self), &st) == 0 else { return Raw.skipped }
                        let kind = st.st_mode & S_IFMT
                        type = kind == S_IFDIR ? UInt8(DT_DIR) : (kind == S_IFLNK ? UInt8(DT_LNK) : UInt8(DT_REG))
                    }
                    let isDirectory = type == UInt8(DT_DIR)
                    if isDirectory || type == UInt8(DT_LNK), context.skip.contains(where: { $0.elementsEqual(name) }) { return Raw.skipped }
                    let matches = context.matcher.matches(utf8: name)
                    let reads = context.contents != nil && type == UInt8(DT_REG)  // S2: a regular file may match by its text
                    // the name becomes a String for the entries that matter: a match, a file to read, or a folder that may be walked
                    return Raw(
                        isDirectory: isDirectory, matches: matches, readsContents: reads,
                        name: (isDirectory || matches || reads) ? String(decoding: name, as: UTF8.self) : nil)
                }
            }
            guard let name = raw.name else { continue }
            let path = parent + "/" + name

            if raw.isDirectory {
                // the hidden flag (`~/Library`) hides a folder the way a dot-name does
                if !context.includeHidden, isFlaggedHidden(path) { continue }
                if context.descends, !Packages.isPackageName(name) {
                    children.append(Folder(path: path, relative: folder.relative.isEmpty ? name : folder.relative + "/" + name))
                }
            }
            // S2: a file whose name did not match is still a hit when the text inside does (and a name match gets its snippet too)
            // (not once the results are full: the other readers would each still open up to 255 files before they look up again)
            var found: ContentMatch?
            if raw.readsContents, let reader = context.contents, !context.isCapped {
                found = reader.probe(path: path, name: name, filters: context.filters)
            }
            guard raw.matches || found != nil else { continue }

            if parentURL == nil { parentURL = URL(fileURLWithPath: folder.path, isDirectory: true) }
            guard let entry = DirectoryLister.entry(for: URL(fileURLWithPath: path), listedIn: parentURL), context.includeHidden || !entry.isHidden
            else { continue }
            if let accepts = context.accepts, !accepts(entry) { continue }
            if !context.filters.isEmpty, !context.filters.accepts(entry) { continue }
            guard context.reserveHit() else { break }
            batch.add(SearchHit(entry: entry, relativeFolder: folder.relative, note: found?.snippet, matchCount: found?.count, matchLine: found?.line))
        }
        batch.flushIfDue()
        return children
    }

    /// What the name of one directory entry told (decided while its bytes are valid).
    private struct Raw {
        var isDirectory = false
        var matches = false
        /// S2: a regular file the walk may read for its text.
        var readsContents = false
        /// `nil`: nothing to do with this entry (skipped, or no match and no folder).
        var name: String?

        static let skipped = Raw()
    }

    /// `UF_HIDDEN`: what `chflags hidden` sets (the Library folder of the home folder has it).
    static func isFlaggedHidden(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_flags & UInt32(UF_HIDDEN)) != 0
    }
}

// MARK: order

public enum SearchColumn: String, Sendable, Codable, CaseIterable {
    case name, folder, dateModified, kind, size
}

/// A results sort chosen by a click on a column header. `nil` = relevance.
public struct SearchSort: Sendable, Equatable {
    public var column: SearchColumn
    public var ascending: Bool
    public init(_ column: SearchColumn, ascending: Bool = true) {
        self.column = column
        self.ascending = ascending
    }
}

public enum SearchOrdering {
    /// Relevance (no column chosen): names that START with the query first, then the other matches; each group by shallower
    /// folders, then by name (Finder order). Hits arrive shallow first, so a new batch rarely moves rows already on screen.
    /// With a `sort`, by that column — ties by relevance, so the order is total.
    public static func sorted(_ hits: [SearchHit], query: String, sort: SearchSort? = nil) -> [SearchHit] {
        let needle = NameFolding.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        struct Keyed {
            let hit: SearchHit
            let starts: Int
        }
        let keyed = hits.map { Keyed(hit: $0, starts: NameFolding.fold($0.entry.name).hasPrefix(needle) ? 0 : 1) }
        func relevance(_ a: Keyed, _ b: Keyed) -> Bool {
            if a.starts != b.starts { return a.starts < b.starts }
            if a.hit.depth != b.hit.depth { return a.hit.depth < b.hit.depth }
            let byName = FinderOrder.compare(a.hit.entry.name, b.hit.entry.name)
            if byName != .orderedSame { return byName == .orderedAscending }
            return a.hit.entry.url.path < b.hit.entry.url.path
        }
        guard let sort else { return keyed.sorted(by: relevance).map(\.hit) }
        return keyed.sorted { a, b in
            let order = primary(a.hit, b.hit, sort.column)
            if order != .orderedSame { return sort.ascending ? order == .orderedAscending : order == .orderedDescending }
            return relevance(a, b)
        }.map(\.hit)
    }

    private static func primary(_ a: SearchHit, _ b: SearchHit, _ column: SearchColumn) -> ComparisonResult {
        switch column {
        case .name: return FinderOrder.compare(a.entry.name, b.entry.name)
        case .folder: return FinderOrder.compare(a.relativeFolder, b.relativeFolder)
        case .kind: return FinderOrder.compare(a.entry.kind, b.entry.kind)
        case .dateModified: return compareOptional(a.entry.modified, b.entry.modified)
        case .size: return compareOptional(a.entry.size, b.entry.size)
        }
    }

    private static func compareOptional<T: Comparable>(_ a: T?, _ b: T?) -> ComparisonResult {
        switch (a, b) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedAscending
        case (_, nil): return .orderedDescending
        case let (x?, y?): return x < y ? .orderedAscending : (x > y ? .orderedDescending : .orderedSame)
        }
    }

    /// "Results by folder" (Hap's E5.2): the first folder of each hit's trail and how many hits sit below it, most first.
    public static func topFolders(_ hits: [SearchHit]) -> [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for hit in hits {
            if let top = topFolder(of: hit) { counts[top, default: 0] += 1 }
        }
        return counts.map { (name: $0.key, count: $0.value) }.sorted {
            $0.count != $1.count ? $0.count > $1.count : FinderOrder.compare($0.name, $1.name) == .orderedAscending
        }
    }

    /// The first folder of a hit's trail; `nil` for a hit directly in the root.
    public static func topFolder(of hit: SearchHit) -> String? {
        hit.relativeFolder.isEmpty ? nil : String(hit.relativeFolder.split(separator: "/", maxSplits: 1)[0])
    }
}

// MARK: wording

/// The words of search (copy from the Search artboard and Hap's E5.1 / E5.2). Numbers come from the system's formatter.
public enum SearchLabels {
    /// "api-server › src › auth"; the root itself shows its own name.
    public static func folderTrail(relativeFolder: String, rootName: String) -> String {
        relativeFolder.isEmpty ? rootName : relativeFolder.split(separator: "/").joined(separator: " › ")
    }

    /// A Spotlight hit's folder: where it really is, "~ › Projects › app" under the home folder, else "Volumes › Work › app".
    public static func location(of folder: URL, home: URL) -> String {
        let components = folder.fileNormalized.pathComponents.filter { $0 != "/" }
        let homeComponents = home.fileNormalized.pathComponents.filter { $0 != "/" }
        if !homeComponents.isEmpty, components.count >= homeComponents.count, Array(components.prefix(homeComponents.count)) == homeComponents {
            return (["~"] + components.dropFirst(homeComponents.count)).joined(separator: " › ")
        }
        return components.isEmpty ? "/" : components.joined(separator: " › ")
    }

    public static func resultCount(_ n: Int, truncated: Bool = false, locale: Locale = .current) -> String {
        let number = n.formatted(.number.locale(locale)) + (truncated ? "+" : "")
        return n == 1 && !truncated ? String(localized: "1 result") : String(localized: "\(number) results")
    }

    /// "12 results in Downloads + subfolders" · "1 result in Downloads" · "38 results on this Mac".
    public static func header(total: Int, truncated: Bool, rootName: String, scope: SearchScope, locale: Locale = .current) -> String {
        let count = resultCount(total, truncated: truncated, locale: locale)
        switch scope {
        case .subfolders: return String(localized: "\(count) in \(rootName) + subfolders")
        case .folder: return String(localized: "\(count) in \(rootName)")
        case .mac: return String(localized: "\(count) on this Mac")
        }
    }

    /// The count line while "Results by folder" narrows the list: "38 results in Projects + subfolders · 21 in api-server".
    public static func filtered(header: String, shown: Int, folder: String, locale: Locale = .current) -> String {
        String(localized: "\(header) · \(shown.formatted(.number.locale(locale))) in \(folder)")
    }

    /// The search field's placeholder: "Search in Downloads + subfolders".
    public static func placeholder(rootName: String, scope: SearchScope) -> String {
        switch scope {
        case .subfolders: return String(localized: "Search in \(rootName) + subfolders")
        case .folder: return String(localized: "Search in \(rootName)")
        case .mac: return String(localized: "Search This Mac")
        }
    }

    /// The scope bar's first segment: "Downloads + subfolders".
    public static func subfoldersSegment(rootName: String) -> String { String(localized: "\(rootName) + subfolders") }

    /// "Indexed 214 subfolders" — `foldersScanned` counts the root too, which is no subfolder.
    public static func indexed(foldersScanned: Int, locale: Locale = .current) -> String {
        let subfolders = max(0, foldersScanned - 1)
        return subfolders == 1 ? String(localized: "Indexed 1 subfolder") : String(localized: "Indexed \(subfolders.formatted(.number.locale(locale))) subfolders")
    }

    /// The note under a capped list.
    public static func cappedNote(shown: Int, locale: Locale = .current) -> String {
        String(localized: "Showing the first \(shown.formatted(.number.locale(locale))) results — type more of the name to narrow it down.")
    }

    /// An empty result: "Nothing in Downloads or its subfolders has “auth” in its name."
    public static func nothingFound(query: String, rootName: String, scope: SearchScope) -> String {
        switch scope {
        case .subfolders: return String(localized: "Nothing in \(rootName) or its subfolders has “\(query)” in its name.")
        case .folder: return String(localized: "Nothing in \(rootName) has “\(query)” in its name.")
        case .mac: return String(localized: "Spotlight found nothing with “\(query)” in its name.")
        }
    }
}
