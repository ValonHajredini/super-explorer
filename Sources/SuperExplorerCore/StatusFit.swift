import Foundation

/// Which wording the status bar shows (Hap's `statusFit.ts`, Q2.8) — decided from what the regions REALLY take, never from
/// the window's width. The app measures the natural width of every wording (left: full / short; right: full / short / hidden)
/// and the bar's width, and asks `choose`; the answer only depends on those numbers, never on the wording now shown, so
/// measuring cannot feed back into itself.
///
/// The three regions are `[left] [centre: the selection's path] [right]`. The centre takes whatever the sides leave and
/// shortens its crumbs from the left, so what runs out first is the sides' wording — most important text last:
/// 1. everything long, the path keeps `centerMinimum`;
/// 2. the right side says "412 GB free" instead of "Macintosh HD · 412 GB of 994 GB free";
/// 3. the left side says "7 items · 1 sel." instead of "7 items, 3 groups  1 selected (3.2 GB)";
/// 4. the path may be squeezed to `centerFloor` (its last crumbs still show, cut off);
/// 5. the right side's wording is dropped (anything else in that region, like the icon-size slider, stays) rather than leave the
///    path less than that;
/// and only a bar that cannot hold even that makes the path (then the left side) cut its text with an ellipsis.
public enum StatusFit {
    /// The room the path keeps before a side gives up its long wording: about "… › folder › name".
    public static let centerMinimum: CGFloat = 200
    /// The least a path is worth showing ("… › folder › na…"): below it the disk text goes before the path shrinks further.
    public static let centerFloor: CGFloat = 120
    /// Sub-pixel rounding slack, so a wording that "just" fits never wraps at the edge.
    public static let slack: CGFloat = 0.5

    public enum Left: Int, Sendable, Comparable {
        case full, short
        public static func < (a: Left, b: Left) -> Bool { a.rawValue < b.rawValue }
    }

    public enum Right: Int, Sendable, Comparable {
        case full, short
        /// The disk wording is dropped; anything else the region holds stays.
        case hidden
        public static func < (a: Right, b: Right) -> Bool { a.rawValue < b.rawValue }
    }

    public struct Wording: Sendable, Equatable {
        public var left: Left
        public var right: Right
        public init(left: Left, right: Right) {
            self.left = left
            self.right = right
        }
        public static let full = Wording(left: .full, right: .full)
    }

    /// The natural width (nothing ellipsised) of each side with each wording, in points.
    public struct Widths: Sendable, Equatable {
        public var leftFull: CGFloat
        public var leftShort: CGFloat
        public var rightFull: CGFloat
        public var rightShort: CGFloat
        public var rightHidden: CGFloat

        public init(leftFull: CGFloat, leftShort: CGFloat, rightFull: CGFloat, rightShort: CGFloat, rightHidden: CGFloat) {
            self.leftFull = leftFull
            self.leftShort = leftShort
            self.rightFull = rightFull
            self.rightShort = rightShort
            self.rightHidden = rightHidden
        }

        public func left(_ wording: Left) -> CGFloat { wording == .full ? leftFull : leftShort }

        public func right(_ wording: Right) -> CGFloat {
            switch wording {
            case .full: return rightFull
            case .short: return rightShort
            case .hidden: return rightHidden
            }
        }
    }

    /// The wording that fits. `bar` is the bar's content width, `gap` the space between two regions (there are two),
    /// `centerUsed` whether the centre shows anything (a path) and so wants `centerMinimum`.
    public static func choose(bar: CGFloat, gap: CGFloat, widths: Widths, centerUsed: Bool) -> Wording {
        let centre = centerUsed ? centerMinimum : 0
        let floor = centerUsed ? centerFloor : 0
        func fits(_ w: Wording, centre: CGFloat) -> Bool {
            widths.left(w.left) + 2 * gap + centre + widths.right(w.right) <= bar + slack
        }
        let ladder: [(Wording, CGFloat)] = [
            (Wording(left: .full, right: .full), centre),
            (Wording(left: .full, right: .short), centre),
            (Wording(left: .short, right: .short), centre),
            (Wording(left: .short, right: .short), floor),
        ]
        for (wording, room) in ladder where fits(wording, centre: room) { return wording }
        return Wording(left: .short, right: .hidden)
    }
}
