import Foundation

/// What changed between two listings of the same list, described as the row updates a table can apply one by one instead of
/// reloading everything — a reload loses the selection's anchor and redraws every row, which is what "no flicker on refresh" rules out.
/// Rows are told apart by URL (a file that changed size is the same row, redrawn; one that was renamed is a removal and an insertion).
public struct ListDiff: Equatable, Sendable {
    /// Rows of the OLD list to remove (ascending).
    public var removed: [Int]
    /// Rows of the NEW list to insert (ascending).
    public var inserted: [Int]
    /// Rows of the NEW list that exist in both lists but whose entry differs (redraw them).
    public var changed: [Int]

    public var isEmpty: Bool { removed.isEmpty && inserted.isEmpty && changed.isEmpty }

    /// The edit that turns `old` into `new`, or `nil` when it is not worth describing — the two disagree over a stretch longer
    /// than `maxStretch` (a re-sort, a different folder): reload instead. Cost: one pass over both lists, plus a diff of the
    /// stretch between the common start and the common end.
    public static func between(_ old: [FileEntry], _ new: [FileEntry], maxStretch: Int = 3_000) -> ListDiff? {
        var prefix = 0
        let shared = min(old.count, new.count)
        var changed: [Int] = []
        while prefix < shared, old[prefix].url == new[prefix].url {
            if old[prefix] != new[prefix] { changed.append(prefix) }
            prefix += 1
        }
        var suffix = 0
        var suffixChanged: [Int] = []
        while suffix < shared - prefix, old[old.count - 1 - suffix].url == new[new.count - 1 - suffix].url {
            if old[old.count - 1 - suffix] != new[new.count - 1 - suffix] { suffixChanged.append(new.count - 1 - suffix) }
            suffix += 1
        }
        let oldMiddle = prefix..<(old.count - suffix)
        let newMiddle = prefix..<(new.count - suffix)
        if oldMiddle.count > maxStretch || newMiddle.count > maxStretch { return nil }

        var removed: [Int] = []
        var inserted: [Int] = []
        if !oldMiddle.isEmpty || !newMiddle.isEmpty {
            let oldIDs = old[oldMiddle].map(\.url)
            let newIDs = new[newMiddle].map(\.url)
            let difference = newIDs.difference(from: oldIDs)
            var matchedOld = IndexSet(integersIn: 0..<oldIDs.count)
            var matchedNew = IndexSet(integersIn: 0..<newIDs.count)
            for change in difference {
                switch change {
                case .remove(let offset, _, _):
                    removed.append(oldMiddle.lowerBound + offset)
                    matchedOld.remove(offset)
                case .insert(let offset, _, _):
                    inserted.append(newMiddle.lowerBound + offset)
                    matchedNew.remove(offset)
                }
            }
            // rows kept by the diff, in both lists in the same order: compare their entries
            let keptOld = matchedOld.map { oldMiddle.lowerBound + $0 }
            let keptNew = matchedNew.map { newMiddle.lowerBound + $0 }
            for (o, n) in zip(keptOld, keptNew) where old[o] != new[n] { changed.append(n) }
        }
        return ListDiff(
            removed: removed.sorted(), inserted: inserted.sorted(), changed: (changed + suffixChanged).sorted())
    }
}

/// Which strings decide how wide a column must be to show all of its text: measuring 100,000 of them is pointless when a few dozen
/// of the longest are enough.
public enum ColumnFit {
    /// The `limit` longest strings (by characters), longest first, ties in the order given. Width follows length closely enough
    /// that the widest string is always among them for the proportional system font.
    public static func widest(_ strings: some Sequence<String>, limit: Int = 48) -> [String] {
        var best: [(length: Int, text: String)] = []
        for text in strings {
            let length = text.utf16.count
            if best.count == limit, let shortest = best.last, length <= shortest.length { continue }
            let at = best.firstIndex { length > $0.length } ?? best.count
            best.insert((length, text), at: at)
            if best.count > limit { best.removeLast() }
        }
        return best.map(\.text)
    }
}
