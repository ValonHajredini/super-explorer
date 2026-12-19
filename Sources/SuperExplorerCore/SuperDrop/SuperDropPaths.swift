import Foundation

/// The paths of a Super Drop list are hostile text (NB4, rule book §9.10): this is the one place that judges them. Pure, no file system.
public enum SuperDropPaths {
    public static let maxEntries = 1_000_000
    public static let maxPathBytes = 1024
    public static let maxDepth = 128
    public static let maxTotalPathBytes = 64 * 1024 * 1024

    /// Why a list is refused as a whole (the receiver closes the line and answers `error protocol`; nothing is written).
    public enum Refusal: Error, Equatable, Sendable {
        case empty
        case absolute
        case emptyComponent
        case dot
        case control
        case pathTooLong
        case tooDeep
        case parentMissing
        case parentIsFile
        case duplicate
        case tooManyEntries
        case tooMuchPath
        case sizeTooBig
        case outOfOrder
        case notAsOffered
        case notComplete
    }

    /// The components of a raw path, or why it is refused (rule 2): the **hostile** things only. The components are NOT changed here: what a
    /// name becomes on the receiving system is `SuperDropNameRules`' job (rule 3), and it never refuses. The first component is the top-level one.
    public static func components(of raw: String) -> Result<[String], Refusal> {
        if raw.isEmpty { return .failure(.empty) }
        if raw.utf8.count > maxPathBytes { return .failure(.pathTooLong) }
        if raw.hasPrefix("/") { return .failure(.absolute) }
        for scalar in raw.unicodeScalars where scalar.properties.generalCategory == .control { return .failure(.control) }
        let pieces = raw.split(separator: "/", omittingEmptySubsequences: false)
        if pieces.count > maxDepth { return .failure(.tooDeep) }
        var result: [String] = []
        result.reserveCapacity(pieces.count)
        for piece in pieces {
            if piece.isEmpty { return .failure(.emptyComponent) }
            if piece == "." || piece == ".." { return .failure(.dot) }
            result.append(String(piece))
        }
        return .success(result)
    }

    /// Two names are the same name on an APFS volume (case-insensitive and normalisation-insensitive, full case folding: `ß` is `ss`).
    public static func collisionKey(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive], locale: nil)
            .decomposedStringWithCanonicalMapping
    }

    /// The key of a whole cleaned path (components joined by `/`).
    public static func collisionKey(ofComponents components: [String]) -> String {
        components.map { collisionKey($0) }.joined(separator: "/")
    }
}

/// One change the receiver made to a name (rule book §11.5): the path as the sender wrote it, the path as it was written.
public struct SuperDropNameChange: Equatable, Sendable {
    public var from: String
    public var to: String
    public init(from: String, to: String) {
        self.from = from
        self.to = to
    }
}

/// The list as the receiver builds it, part by part (rule book §9.3 and §9.10). Every entry is checked as it arrives; the first hostile one
/// refuses the whole transfer. **A name that is only unlucky is never refused:** it becomes what the receiving system can hold (`SuperDropNameRules`)
/// and is counted as changed. Memory is bounded by the caps of `SuperDropPaths` (at most 1,000,000 entries, 64 MiB of paths).
public struct SuperDropList: Sendable {
    /// One accepted entry, its path mapped to what is written.
    public struct Entry: Equatable, Sendable {
        /// The path as it is written, components joined by `/`. Kept as one string, not as an array of strings: a hostile list may hold a million entries
        /// 128 levels deep, and the components of each would cost far more memory than the path itself.
        public var path: String
        public var size: Int64
        public var isFolder: Bool
        /// The components of the path as written (a component never holds a `/`).
        public var components: [String] { path.split(separator: "/", omittingEmptySubsequences: false).map(String.init) }
        public var topLevelName: String { String(path.prefix { $0 != "/" }) }
        /// Is this a top-level item (a path of one component)?
        public var isTopLevel: Bool { !path.utf8.contains(UInt8(ascii: "/")) }
        public init(path: String, size: Int64, isFolder: Bool) {
            self.path = path
            self.size = size
            self.isFolder = isFolder
        }
    }

    /// The most changes kept for the report (rule book §9.3 `saved`).
    public static let maxReported = 100

    public let offer: SuperDropOffer
    public let rules: SuperDropNameRules
    public private(set) var entries: [Entry] = []
    public private(set) var isComplete = false
    public private(set) var fileCount = 0
    public private(set) var folderCount = 0
    public private(set) var totalSize: Int64 = 0
    public private(set) var topCount = 0
    /// How many entries got another name than the sender's own (cleaned, shortened or numbered).
    public private(set) var changedCount = 0
    /// The first `maxReported` of them, in list order.
    public private(set) var changes: [SuperDropNameChange] = []
    /// The largest single file of the list.
    public private(set) var largestFile: Int64 = 0
    private var nextPart = 0
    private var pathBytes = 0
    private let budget: Int
    private let hardLimit: Int
    /// raw path → index in `entries` (the parent a later entry names, exactly as the sender wrote it)
    /// (keyed by the UTF-8 bytes: `é` composed and decomposed are two paths here, as they are on the wire)
    private var rawIndex: [[UInt8]: Int] = [:]
    /// collision key of a written path (the components' keys joined by `/`)
    private var taken: Set<String> = []
    /// collision key of a written path with the number it was last given, so a thousand names that are one name do not each try every number
    private var lastNumber: [String: Int] = [:]
    /// the raw top-level entries the offer lists (first 20)
    private var firstTop: [SuperDropOfferItem] = []

