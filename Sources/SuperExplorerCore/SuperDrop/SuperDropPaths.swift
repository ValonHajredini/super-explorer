import Foundation

/// The paths of a Super Drop list are hostile text (NB4, rule book §9.10): this is the one place that judges them. Pure, no file system.
public enum SuperDropPaths {
    public static let maxEntries = 1_000_000
    public static let maxPathBytes = 1024
    public static let maxDepth = 128
    public static let maxTotalPathBytes = 64 * 1024 * 1024
    public static let maxComponentBytes = 240

    /// Why a list is refused as a whole (the receiver closes the line and answers `error protocol`; nothing is written).
    public enum Refusal: Error, Equatable, Sendable {
        case empty
        case absolute
        case emptyComponent
        case dot
        case control
        case emptyAfterCleaning
        case componentTooLong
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

    /// The cleaned components of a raw path, or why it is refused (rule 2). The first component is the top-level one.
    public static func components(of raw: String) -> Result<[String], Refusal> {
        if raw.isEmpty { return .failure(.empty) }
        if raw.utf8.count > maxPathBytes { return .failure(.pathTooLong) }
        if raw.hasPrefix("/") { return .failure(.absolute) }
        for scalar in raw.unicodeScalars where scalar.properties.generalCategory == .control { return .failure(.control) }
        let pieces = raw.split(separator: "/", omittingEmptySubsequences: false)
        if pieces.count > maxDepth { return .failure(.tooDeep) }
        var result: [String] = []
        result.reserveCapacity(pieces.count)
        for (index, piece) in pieces.enumerated() {
            if piece.isEmpty { return .failure(.emptyComponent) }
            if piece == "." || piece == ".." { return .failure(.dot) }
            switch clean(String(piece), topLevel: index == 0) {
            case .success(let name): result.append(name)
            case .failure(let refusal): return .failure(refusal)
            }
        }
        return .success(result)
    }

    /// One component, cleaned (rule 2). `topLevel`: leading dots go, an empty result is `File`, a long name is cut (a short extension kept).
    public static func clean(_ component: String, topLevel: Bool) -> Result<String, Refusal> {
        var text = component.replacingOccurrences(of: "\\", with: "-").replacingOccurrences(of: ":", with: "-")
        text = SuperDropName.clean(text)
        if text.isEmpty { return .failure(.emptyAfterCleaning) }
        if text == "." || text == ".." { return .failure(.dot) }
        if topLevel {
            while text.hasPrefix(".") { text.removeFirst() }
            text = SuperDropName.clean(text)
            if text.isEmpty { return .success("File") }
            return .success(SuperDropReceiving.cut(text, toBytes: maxComponentBytes))
        }
        return text.utf8.count > maxComponentBytes ? .failure(.componentTooLong) : .success(text)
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

/// The list as the receiver builds it, part by part (rule book §9.3 and §9.10). Every entry is checked as it arrives; the first bad one
/// refuses the whole transfer. Memory is bounded by the caps of `SuperDropPaths` (at most 1,000,000 entries, 64 MiB of paths).
public struct SuperDropList: Sendable {
    /// One accepted entry, its path cleaned.
    public struct Entry: Equatable, Sendable {
        /// The cleaned path, components joined by `/`. Kept as one string, not as an array of strings: a hostile list may hold a million entries
        /// 128 levels deep, and the components of each would cost far more memory than the path itself.
        public var path: String
        public var size: Int64
        public var isFolder: Bool
        /// The cleaned components (a component never holds a `/`).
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

    public let offer: SuperDropOffer
    public private(set) var entries: [Entry] = []
    public private(set) var isComplete = false
    public private(set) var fileCount = 0
    public private(set) var folderCount = 0
    public private(set) var totalSize: Int64 = 0
    public private(set) var topCount = 0
    private var nextPart = 0
    private var pathBytes = 0
    /// collision key → is a folder
    private var seen: [String: Bool] = [:]
    /// the raw top-level entries the offer lists (first 20)
    private var firstTop: [SuperDropOfferItem] = []

    public init(offer: SuperDropOffer) { self.offer = offer }

    /// Add part `part`. `nil` = good; a refusal closes the line.
    public mutating func add(part: Int, entries incoming: [SuperDropEntry], last: Bool) -> SuperDropPaths.Refusal? {
        if isComplete || part != nextPart { return .outOfOrder }
        nextPart += 1
        for entry in incoming {
            if entries.count >= SuperDropPaths.maxEntries { return .tooManyEntries }
            pathBytes += entry.path.utf8.count
            if pathBytes > SuperDropPaths.maxTotalPathBytes { return .tooMuchPath }
            let components: [String]
            switch SuperDropPaths.components(of: entry.path) {
            case .success(let result): components = result
            case .failure(let refusal): return refusal
            }
            // the parent must be an earlier folder
            if components.count > 1 {
                let parent = SuperDropPaths.collisionKey(ofComponents: Array(components.dropLast()))
                guard let isFolder = seen[parent] else { return .parentMissing }
                if !isFolder { return .parentIsFile }
            }
            let key = SuperDropPaths.collisionKey(ofComponents: components)
            if seen[key] != nil { return .duplicate }
            seen[key] = entry.isFolder
            if entry.isFolder {
                folderCount += 1
            } else {
                fileCount += 1
                totalSize += entry.size
                if totalSize > SuperDropOffer.maxSize { return .sizeTooBig }
            }
            if components.count == 1 {
                topCount += 1
                if firstTop.count < SuperDropOffer.maxItems { firstTop.append(SuperDropOfferItem(name: entry.path, isFolder: entry.isFolder)) }
            }
            entries.append(Entry(path: components.joined(separator: "/"), size: entry.isFolder ? 0 : entry.size, isFolder: entry.isFolder))
        }
        if last {
            isComplete = true
            guard fileCount == offer.count, folderCount == offer.folders, totalSize == offer.size, topCount == offer.top,
                firstTop == offer.items
            else { return .notAsOffered }
        }
        return nil
    }

    /// The list indexes of the file entries, in order (what `file` messages name).
    public var fileIndexes: [Int] {
        entries.indices.filter { !entries[$0].isFolder }
    }
}
