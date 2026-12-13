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

    // MARK: MS1 — only the icon and the name are the file

    /// A 96 × 125 cell at the default icon size, at (100, 200): the icon is at x 116…180, y 206…270.
    private let metrics = IconGridMetrics(iconSize: 64)
    private let cell = CGRect(x: 100, y: 200, width: 96, height: 125)

    @Test func theSpacingLeavesRoomForARectangle() {
        #expect((12.0...16.0).contains(IconGridMetrics.itemSpacing))
        #expect((10.0...14.0).contains(IconGridMetrics.lineSpacing))
    }

    @Test func theIconAndTheNamePillSitWhereTheTileDrawsThem() {
        #expect(metrics.iconRect(inCell: cell) == CGRect(x: 116, y: 206, width: 64, height: 64))
        // a short name: a pill as wide as the text, 4 pt each side, one line under the icon
        #expect(metrics.nameRect(inCell: cell, textWidth: 30, lineHeight: 15) == CGRect(x: 129, y: 273, width: 38, height: 17))
        // one that needs two lines: the whole label's width, two lines high
        let long = metrics.nameRect(inCell: cell, textWidth: 200, lineHeight: 15)
        #expect(long.width == metrics.labelWidth + 8 && long.height == 32, "\(long)")
    }

    @Test func aRectangleTakesAFileOnlyWhenItTouchesItsIconOrName() {
        func touches(_ band: CGRect) -> Bool { metrics.band(band, touchesCell: cell, textWidth: 30, lineHeight: 15) }
        #expect(touches(CGRect(x: 0, y: 0, width: 120, height: 210)), "reaches into the icon's corner")
        #expect(touches(CGRect(x: 140, y: 280, width: 300, height: 100)), "crosses the name")
        #expect(!touches(CGRect(x: 0, y: 0, width: 110, height: 400)), "only the cell's left margin")
        #expect(!touches(CGRect(x: 183, y: 200, width: 40, height: 90)), "only the right margin")
        #expect(!touches(CGRect(x: 100, y: 274, width: 25, height: 40)), "beside a short name, under the icon")
        #expect(!touches(CGRect(x: 100, y: 295, width: 96, height: 30)), "under the name, where the size is written")
        // dragged straight along a row there is no height at all: it is still a line that crosses the icons
        #expect(touches(CGRect(x: 90, y: 240, width: 60, height: 0)))
        #expect(!touches(CGRect(x: 90, y: 201, width: 60, height: 0)))
    }
}
