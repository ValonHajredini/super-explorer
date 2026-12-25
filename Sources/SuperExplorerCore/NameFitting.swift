import Foundation

/// The name under an icon: wrapped to at most two lines and, when it is still too long, cut in the MIDDLE ("a-long-na…me.txt"),
/// so the start and the extension both stay readable — what Finder's icon view does. Pure: the view says how many lines a text
/// takes at its width, this finds the longest start + end that fits.
public enum NameFitting {
    public static let ellipsis = "…"

    /// `name` if it fits in `maxLines` lines, else its start and its end with an ellipsis between them — as many characters
    /// as still fit. `lines` answers "how many lines does this text need?" (monotonic enough: more text never needs fewer).
    public static func fit(_ name: String, maxLines: Int, lines: (String) -> Int) -> String {
        if lines(name) <= maxLines { return name }
        let characters = Array(name)
        // `kept` characters stay: the head gets the larger half (a name's start says more than its middle; the tail keeps the extension)
        func candidate(_ kept: Int) -> String {
            let tail = kept / 2
            let head = kept - tail
            return String(characters.prefix(head)) + ellipsis + String(characters.suffix(tail))
        }
        var low = 0
        var high = max(0, characters.count - 1)
        while low < high {
            let mid = (low + high + 1) / 2
            if lines(candidate(mid)) <= maxLines { low = mid } else { high = mid - 1 }
        }
        return candidate(low)
    }
}

/// How a selection moves through the grid: arrow keys by tile and by row, and the contiguous range a ⇧-click or ⇧-arrow selects.
public enum GridSelection {
    public enum Direction: Sendable { case left, right, up, down }

    /// The tile an arrow key selects when nothing is selected, as Finder does: the first for → and ↓, the last for ← and ↑.
    /// `nil` in an empty folder.
    public static func start(_ direction: Direction, count: Int) -> Int? {
        guard count > 0 else { return nil }
        switch direction {
        case .right, .down: return 0
        case .left, .up: return count - 1
        }
    }

    /// Where an arrow key moves from `index` in a grid of `count` tiles laid out `columns` per row, in reading order.
    /// Stays put at an edge; ↓ from a row above a shorter last row lands on the last tile (as Finder does).
    public static func move(_ index: Int, _ direction: Direction, count: Int, columns: Int) -> Int {
        guard count > 0 else { return 0 }
        let columns = max(1, columns)
        let i = min(max(index, 0), count - 1)
        switch direction {
        case .left: return max(0, i - 1)
        case .right: return min(count - 1, i + 1)
        case .up: return i - columns >= 0 ? i - columns : i
        case .down:
            if i + columns < count { return i + columns }
            let lastRow = (count - 1) / columns
            return i / columns < lastRow ? count - 1 : i
        }
    }

    /// Everything between `anchor` and `focus`, both included, in either order.
    public static func range(from anchor: Int, to focus: Int) -> ClosedRange<Int> { min(anchor, focus)...max(anchor, focus) }
}
