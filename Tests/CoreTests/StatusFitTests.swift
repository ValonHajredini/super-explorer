import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Status bar · which wording fits")
struct StatusFitTests {
    /// Widths in the proportions the real bar has: "7 items, 3 groups  1 selected (3.2 GB)" 230 / "7 items · 1 sel." 105,
    /// "Macintosh HD · 412 GB of 994 GB free" 235 / "412 GB free" 75, and 140 that is always there (the icon-size slider).
    private let widths = StatusFit.Widths(leftFull: 230, leftShort: 105, rightFull: 235 + 140, rightShort: 75 + 140, rightHidden: 140)
    private let gap: CGFloat = 12

    private func choose(_ bar: CGFloat, centerUsed: Bool = true, _ w: StatusFit.Widths? = nil) -> StatusFit.Wording {
        StatusFit.choose(bar: bar, gap: gap, widths: w ?? widths, centerUsed: centerUsed)
    }

    @Test func aWideBarSaysEverythingLong() {
        #expect(choose(1200) == .full)
        // 230 + 24 + 200 + 375 = 829: exactly enough
        #expect(choose(829) == .full)
    }

    @Test func theRightSideShortensFirst() {
        #expect(choose(828) == StatusFit.Wording(left: .full, right: .short))
        // 230 + 24 + 200 + 215 = 669
        #expect(choose(669) == StatusFit.Wording(left: .full, right: .short))
    }

    @Test func thenTheLeftSideShortens() {
        #expect(choose(668) == StatusFit.Wording(left: .short, right: .short))
        // 105 + 24 + 200 + 215 = 544
        #expect(choose(544) == StatusFit.Wording(left: .short, right: .short))
    }

    @Test func thenThePathIsSqueezedToItsFloorBeforeAnyTextIsDropped() {
        // the path gives up its minimum but keeps its floor: 105 + 24 + 120 + 215 = 464
        #expect(choose(543) == StatusFit.Wording(left: .short, right: .short))
        #expect(choose(464) == StatusFit.Wording(left: .short, right: .short))
    }

    @Test func thenTheDiskTextGoesButWhatElseTheRegionHoldsStays() {
        // below the floor the disk text leaves instead (the slider stays), and the path gets what that frees
        #expect(choose(463) == StatusFit.Wording(left: .short, right: .hidden))
        #expect(choose(10) == StatusFit.Wording(left: .short, right: .hidden), "nothing fits: the shortest, the left side cuts itself")
    }

    @Test func withoutAPathTheDiskTextOnlyGoesWhenItReallyDoesNotFit() {
        // no crumbs, so no floor either: 105 + 24 + 215 = 344
        #expect(choose(344, centerUsed: false) == StatusFit.Wording(left: .short, right: .short))
        #expect(choose(343, centerUsed: false) == StatusFit.Wording(left: .short, right: .hidden))
    }

    @Test func aSelectionlessBarDoesNotReserveRoomForAPath() {
        // nothing selected: no crumbs, so the long wording needs no 200 pt for them
        #expect(choose(629, centerUsed: false) == .full)
        #expect(choose(628, centerUsed: false) == StatusFit.Wording(left: .full, right: .short))
        // the same bar with a path to show has to shorten the left side too
        #expect(choose(628, centerUsed: true) == StatusFit.Wording(left: .short, right: .short))
    }

    @Test func theWordingOnlyGetsShorterAsTheBarShrinks() {
        for centerUsed in [true, false] {
            var last = StatusFit.Wording.full
            for bar in stride(from: 1400, through: 0, by: -1) {
                let now = choose(CGFloat(bar), centerUsed: centerUsed)
                #expect(now.left >= last.left && now.right >= last.right, "bar \(bar): \(last) → \(now)")
                last = now
            }
        }
    }

    @Test func theChosenWordingReallyFitsWheneverAnyWordingDoes() {
        for bar in stride(from: 0, through: 1400, by: 3) {
            let w = choose(CGFloat(bar), centerUsed: false)
            let used = widths.left(w.left) + 2 * gap + widths.right(w.right)
            if widths.leftShort + 2 * gap + widths.rightHidden <= CGFloat(bar) + StatusFit.slack {
                #expect(used <= CGFloat(bar) + StatusFit.slack, "bar \(bar) chose \(w) taking \(used)")
            }
        }
    }

    @Test func aRightSideWithoutAnyShortWordingCostsTheSameInEveryWording() {
        // a right side whose widths are equal (nothing in it has a short form): shortening it frees nothing, so only the
        // left side's wording changes the answer
        let flat = StatusFit.Widths(leftFull: 230, leftShort: 105, rightFull: 140, rightShort: 140, rightHidden: 140)
        #expect(choose(594, flat) == .full)  // 230 + 24 + 200 + 140
        #expect(choose(593, flat).left == .short)
        #expect(choose(469, flat).left == .short)  // 105 + 24 + 200 + 140
        #expect(choose(468, flat).left == .short)  // the path is squeezed, nothing else can give
        #expect(choose(10, flat) == StatusFit.Wording(left: .short, right: .hidden))
    }
}
