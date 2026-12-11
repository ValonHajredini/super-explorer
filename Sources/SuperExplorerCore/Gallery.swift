import CoreGraphics
import Foundation

/// The numbers of the gallery view (V3): a big preview of the selected item over a strip of thumbnails. Pure, so the rules the
/// view lays out by — how big a picture is drawn, how many pixels are decoded for it, where the strip scrolls to centre an
/// item — are tested without a window.
public enum GalleryLayout {
    // MARK: the strip

    /// The thumbnail's side in a strip tile, in points. Finder's default icon size on purpose: Quick Look thumbnails are
    /// bucketed (`ThumbnailSizing`), so a strip tile asks for the 64 pt bucket the icon view already filled.
    public static let thumbnailSide: CGFloat = 64
    /// Room between a thumbnail and the edge of its tile: the selection ring is drawn there.
    public static let tilePadding: CGFloat = 5
    /// One strip tile is a square of this side.
    public static var itemSide: CGFloat { thumbnailSide + 2 * tilePadding }
    /// Space between two tiles.
    public static let itemSpacing: CGFloat = 4
    /// Space above and below the tiles inside the strip.
    public static let stripPadding: CGFloat = 8
    /// The strip's height.
    public static var stripHeight: CGFloat { itemSide + 2 * stripPadding }

    /// How far the first and the last tile are pushed in so that any tile — the first and the last too — can sit in the middle
    /// of a strip `viewport` points wide.
    public static func centeringInset(viewport: CGFloat, itemWidth: CGFloat = itemSide) -> CGFloat {
        max(0, ((viewport - itemWidth) / 2).rounded(.down))
    }

    /// The width of `count` tiles with `inset` at both ends.
    public static func contentWidth(count: Int, inset: CGFloat, itemWidth: CGFloat = itemSide, spacing: CGFloat = itemSpacing) -> CGFloat {
        guard count > 0 else { return 2 * inset }
        return 2 * inset + CGFloat(count) * itemWidth + CGFloat(count - 1) * spacing
    }

    /// The horizontal scroll offset that puts tile `index` in the middle of the strip (clamped to what can be scrolled).
    public static func centeredOffset(
        index: Int, count: Int, viewport: CGFloat, itemWidth: CGFloat = itemSide, spacing: CGFloat = itemSpacing
    ) -> CGFloat {
        let inset = centeringInset(viewport: viewport, itemWidth: itemWidth)
        let content = contentWidth(count: count, inset: inset, itemWidth: itemWidth, spacing: spacing)
        let tileMiddle = inset + CGFloat(index) * (itemWidth + spacing) + itemWidth / 2
        return min(max(0, (tileMiddle - viewport / 2).rounded()), max(0, content - viewport))
    }

    // MARK: the big preview

    /// A picture is never drawn larger than one point per pixel: a 48 × 32 px icon stays small instead of becoming a blur.
    public static let maxPointsPerPixel: CGFloat = 1

    /// The size (points) a picture of `pixels` takes inside `box`: its own proportions, as large as fits. `maxPointsPerPixel`
    /// limits how far a small picture is blown up (`.infinity` for a rendering that is resolution independent: a document page).
    public static func fit(pixels: CGSize, into box: CGSize, maxPointsPerPixel: CGFloat = GalleryLayout.maxPointsPerPixel) -> CGSize {
        guard pixels.width > 0, pixels.height > 0, box.width > 0, box.height > 0 else { return .zero }
        let factor = min(box.width / pixels.width, box.height / pixels.height, maxPointsPerPixel)
        return CGSize(width: (pixels.width * factor).rounded(), height: (pixels.height * factor).rounded())
    }

    /// Pixel sizes are requested in steps, so a window that is dragged a little wider decodes the picture again only when a step
    /// is crossed.
    public static let pixelStep = 256
    /// No decoded preview is larger than this on its longer side (a 4 K × 4 K bitmap is 64 MB).
    public static let maxDecodedPixels = 3072