    /// `rules`: the system this list is received on; `destinationLength`: the length, in that system's units, of the path of the folder it is written into
    /// (it decides how much of a path is left: rule book §11.4).
    public init(offer: SuperDropOffer, rules: SuperDropNameRules = .mac, destinationLength: Int = 0) {
        self.offer = offer
        self.rules = rules
        budget = rules.pathBudget(destinationLength: destinationLength)
        hardLimit = SuperDropNameRules.maxPath(of: rules.system) - destinationLength - 1
    }

    /// Add part `part`. `nil` = good; a refusal closes the line.
    public mutating func add(part: Int, entries incoming: [SuperDropEntry], last: Bool) -> SuperDropPaths.Refusal? {
        if isComplete || part != nextPart { return .outOfOrder }
        nextPart += 1
        for entry in incoming {
            if entries.count >= SuperDropPaths.maxEntries { return .tooManyEntries }
            pathBytes += entry.path.utf8.count
            if pathBytes > SuperDropPaths.maxTotalPathBytes { return .tooMuchPath }
            let raw: [String]
            switch SuperDropPaths.components(of: entry.path) {
            case .success(let result): raw = result
            case .failure(let refusal): return refusal
            }
            if rawIndex[Array(entry.path.utf8)] != nil { return .duplicate }  // the very same path twice
            // the parent must be an earlier folder
            var parent: [String] = []
            if raw.count > 1 {
                guard let at = rawIndex[Array(raw.dropLast().joined(separator: "/").utf8)] else { return .parentMissing }
                if !entries[at].isFolder { return .parentIsFile }
                parent = entries[at].components
            }
            let (name, changed) = map(raw.last!, parent: parent, isFolder: entry.isFolder)
            let mapped = parent + [name]
            if mapped.reduce(mapped.count - 1, { $0 + rules.length($1) }) > hardLimit { return .pathTooLong }
            rawIndex[Array(entry.path.utf8)] = entries.count
            if changed {
                changedCount += 1
                if changes.count < Self.maxReported { changes.append(SuperDropNameChange(from: entry.path, to: mapped.joined(separator: "/"))) }
            }
            if entry.isFolder {
                folderCount += 1
            } else {
                fileCount += 1
                totalSize += entry.size
                largestFile = max(largestFile, entry.size)
                if totalSize > SuperDropOffer.maxSize { return .sizeTooBig }
            }
            if raw.count == 1 {
                topCount += 1
                if firstTop.count < SuperDropOffer.maxItems { firstTop.append(SuperDropOfferItem(name: entry.path, isFolder: entry.isFolder)) }
            }
            entries.append(Entry(path: mapped.joined(separator: "/"), size: entry.isFolder ? 0 : entry.size, isFolder: entry.isFolder))
        }
        if last {
            isComplete = true
            guard fileCount == offer.count, folderCount == offer.folders, totalSize == offer.size, topCount == offer.top,
                firstTop == offer.items
            else { return .notAsOffered }
        }
        return nil
    }

    /// What one raw component becomes below `parent` (the components as written): the system's name rules, shortened to what is left of the
    /// path, numbered when its folder already holds a name that is the same (rule book §11).
    private mutating func map(_ raw: String, parent: [String], isFolder: Bool) -> (name: String, changed: Bool) {
        var (name, changed) = rules.component(raw, topLevel: parent.isEmpty)
        let used = parent.reduce(parent.count, { $0 + rules.length($1) })  // the parent's path and the `/` after it
        let limit = max(min(SuperDropNameRules.maxComponent, budget - used - (isFolder ? SuperDropNameRules.folderHeadroom : 0)), SuperDropNameRules.minimumComponent)
        if rules.length(name) > limit {
            name = rules.cut(name, to: limit)
            changed = true
        }
        let prefix = parent.map { SuperDropNameRules.collisionKey($0) }.joined(separator: "/")
        func key(_ component: String) -> String { prefix.isEmpty ? SuperDropNameRules.collisionKey(component) : prefix + "/" + SuperDropNameRules.collisionKey(component) }
        let base = key(name)
        if taken.contains(base) {
            var n = max(lastNumber[base] ?? 1, 1)
            var candidate = name
            repeat {
                n += 1
                candidate = rules.numbered(name, n, isFolder: isFolder, limit: min(limit, SuperDropNameRules.maxComponent))
            } while taken.contains(key(candidate))
            lastNumber[base] = n
            taken.insert(key(candidate))
            return (candidate, true)
        }
        taken.insert(base)
        return (name, changed)
    }

    /// The list indexes of the file entries, in order (what `file` messages name).
    public var fileIndexes: [Int] {
        entries.indices.filter { !entries[$0].isFolder }
    }
}
