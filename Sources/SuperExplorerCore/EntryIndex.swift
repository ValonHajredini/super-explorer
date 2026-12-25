import Foundation

/// Where each entry of a list sits: URL → row. Built once per list — off the main thread for a big one (`EntryPipeline`) — so that
/// turning a selection into rows, or into its entries, costs one lookup per selected item instead of a pass over the whole list:
/// with 100,000 rows that pass hashed every URL (~50 ms) on each selection change, i.e. on every arrow key.
public struct EntryIndex: Sendable {
    private let rowByURL: [URL: Int]
    /// How many entries the list had.
    public let count: Int

    public init(_ entries: [FileEntry]) {
        var map = [URL: Int](minimumCapacity: entries.count)
        for (row, entry) in entries.enumerated() { map[entry.url] = row }
        rowByURL = map
        count = entries.count
    }

    public func row(of url: URL) -> Int? { rowByURL[url] }
    public subscript(url: URL) -> Int? { rowByURL[url] }

    /// The rows of the `urls` the list has, ascending, each once.
    public func rows(of urls: [URL]) -> [Int] {
        var rows: [Int] = []
        rows.reserveCapacity(urls.count)
        for url in urls { if let row = rowByURL[url] { rows.append(row) } }
        rows.sort()
        var unique: [Int] = []
        unique.reserveCapacity(rows.count)
        for row in rows where unique.last != row { unique.append(row) }
        return unique
    }

    /// The same rows as an `IndexSet`.
    public func rowSet(of urls: [URL]) -> IndexSet {
        let rows = rows(of: urls)
        if rows.count == count, count > 0 { return IndexSet(integersIn: 0..<count) }
        var set = IndexSet()
        var start: Int?
        var previous = -2
        for row in rows {
            if row != previous + 1 {
                if let s = start { set.insert(integersIn: s...previous) }
                start = row
            }
            previous = row
        }
        if let s = start { set.insert(integersIn: s...previous) }
        return set
    }
}

extension RowSelection {
    /// Does `urls` name every entry of `entries`, in their order? (What ⌘A pushes: the very URLs of the list, so the check is one
    /// identity comparison per row, here — in the optimised Core module — rather than in a loop of the app's.)
    public static func isWholeList(_ urls: [URL], of entries: [FileEntry]) -> Bool {
        guard urls.count == entries.count, !urls.isEmpty else { return false }
        for i in urls.indices where urls[i] != entries[i].url { return false }
        return true
    }
}