    /// A picture with more pixels than this is not opened in this process at all: Quick Look draws it in its own. ImageIO makes a
    /// small picture from a big JPEG, HEIC or 8-bit PNG without ever holding the whole bitmap (measured: 12,000 × 12,000 RGB PNG,
    /// 38 MB), but not from every format — a 1-bit 20,000 × 20,000 PNG is decoded whole (measured: 387 MB for one picture), and two
    /// are made at a time. 120 megapixels is above every camera (a 102 MP medium-format photo is still decoded here).
    public static let maxInProcessPixelCount: Double = 120_000_000

    /// May a picture of `natural` pixels be decoded in this process (see `maxInProcessPixelCount`)?
    public static func decodesInProcess(natural: CGSize) -> Bool {
        natural.width * natural.height <= maxInProcessPixelCount
    }

    /// The longer side, in pixels, a picture of `natural` pixels is decoded at to be drawn in `box` points on a screen of
    /// `scale`: just enough for the size it is drawn at, rounded up to a step, never more than the picture has.
    public static func decodePixels(natural: CGSize, box: CGSize, scale: CGFloat) -> Int {
        let naturalLongest = max(natural.width, natural.height)
        guard naturalLongest > 0, box.width > 0, box.height > 0, scale > 0 else { return pixelStep }
        let drawn = fit(pixels: natural, into: CGSize(width: box.width * scale, height: box.height * scale), maxPointsPerPixel: .infinity)
        let needed = max(drawn.width, drawn.height)
        let stepped = Int((needed / CGFloat(pixelStep)).rounded(.up)) * pixelStep
        return min(max(pixelStep, stepped), min(maxDecodedPixels, Int(naturalLongest.rounded(.up))))
    }

    /// The square (points) Quick Look is asked to draw a document in, for a preview area of `box`: the longer side, in steps of 128 pt
    /// so a small resize asks for nothing new, at most 1024 pt.
    public static func thumbnailPoints(box: CGSize) -> CGFloat {
        let longest = max(box.width, box.height)
        guard longest > 0 else { return 256 }
        let stepped = (longest / 128).rounded(.up) * 128
        return min(max(256, stepped), 1024)
    }

    /// The tiles beside `index` worth decoding in the background once the one being looked at is on screen: the one the next →
    /// step lands on first, then the previous one.
    public static func neighbours(of index: Int, count: Int) -> [Int] {
        [index + 1, index - 1].filter { $0 >= 0 && $0 < count }
    }
}

/// Which item the big preview shows.
public enum GalleryFocus {
    /// The preview item of a selection: the one the user last clicked or stepped to (the pane's anchor) while it is still selected,
    /// else the last selected one; `nil` with nothing selected.
    public static func previewItem(selection: [URL], anchor: URL?) -> URL? {
        if let anchor, selection.contains(anchor) { return anchor }
        return selection.last
    }

    /// What to select when the folder is entered with nothing selected (Finder's gallery always has an item selected): the first
    /// one. `nil` when something is selected already — a selected path the listing does not have *yet* counts, the listing is on
    /// its way — or there is nothing to select.
    public static func initialSelection(selection: [URL], entries: [URL]) -> URL? {
        selection.isEmpty ? entries.first : nil
    }

    /// The item to select when the one on show disappeared from the folder (deleted, moved, renamed away): the one that now sits
    /// where it was, or the last one when it was at the end. `nil` when the folder is empty.
    public static func replacement(afterRemovingIndex index: Int, entries: [URL]) -> URL? {
        guard !entries.isEmpty else { return nil }
        return entries[min(max(0, index), entries.count - 1)]
    }
}

/// The line under the preview's name.
public enum GalleryCaption {
    /// "PNG image · 184 KB", "Folder · 12 items" ("Folder" until the count is known), a package says its kind only.
    public static func detail(kind: String, isFolder: Bool, isPackage: Bool, size: Int64?, itemCount: Int?) -> String {
        if isFolder { return [kind, itemCount.map(Formatting.itemCount)].compactMap { $0 }.joined(separator: " · ") }
        if isPackage { return kind }
        return [kind, size.map(Formatting.formatSize)].compactMap { $0 }.joined(separator: " · ")
    }
}
