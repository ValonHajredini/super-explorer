import Foundation

/// Selection arithmetic the list needs that is independent of any view: what a dragged rectangle selects, and what a typed
/// prefix finds.
public enum RowSelection {
    /// How a rectangle drawn with the mouse combines with what was selected when the mouse went down — the same rules as a
    /// ⌘-click and a ⇧-click: nothing held replaces the selection, ⌘ toggles what the rectangle touches, ⇧ adds it.
    public enum MarqueeMode: Sendable, Equatable { case replace, toggle, add }

    /// The selection while a rectangle that touches `hits` is held down, given the rows selected at the press (`base`).
    public static func merged(base: IndexSet, hits: IndexSet, mode: MarqueeMode) -> IndexSet {
        switch mode {
        case .replace: return hits
        case .add: return base.union(hits)
        case .toggle: return base.symmetricDifference(hits)
        }
    }

    /// The rows a rectangle between two heights touches in a list of uniform rows (`rowHeight` points each, the first row
    /// starting `topInset` below the top of the list's coordinates). Empty when the rectangle lies outside the rows.
    public static func rows(fromY y0: Double, toY y1: Double, rowHeight: Double, rowCount: Int, topInset: Double = 0) -> IndexSet {
        guard rowCount > 0, rowHeight > 0 else { return [] }
        let lo = min(y0, y1) - topInset
        let hi = max(y0, y1) - topInset
        let last = Double(rowCount) * rowHeight
        if hi < 0 || lo >= last { return [] }
        let first = max(0, Int((max(lo, 0) / rowHeight).rounded(.down)))
        // a rectangle that ends exactly on a row's top edge does not touch that row
        let lastRow = min(rowCount - 1, Int((min(hi, last - 0.0001) / rowHeight).rounded(.down)))
        return first <= lastRow ? IndexSet(integersIn: first...lastRow) : []
    }

    /// Where a ⇧-click or ⇧-arrow range starts after the selection went from `old` to `new`: a single row is its own anchor, a
    /// range keeps the anchor it grew from (⇧), a row added with ⌘ or a rectangle becomes the anchor, and an anchor that is no
    /// longer selected falls back to the first selected row.
    public static func anchor(after old: IndexSet, new: IndexSet, previous: Int?, extending: Bool) -> Int? {
        if new.isEmpty { return nil }
        if new.count == 1 { return new.first }
        if extending, let previous, new.contains(previous) { return previous }
        let added = new.subtracting(old)
        if added.count == 1 { return added.first }  // ⌘-click added this row
        if let previous, new.contains(previous) { return previous }
        return new.first
    }

    /// The `FileEntry` selection a set of rows stands for, in row order.
    public static func urls(of rows: IndexSet, in entries: [FileEntry]) -> [URL] {
        if rows.count == entries.count { return entries.map(\.url) }  // ⌘A: no per-row work
        var out: [URL] = []
        out.reserveCapacity(rows.count)
        for range in rows.rangeView {
            let hi = min(range.upperBound, entries.count)
            if range.lowerBound < hi { for i in range.lowerBound..<hi { out.append(entries[i].url) } }
        }
        return out
    }
}
