import CoreGraphics
import Foundation

/// The numbers of the icon view's grid that follow from the icon size (the status bar's slider). Pure, so the sizes the
/// view lays out and the sizes the thumbnails are asked for come from one place.
public struct IconGridMetrics: Sendable, Equatable {
    /// Finder's slider runs 16…512; below 32 pt a name no longer fits under an icon, above 256 pt one icon fills a window.
    public static let minIconSize: CGFloat = 32
    public static let maxIconSize: CGFloat = 256
    /// Finder's default icon size.
    public static let defaultIconSize: CGFloat = 64

    /// Room around an icon inside its cell, and between the icon and the name.
    public static let verticalPadding: CGFloat = 6
    public static let iconToTextGap: CGFloat = 4
    /// A cell is never narrower than a name needs, so a small icon still gets a readable two-line label.
    public static let minimumCellWidth: CGFloat = 88
    /// Cell width = icon + this on each side (Finder's "small" grid spacing).
    public static let sideMargin: CGFloat = 16
    /// The least room between two cells side by side, and between two lines of cells (MS1): with the margins inside a cell it is
    /// the room a selection rectangle can start in without touching a neighbour.
    public static let itemSpacing: CGFloat = 12
    public static let lineSpacing: CGFloat = 12

    public let iconSize: CGFloat

    public init(iconSize: CGFloat) { self.iconSize = Self.clamp(iconSize) }

    public static func clamp(_ iconSize: CGFloat) -> CGFloat {
        guard iconSize.isFinite else { return defaultIconSize }
        return min(max(iconSize.rounded(), minIconSize), maxIconSize)
    }

    /// The width of one cell: the icon with a margin, never less than `minimumCellWidth`.
    public var cellWidth: CGFloat { max(iconSize + 2 * Self.sideMargin, Self.minimumCellWidth) }

    /// The width the name label wraps at.
    public var labelWidth: CGFloat { cellWidth - 8 }

    // MARK: what is "the file" in a cell (MS1)

    // Only the icon and the name are the file, as in Finder: a press there selects and drags it, a press anywhere else in the
    // cell is a press on the background, which starts a selection rectangle. Cell coordinates are top-left (a flipped view).

    /// The icon's (the thumbnail's) box, centred at the top of the cell.
    public func iconRect(inCell cell: CGRect) -> CGRect {
        CGRect(x: cell.minX + ((cell.width - iconSize) / 2).rounded(), y: cell.minY + Self.verticalPadding, width: iconSize, height: iconSize)
    }

    /// The pill under the icon that holds the name: as wide as the name (`textWidth` = its width on ONE line) with a little
    /// room left and right, and two lines high when one line does not hold it.
    public func nameRect(inCell cell: CGRect, textWidth: CGFloat, lineHeight: CGFloat) -> CGRect {
        let oneLine = textWidth <= labelWidth - 8
        let width = oneLine ? ceil(textWidth) : labelWidth
        let height = (oneLine ? lineHeight : 2 * lineHeight) + 2
        let top = iconRect(inCell: cell).maxY + Self.iconToTextGap - 1
        return CGRect(x: cell.minX + ((cell.width - width) / 2).rounded() - 4, y: top, width: width + 8, height: height)
    }

    /// Does a selection rectangle touch the file in this cell (its icon or its name, not merely the cell's margins)?
    public func band(_ band: CGRect, touchesCell cell: CGRect, textWidth: CGFloat, lineHeight: CGFloat) -> Bool {
        // a rectangle dragged straight along a row has no height: it is still a line that crosses things
        let line = CGRect(x: band.minX, y: band.minY, width: max(band.width, 1), height: max(band.height, 1))
        return line.intersects(iconRect(inCell: cell)) || line.intersects(nameRect(inCell: cell, textWidth: textWidth, lineHeight: lineHeight))
    }

    /// One cell: padding, the icon, a gap and the text block (`textHeight` = two name lines + the info line, which the view
    /// measures from its font), padding.
    public func cellSize(textHeight: CGFloat) -> CGSize {
        CGSize(
            width: cellWidth,
            height: Self.verticalPadding + iconSize + Self.iconToTextGap + textHeight + Self.verticalPadding)
    }

    /// How many cells fit side by side in `width` (at least one).
    public func columnCount(forWidth width: CGFloat, spacing: CGFloat, inset: CGFloat) -> Int {
        let usable = width - 2 * inset + spacing
        return max(1, Int((usable / (cellWidth + spacing)).rounded(.down)))
    }
}

/// What the icon view remembers between launches (settings namespace `icon-view`).
public struct IconViewSettings: Codable, Equatable, Sendable {
    public static let namespace = "icon-view"
    public var iconSize: Double

    public init(iconSize: Double = Double(IconGridMetrics.defaultIconSize)) {
        self.iconSize = Double(IconGridMetrics.clamp(CGFloat(iconSize)))
    }
}
