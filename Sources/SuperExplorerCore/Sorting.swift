import Foundation

public enum SortKey: String, Sendable, Codable, CaseIterable {
    case name, dateModified, kind, size
}

public struct SortSpec: Sendable, Equatable, Codable {
    public var key: SortKey
    public var ascending: Bool

    public init(_ key: SortKey = .name, ascending: Bool = true) {
        self.key = key
        self.ascending = ascending
    }

    /// Finder's default: by name, A → Z.
    public static let `default` = SortSpec(.name, ascending: true)
}

/// Finder order: `localizedStandardCompare` — numbers compare as numbers ("file2" < "file10"), case and accents are
/// mostly ignored ("éclair" sorts with the e's), and it follows the user's locale.
public enum FinderOrder {
    public static func compare(_ a: String, _ b: String) -> ComparisonResult {
        a.localizedStandardCompare(b)
    }

    /// Sort `entries` by `spec`. Folders are mixed with files (Finder's default in a list); `foldersFirst` groups them on top.
    /// Ties always fall back to the name, then the path, so the order is total and stable between refreshes.
    public static func sorted(_ entries: [FileEntry], by spec: SortSpec = .default, foldersFirst: Bool = false) -> [FileEntry] {
        entries.sorted { a, b in
            if foldersFirst, a.isDirectory != b.isDirectory { return a.isDirectory }
            let order = primary(a, b, spec.key)
            if order != .orderedSame {
                return spec.ascending ? order == .orderedAscending : order == .orderedDescending
            }
            // name tie-break: ascending whatever the direction, so equal rows do not flip when the user reverses
            let byName = compare(a.name, b.name)
            if byName != .orderedSame { return byName == .orderedAscending }
            return a.url.path < b.url.path
        }
    }

    private static func primary(_ a: FileEntry, _ b: FileEntry, _ key: SortKey) -> ComparisonResult {
        switch key {
        case .name:
            return compare(a.name, b.name)
        case .dateModified:
            return compareOptional(a.modified, b.modified)
        case .kind:
            return compare(a.kind, b.kind)
        case .size:
            // an unknown size (folders) is never in the middle: `compareOptional` puts nil first, ascending sorts it first
            return compareOptional(a.size, b.size)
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
}
