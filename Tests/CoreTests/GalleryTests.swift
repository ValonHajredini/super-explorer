import CoreGraphics
import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("V3 · Gallery view rules")
struct GalleryTests {
    // MARK: the strip

    @Test("the tile is the 64 pt icon bucket plus the ring's room, and the strip holds one row of tiles")
    func tileMetrics() {
        #expect(GalleryLayout.thumbnailSide == 64)
        #expect(ThumbnailSizing.bucket(forPoints: GalleryLayout.thumbnailSide) == 64, "the strip asks for a bucket the icon view fills too")
        #expect(GalleryLayout.itemSide == 74)
        #expect(GalleryLayout.stripHeight == 90)
    }

    @Test("the first and the last tile can be centred: the inset is half of what the strip holds beside one tile")
    func centeringInset() {
        #expect(GalleryLayout.centeringInset(viewport: 800) == 363)
        #expect(GalleryLayout.centeringInset(viewport: 74) == 0)
        #expect(GalleryLayout.centeringInset(viewport: 40) == 0, "a strip narrower than a tile needs no inset")
        let inset = GalleryLayout.centeringInset(viewport: 800)
        #expect(GalleryLayout.contentWidth(count: 0, inset: inset) == 2 * inset)
        #expect(GalleryLayout.contentWidth(count: 1, inset: inset) == 2 * inset + 74)
        #expect(GalleryLayout.contentWidth(count: 3, inset: inset) == 2 * inset + 3 * 74 + 2 * 4)
    }

    @Test("the offset that centres a tile, clamped to what can be scrolled")
    func centeredOffset() {
        let viewport: CGFloat = 800
        let count = 100
        // the first tile sits in the middle with the offset 0, the second needs one step (74 + 4) more
        #expect(GalleryLayout.centeredOffset(index: 0, count: count, viewport: viewport) == 0)
        #expect(GalleryLayout.centeredOffset(index: 1, count: count, viewport: viewport) == 78)
        #expect(GalleryLayout.centeredOffset(index: 10, count: count, viewport: viewport) == 780)
        // the last tile is centred by the largest offset there is
        let inset = GalleryLayout.centeringInset(viewport: viewport)
        let content = GalleryLayout.contentWidth(count: count, inset: inset)
        #expect(GalleryLayout.centeredOffset(index: count - 1, count: count, viewport: viewport) == content - viewport)
        // a few tiles in a wide strip: nothing to scroll
        #expect(GalleryLayout.centeredOffset(index: 2, count: 3, viewport: 2000) == GalleryLayout.centeredOffset(index: 2, count: 3, viewport: 2000))
        // the centred tile's middle is the strip's middle
        let offset = GalleryLayout.centeredOffset(index: 40, count: count, viewport: viewport)
        let middle = inset + 40 * 78 + 37 - offset
        #expect(abs(middle - viewport / 2) <= 1)
        // out-of-range indexes do not scroll beyond the content
        #expect(GalleryLayout.centeredOffset(index: 5000, count: count, viewport: viewport) == content - viewport)
        #expect(GalleryLayout.centeredOffset(index: -5, count: count, viewport: viewport) == 0)
    }

    // MARK: the big preview

    @Test("a picture keeps its proportions and is never blown up past one point per pixel")
    func fit() {
        let box = CGSize(width: 900, height: 500)
        // a landscape photo bigger than the box is scaled down to its height
        #expect(GalleryLayout.fit(pixels: CGSize(width: 4000, height: 3000), into: box) == CGSize(width: 667, height: 500))
        // a portrait photo is limited by the height too
        #expect(GalleryLayout.fit(pixels: CGSize(width: 3000, height: 4000), into: box) == CGSize(width: 375, height: 500))
        // a wide panorama by the width
        #expect(GalleryLayout.fit(pixels: CGSize(width: 6000, height: 1000), into: box) == CGSize(width: 900, height: 150))
        // a small picture stays as small as it is
        #expect(GalleryLayout.fit(pixels: CGSize(width: 160, height: 100), into: box) == CGSize(width: 160, height: 100))
        // a resolution-independent rendering fills the box
        #expect(GalleryLayout.fit(pixels: CGSize(width: 160, height: 100), into: box, maxPointsPerPixel: .infinity) == CGSize(width: 800, height: 500))
        // nothing sensible to draw
        #expect(GalleryLayout.fit(pixels: .zero, into: box) == .zero)
        #expect(GalleryLayout.fit(pixels: CGSize(width: 10, height: 10), into: .zero) == .zero)
    }

