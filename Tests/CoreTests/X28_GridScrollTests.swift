import CoreGraphics
import Testing

@testable import SuperExplorerCore

/// Which way, and how far, the icon view scrolls to a tile (X28). Rows of 125 pt every 137 pt under a header of 58 pt, 600 pt of them seen.
@Suite("X28 · A grid scrolls no further than it takes")
struct GridScrollTests {
    private func row(_ n: Int) -> (top: CGFloat, bottom: CGFloat) { (58 + 137 * CGFloat(n), 58 + 137 * CGFloat(n) + 125) }
    private func top(_ n: Int, seenFrom top: CGFloat, height: CGFloat = 600) -> CGFloat? {
        GridScroll.top(toShow: row(n), seen: (top, top + height), margin: 6, isFirstRow: n == 0)
    }

    @Test func aTileThatShowsStaysWhereItIs() {
        #expect(top(0, seenFrom: 0) == nil)
        #expect(top(3, seenFrom: 0) == nil)  // 469…594
        #expect(top(5, seenFrom: 300) == nil)
        #expect(top(3, seenFrom: 469) == nil, "right at the edge is whole, too")
    }

    @Test func belowComesInAtTheBottomAboveAtTheTop() {
        let down = top(4, seenFrom: 0)  // 606…731
        #expect(down == 137)  // 731 + 6 − 600
        let up = top(2, seenFrom: 1000)  // 332…457
        #expect(up == 326)
        // …and there it shows whole
        #expect(top(4, seenFrom: down!) == nil)
        #expect(top(2, seenFrom: up!) == nil)
    }

    @Test func aTileCutOffAtAnEdgeIsBroughtInWhole() {
        #expect(top(3, seenFrom: 0, height: 560) == 40)
        #expect(top(3, seenFrom: 500) == 463)
    }

    @Test func theFirstRowBringsTheHeaderAlong() {
        #expect(top(0, seenFrom: 900) == 0)
        #expect(top(0, seenFrom: 60) == 0)
    }

    @Test func aTileTallerThanWhatIsSeenShowsItsTop() {
        #expect(top(4, seenFrom: 0, height: 90) == 606)
        #expect(top(4, seenFrom: 606, height: 90) == nil, "and stays there")
        #expect(top(4, seenFrom: 900, height: 90) == 600)
    }

    /// The insets can be wider than the pane for a moment (X24): nothing sensible to do then.
    @Test func nothingIsSeen() {
        #expect(top(4, seenFrom: 0, height: 0) == nil)
        #expect(top(4, seenFrom: 0, height: -40) == nil)
        #expect(GridScroll.top(toShow: (0, 0), seen: (100, 700), margin: 6, isFirstRow: false) == nil)
    }
}
