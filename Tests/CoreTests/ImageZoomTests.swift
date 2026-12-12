import CoreGraphics
import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Image preview — fit, zoom, rotation")
struct ImageZoomTests {
    private let box = CGSize(width: 400, height: 300)

    @Test func fitShrinksBigImagesAndNeverEnlargesSmallOnes() {
        #expect(abs(ImageZoom.fitScale(box: box, natural: CGSize(width: 4032, height: 3024)) - 400.0 / 4032) < 1e-9)
        #expect(abs(ImageZoom.fitScale(box: box, natural: CGSize(width: 800, height: 1200)) - 0.25) < 1e-9)  // limited by height
        #expect(ImageZoom.fitScale(box: box, natural: CGSize(width: 40, height: 30)) == 1)
    }

    @Test func orientationsFiveToEightSwapWidthAndHeight() {
        #expect(ImageZoom.displaySize(width: 4032, height: 3024) == CGSize(width: 4032, height: 3024))
        for orientation in 1...4 { #expect(ImageZoom.displaySize(width: 40, height: 30, orientation: orientation) == CGSize(width: 40, height: 30)) }
        for orientation in 5...8 { #expect(ImageZoom.displaySize(width: 40, height: 30, orientation: orientation) == CGSize(width: 30, height: 40)) }
        #expect(ImageZoom.displaySize(width: 40, height: 30, orientation: 0) == CGSize(width: 40, height: 30))  // junk = upright
        // a wide picture fits a 400×300 box by width, the same picture turned upright by height
        let box = CGSize(width: 400, height: 300)
        #expect(abs(ImageZoom.fitScale(box: box, natural: ImageZoom.displaySize(width: 600, height: 300)) - 400.0 / 600) < 1e-9)
        #expect(ImageZoom.fitScale(box: box, natural: ImageZoom.displaySize(width: 600, height: 300, orientation: 6)) == 0.5)
    }

    @Test func fallsBackToOneBeforeAnythingIsMeasured() {
        #expect(ImageZoom.fitScale(box: .zero, natural: CGSize(width: 40, height: 30)) == 1)
        #expect(ImageZoom.fitScale(box: box, natural: .zero) == 1)
    }

    @Test func zoomMovesToTheNextMultipleOf25FromWhereItIs() {
        #expect(ImageZoom.stepZoom(percent: 100, direction: 1) == 125)
        #expect(ImageZoom.stepZoom(percent: 100, direction: -1) == 75)
        #expect(ImageZoom.stepZoom(percent: 62.4, direction: 1) == 75)  // from a fitted 62 %
        #expect(ImageZoom.stepZoom(percent: 62.4, direction: -1) == 50)
        #expect(ImageZoom.stepZoom(percent: 75, direction: 1) == 100)
    }

    @Test func zoomStaysWithin25And800() {
        #expect(ImageZoom.stepZoom(percent: 25, direction: -1) == 25)
        #expect(ImageZoom.stepZoom(percent: 10, direction: -1) == 25)
        #expect(ImageZoom.stepZoom(percent: 800, direction: 1) == 800)
        #expect(ImageZoom.stepZoom(percent: 790, direction: 1) == 800)
    }

    @Test func aQuarterTurnSwapsWidthAndHeightAndWrapsAround() {
        let size = CGSize(width: 40, height: 30)
        #expect(ImageZoom.rotatedSize(size, rotation: 0) == size)
        #expect(ImageZoom.rotatedSize(size, rotation: 90) == CGSize(width: 30, height: 40))
        #expect(ImageZoom.rotatedSize(size, rotation: 180) == size)
        #expect(ImageZoom.rotatedSize(size, rotation: 270) == CGSize(width: 30, height: 40))
        #expect([0, 90, 180, 270].map(ImageZoom.rotateStep) == [90, 180, 270, 0])
        // a wide picture fits a 400×300 box by width flat, by height once turned (600×300: 0.667 → 0.5)
        let box = CGSize(width: 400, height: 300)
        let wide = CGSize(width: 600, height: 300)
        #expect(ImageZoom.fitScale(box: box, natural: ImageZoom.rotatedSize(wide, rotation: 90)) == 0.5)
    }

    @Test func theToolbarLine() {
        #expect(ImageZoom.status(dimensions: "800 × 600", percent: nil) == "800 × 600 · Fit")
        #expect(ImageZoom.status(dimensions: "800 × 600", percent: 125) == "800 × 600 · 125%")
        #expect(ImageZoom.status(dimensions: nil, percent: nil) == "Fit")
    }

    @Test func labels() {
        #expect(ImageZoom.label(percent: nil) == "Fit")
        #expect(ImageZoom.label(percent: 125) == "125%")
        #expect(ImageZoom.label(percent: 62.4) == "62%")
        #expect(ImageZoom.dimensions(width: 800, height: 600) == "800 × 600")
    }

    @Test func aBigPictureIsDecodedSmallFirstThenInDetailAndAHugeOneNotAtAll() {
        // a screenshot, an icon: once, as it is
        #expect(ImageDecodePlan.sides(width: 800, height: 600) == [800])
        #expect(ImageDecodePlan.sides(width: 1920, height: 1080) == [1920])
        #expect(ImageDecodePlan.sides(width: 1080, height: 2559) == [2559])
        // a camera photo (either way up): the pane's size first, then every pixel
        #expect(ImageDecodePlan.sides(width: 4032, height: 3024) == [1280, 4032])
        #expect(ImageDecodePlan.sides(width: 3024, height: 4032) == [1280, 4032])
        // bigger than the detailed pass holds: the detail is capped (the picture keeps its real size for the zoom)
        #expect(ImageDecodePlan.sides(width: 8064, height: 6048) == [1280, 4096])
        // more than 64 megapixels: Quick Look draws it
        #expect(ImageDecodePlan.sides(width: 9000, height: 9000).isEmpty)
        #expect(ImageDecodePlan.sides(width: 8000, height: 8000) == [1280, 4096])
        // a header that says nothing: one pass
        #expect(ImageDecodePlan.sides(width: 0, height: 0) == [4096])
    }
}