    @Test("a picture is decoded at the size it is drawn at, in steps, never beyond its own pixels or the ceiling")
    func decodePixels() {
        let box = CGSize(width: 900, height: 500)
        // 4000 × 3000 drawn 667 × 500 pt on a 2× screen = 1333 × 1000 px → 1536 (the next step)
        #expect(GalleryLayout.decodePixels(natural: CGSize(width: 4000, height: 3000), box: box, scale: 2) == 1536)
        // on a 1× screen: 667 px → 768
        #expect(GalleryLayout.decodePixels(natural: CGSize(width: 4000, height: 3000), box: box, scale: 1) == 768)
        // a small picture is never decoded larger than it is
        #expect(GalleryLayout.decodePixels(natural: CGSize(width: 320, height: 200), box: box, scale: 2) == 320)
        // an enormous area is capped
        #expect(GalleryLayout.decodePixels(natural: CGSize(width: 12000, height: 8000), box: CGSize(width: 6000, height: 4000), scale: 2) == GalleryLayout.maxDecodedPixels)
        // a slightly different window asks for the same size (nothing is decoded again for it)
        let a = GalleryLayout.decodePixels(natural: CGSize(width: 4000, height: 3000), box: CGSize(width: 900, height: 500), scale: 2)
        let b = GalleryLayout.decodePixels(natural: CGSize(width: 4000, height: 3000), box: CGSize(width: 904, height: 507), scale: 2)
        #expect(a == b)
        // never below one step for a picture that has the pixels
        #expect(GalleryLayout.decodePixels(natural: CGSize(width: 4000, height: 3000), box: CGSize(width: 40, height: 30), scale: 1) == 256)
        // degenerate input
        #expect(GalleryLayout.decodePixels(natural: .zero, box: box, scale: 2) == 256)
    }

    @Test("an enormous picture is not decoded in this process: above 120 megapixels Quick Look draws it")
    func enormousPicturesGoToQuickLook() {
        // every camera, a 102 MP medium-format photo included
        #expect(GalleryLayout.decodesInProcess(natural: CGSize(width: 6000, height: 4000)))
        #expect(GalleryLayout.decodesInProcess(natural: CGSize(width: 11648, height: 8736)))
        // a 20,000 × 20,000 scan (400 MP: 1.6 GB as a bitmap), whichever way it lies
        #expect(!GalleryLayout.decodesInProcess(natural: CGSize(width: 20000, height: 20000)))
        #expect(!GalleryLayout.decodesInProcess(natural: CGSize(width: 2000, height: 80000)))
    }

    @Test("Quick Look is asked for a document in steps of 128 pt, between 256 and 1024")
    func thumbnailPoints() {
        #expect(GalleryLayout.thumbnailPoints(box: CGSize(width: 700, height: 500)) == 768)
        #expect(GalleryLayout.thumbnailPoints(box: CGSize(width: 900, height: 500)) == 1024)
        #expect(GalleryLayout.thumbnailPoints(box: CGSize(width: 100, height: 100)) == 256)
        #expect(GalleryLayout.thumbnailPoints(box: CGSize(width: 3000, height: 2000)) == 1024)
        #expect(GalleryLayout.thumbnailPoints(box: .zero) == 256)
        #expect(GalleryLayout.thumbnailPoints(box: CGSize(width: 900, height: 500)) == GalleryLayout.thumbnailPoints(box: CGSize(width: 910, height: 480)))
    }

