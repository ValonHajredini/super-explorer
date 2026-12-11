import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Status bar · shortening the path from the left")
struct CrumbFitTests {
    // Macintosh HD › Users › me › Projects › notes.md — each item with its separator, the name last
    private let widths: [CGFloat] = [100, 50, 30, 70, 60]
    private let gap: CGFloat = 4
    private let ellipsis: CGFloat = 24

    private func hidden(_ available: CGFloat, _ w: [CGFloat]? = nil) -> Int {
        CrumbFit.hiddenCount(widths: w ?? widths, available: available, gap: gap, ellipsis: ellipsis)
    }

    @Test func everythingFitsNothingIsHidden() {
        // 100 + 50 + 30 + 70 + 60 + 4 gaps of 4 = 326
        #expect(hidden(326) == 0)
        #expect(hidden(1000) == 0)
    }

    @Test func theVolumeGoesFirstThenTheNextFolder() {
        // one hidden: ellipsis 24 + gap 4 + (50 + 30 + 70 + 60 + 3 gaps) = 250
        #expect(hidden(325) == 1)
        #expect(hidden(250) == 1)
        // two hidden: 24 + 4 + (30 + 70 + 60 + 2 gaps) = 196
        #expect(hidden(249) == 2)
        #expect(hidden(196) == 2)
        // three hidden: 24 + 4 + (70 + 60 + 1 gap) = 162
        #expect(hidden(195) == 3)
        #expect(hidden(162) == 3)
    }

    @Test func theFolderAndTheItemNeverGoEvenWhenTheyDoNotFit() {
        #expect(hidden(161) == 3)
        #expect(hidden(0) == 3)
    }

    @Test func aShortPathHasNothingToHide() {
        #expect(hidden(0, [80, 60]) == 0)  // the folder and the item: always shown
        #expect(hidden(0, [80]) == 0)
        #expect(hidden(0, []) == 0)
        // three items: only the first can go
        #expect(hidden(10, [100, 50, 60]) == 1)
        #expect(hidden(100, [100, 50, 60]) == 1)  // 24 + 4 + 50 + 60 + 4 = 142 > 100, still 1 (the most that can go)
        #expect(hidden(142, [100, 50, 60]) == 1)
        #expect(hidden(218, [100, 50, 60]) == 0)  // 100 + 50 + 60 + 8
    }

    @Test func hidingNeverIncreasesAsRoomGrows() {
        var last = Int.max
        for room in stride(from: 0, through: 400, by: 1) {
            let now = hidden(CGFloat(room))
            #expect(now <= last, "room \(room): \(last) → \(now)")
            last = now
        }
    }
}
