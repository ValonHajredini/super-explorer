import Foundation

public enum CrumbFit {
    /// Sub-pixel rounding slack, so a path that "just" fits never wraps at the edge.
    public static let slack: CGFloat = 0.5

    /// How many leading items of the path to put behind a "…" so the rest fits in `available` points:
    /// "Macintosh HD › Users › me › Projects › notes.md" becomes "… › Projects › notes.md" (Hap's `fitFromLeft`).
    /// Items go from the LEFT (the volume first) and the last two — the folder the selection is in and the selection itself —
    /// always stay (the view cuts them with an ellipsis if even they are too wide).
    ///
    /// `widths[i]` is item i's natural width with its separator, the selection's name last; `gap` the space between two items;
    /// `ellipsis` the width of the "…" item with its separator. Returns 0 when everything fits (no "…" at all), at most
    /// `widths.count - 2`.
    public static func hiddenCount(widths: [CGFloat], available: CGFloat, gap: CGFloat, ellipsis: CGFloat) -> Int {
        let n = widths.count
        if n <= 2 { return 0 }
        func tail(from: Int) -> CGFloat {
            var sum = gap * CGFloat(n - from - 1)
            for i in from..<n { sum += widths[i] }
            return sum
        }
        if tail(from: 0) <= available + slack { return 0 }
        for from in 1...(n - 2) where ellipsis + gap + tail(from: from) <= available + slack { return from }
        return n - 2
    }
}