    @Test("the tiles worth decoding in the background: the next one first, then the previous one, never one that is not there")
    func neighbours() {
        #expect(GalleryLayout.neighbours(of: 5, count: 10) == [6, 4])
        #expect(GalleryLayout.neighbours(of: 0, count: 10) == [1])
        #expect(GalleryLayout.neighbours(of: 9, count: 10) == [8])
        #expect(GalleryLayout.neighbours(of: 0, count: 1) == [])
        #expect(GalleryLayout.neighbours(of: 0, count: 0) == [])
    }

    // MARK: which item is on show

    @Test("the preview shows the item last clicked while it is still selected, else the last selected one")
    func previewItem() {
        let a = URL(fileURLWithPath: "/x/a"), b = URL(fileURLWithPath: "/x/b"), c = URL(fileURLWithPath: "/x/c"), d = URL(fileURLWithPath: "/x/d")
        #expect(GalleryFocus.previewItem(selection: [], anchor: nil) == nil)
        #expect(GalleryFocus.previewItem(selection: [a], anchor: a) == a)
        #expect(GalleryFocus.previewItem(selection: [a, b, c], anchor: b) == b, "the one last clicked, not the last in order")
        #expect(GalleryFocus.previewItem(selection: [a, b, c], anchor: nil) == c)
        #expect(GalleryFocus.previewItem(selection: [a, b, c], anchor: d) == c, "an anchor that is not selected any more is ignored")
        #expect(GalleryFocus.previewItem(selection: [], anchor: a) == nil)
    }

    @Test("an empty selection becomes the first item once; a selection that is on its way is left alone")
    func initialSelection() {
        let a = URL(fileURLWithPath: "/x/a"), b = URL(fileURLWithPath: "/x/b")
        #expect(GalleryFocus.initialSelection(selection: [], entries: [a, b]) == a)
        #expect(GalleryFocus.initialSelection(selection: [], entries: []) == nil)
        #expect(GalleryFocus.initialSelection(selection: [b], entries: [a, b]) == nil)
        #expect(GalleryFocus.initialSelection(selection: [URL(fileURLWithPath: "/x/new")], entries: [a, b]) == nil, "not listed yet: the listing decides")
    }

    @Test("when the item on show goes, the one that took its place is selected")
    func replacement() {
        let urls = ["a", "b", "c"].map { URL(fileURLWithPath: "/x/\($0)") }
        #expect(GalleryFocus.replacement(afterRemovingIndex: 1, entries: urls) == urls[1])
        #expect(GalleryFocus.replacement(afterRemovingIndex: 3, entries: urls) == urls[2], "the last one when it was at the end")
        #expect(GalleryFocus.replacement(afterRemovingIndex: 0, entries: []) == nil)
        #expect(GalleryFocus.replacement(afterRemovingIndex: -1, entries: urls) == urls[0])
    }

    // MARK: the caption

    @Test("the line under the name: kind and size for a file, kind and item count for a folder, the kind alone for a package")
    func caption() {
        #expect(GalleryCaption.detail(kind: "PNG image", isFolder: false, isPackage: false, size: 19, itemCount: nil) == "PNG image · 19 bytes")
        #expect(GalleryCaption.detail(kind: "Folder", isFolder: true, isPackage: false, size: nil, itemCount: 12) == "Folder · 12 items")
        #expect(GalleryCaption.detail(kind: "Folder", isFolder: true, isPackage: false, size: nil, itemCount: 1) == "Folder · 1 item")
        #expect(GalleryCaption.detail(kind: "Folder", isFolder: true, isPackage: false, size: nil, itemCount: nil) == "Folder", "until the count arrives")
        #expect(GalleryCaption.detail(kind: "Application", isFolder: false, isPackage: true, size: nil, itemCount: nil) == "Application")
        #expect(GalleryCaption.detail(kind: "Plain text", isFolder: false, isPackage: false, size: nil, itemCount: nil) == "Plain text")
        #expect(GalleryCaption.detail(kind: "Plain text", isFolder: false, isPackage: false, size: 0, itemCount: nil) == "Plain text · Zero bytes")
    }
}
