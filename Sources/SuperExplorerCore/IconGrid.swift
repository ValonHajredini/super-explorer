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
