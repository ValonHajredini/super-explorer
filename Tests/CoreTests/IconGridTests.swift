import CoreGraphics
import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Icon grid metrics")
struct IconGridTests {
    @Test func iconSizeStaysInsideFindersUsefulRange() {
        #expect(IconGridMetrics(iconSize: 5).iconSize == IconGridMetrics.minIconSize)
        #expect(IconGridMetrics(iconSize: 4000).iconSize == IconGridMetrics.maxIconSize)
        #expect(IconGridMetrics(iconSize: 100.4).iconSize == 100)
        #expect(IconGridMetrics(iconSize: .nan).iconSize == IconGridMetrics.defaultIconSize)
        #expect(IconViewSettings(iconSize: 9999).iconSize == Double(IconGridMetrics.maxIconSize))
    }

    @Test func aCellGrowsWithTheIconButNeverGetsNarrowerThanAName() {
        let small = IconGridMetrics(iconSize: 32)
        let big = IconGridMetrics(iconSize: 128)
        #expect(small.cellWidth == IconGridMetrics.minimumCellWidth)
        #expect(big.cellWidth == 128 + 2 * IconGridMetrics.sideMargin)
        #expect(big.labelWidth < big.cellWidth)
        let a = small.cellSize(textHeight: 44)
        let b = big.cellSize(textHeight: 44)
        let growth: CGFloat = 128 - 32
        #expect(b.height - a.height == growth, "the cell is taller by exactly the icon's growth")
    }

    @Test func columnsFollowTheWidth() {
        let m = IconGridMetrics(iconSize: 64)  // cell 96
        #expect(m.columnCount(forWidth: 96, spacing: 0, inset: 0) == 1)
        #expect(m.columnCount(forWidth: 300, spacing: 0, inset: 0) == 3)
        #expect(m.columnCount(forWidth: 300, spacing: 10, inset: 10) == 2, "(300 - 20 + 10) / 106 = 2.7")
        #expect(m.columnCount(forWidth: 10, spacing: 0, inset: 0) == 1, "never zero columns")
    }
}
