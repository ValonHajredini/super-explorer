import Foundation

public enum SortKey: String, Sendable, Codable, CaseIterable {
    case name, dateModified, kind, size
    /// The other date columns of the list (Finder can sort by every column it shows).
    case dateCreated, dateLastOpened, dateAdded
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

    /// The direction a column starts in when you click its header for the first time. Finder starts the name, the kind and
    /// the date-less columns A → Z and everything measured — dates, sizes — with the biggest / newest on top.
    public static func firstClick(on key: SortKey) -> SortSpec {
        switch key {
        case .name, .kind: return SortSpec(key, ascending: true)
        case .dateModified, .dateCreated, .dateLastOpened, .dateAdded, .size: return SortSpec(key, ascending: false)
        }
    }
}

/// Finder order: `localizedStandardCompare` — numbers compare as numbers ("file2" < "file10"), case and accents are
/// mostly ignored ("éclair" sorts with the e's), and it follows the user's locale.
public enum FinderOrder {
    /// From this many entries on `sorted` first lays them out with cheap keys (`FastOrder`) and only then runs the exact sort. Measured (X28): it is
    /// quicker from 16 names on, three to four times at 100, six times at 2,000 — and a folder is sorted again each time something in it changes.
    public static let fastThreshold = 16

    public static func compare(_ a: String, _ b: String) -> ComparisonResult {
        a.localizedStandardCompare(b)
    }

    /// Sort `entries` by `spec`. Folders are mixed with files (Finder's default in a list); `foldersFirst` groups them on top.
    /// Ties always fall back to the name, then the path, so the order is total and stable between refreshes.
    ///
    /// `localizedStandardCompare` is the order Finder uses and the only judge of it — but it holds a lock inside the system,
    /// so 100,000 names take ~0.6 s and more threads do not help. A list is therefore first laid out by `FastOrder` (the same
    /// rules written for plain ASCII names, ~10× faster) and then handed to the exact sort, which finds it already in order
    /// and only checks (a stable merge sort is linear on sorted input). Whatever the fast pass got wrong — an accent, a
    /// locale's contraction — the exact pass puts right, so the result is always exactly Finder's.
    public static func sorted(_ entries: [FileEntry], by spec: SortSpec = .default, foldersFirst: Bool = false) -> [FileEntry] {
        if entries.count < fastThreshold { return exactSorted(entries, by: spec, foldersFirst: foldersFirst) }
        let layout = FastOrder.order(of: entries, by: spec, foldersFirst: foldersFirst)
        var laidOut = [FileEntry]()
        laidOut.reserveCapacity(entries.count)
        for i in layout { laidOut.append(entries[Int(i)]) }
        return exactSorted(laidOut, by: spec, foldersFirst: foldersFirst)
    }

    /// The reference sort: every comparison goes through `localizedStandardCompare`.
    public static func exactSorted(_ entries: [FileEntry], by spec: SortSpec = .default, foldersFirst: Bool = false) -> [FileEntry] {
        entries.sorted { a, b in
            if foldersFirst, a.isDirectory != b.isDirectory { return a.isDirectory }
            if spec.key == .size {
                // a size below zero is a folder FS1 has not measured (yet): last, whichever way the list goes
                let unmeasuredA = isUnmeasured(a), unmeasuredB = isUnmeasured(b)
                if unmeasuredA != unmeasuredB { return unmeasuredB }
            }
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

    /// FS1 sorts folders by their measured size (`FolderSizeRanking`): a folder it has no number for yet carries a size of −1. Such an entry
    /// is never in the middle of the list — it sorts after every measured one in both directions. (A folder with no size at all, `nil`,
    /// is the plain listing's: first when ascending, as before.)
    static func isUnmeasured(_ entry: FileEntry) -> Bool { (entry.size ?? 0) < 0 }

    private static func primary(_ a: FileEntry, _ b: FileEntry, _ key: SortKey) -> ComparisonResult {
        switch key {
        case .name:
            return compare(a.name, b.name)
        case .dateModified:
            return compareOptional(a.modified, b.modified)
        case .dateCreated:
            return compareOptional(a.created, b.created)
        case .dateLastOpened:
            return compareOptional(a.lastOpened, b.lastOpened)
        case .dateAdded:
            return compareOptional(a.dateAdded, b.dateAdded)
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
