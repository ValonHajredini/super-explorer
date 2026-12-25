import CoreGraphics

/// Where a grid scrolls to so that one tile shows whole: no further than it takes, as a list does (X28).
public enum GridScroll {
    /// The new top edge of what the user sees, in the grid's coordinates; nil = the tile shows already.
    /// - Parameters:
    ///   - tile: the tile's top and bottom edge.
    ///   - seen: the part of the grid the user sees now, between the toolbar and the bars below.
    ///   - margin: the room left between the tile and the edge it comes in at.
    ///   - isFirstRow: the first row brings what stands above it (the grid's header) along: the top of the grid is 0.
    public static func top(
        toShow tile: (top: CGFloat, bottom: CGFloat), seen: (top: CGFloat, bottom: CGFloat), margin: CGFloat, isFirstRow: Bool
    ) -> CGFloat? {
        let height = seen.bottom - seen.top
        guard height > 0, tile.bottom > tile.top else { return nil }
        let wanted: CGFloat
        if tile.top < seen.top {
            wanted = isFirstRow ? 0 : max(0, tile.top - margin)
        } else if tile.bottom > seen.bottom {
            // a tile that is taller than what is seen shows its top: that is where its picture and the start of its name are
            wanted = min(tile.bottom + margin - height, tile.top)
        } else {
            return nil
        }
        return abs(wanted - seen.top) > 0.5 ? wanted : nil
    }
}
