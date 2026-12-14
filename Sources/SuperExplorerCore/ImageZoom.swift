import CoreGraphics
import Foundation

/// The maths of the image preview (Hap's `imageView.ts`): fit and zoom steps. Scales are 1 = 100 % (one image pixel
/// per point); the view layer maps them onto `NSScrollView.magnification`.
public enum ImageZoom {
    public static let step: Double = 25
    public static let minPercent: Double = 25
    public static let maxPercent: Double = 800
    /// Drawn with crisp pixels from this magnification on (pixel art stays pixel art).
    public static let crispFrom: Double = 2

    /// The size an image is shown at: EXIF orientations 5 … 8 are turned by a quarter, which swaps width and height.
    public static func displaySize(width: Int, height: Int, orientation: Int = 1) -> CGSize {
        (5...8).contains(orientation) ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// The size once turned clockwise by `rotation` degrees (a multiple of 90): a quarter turn swaps width and height.
    public static func rotatedSize(_ size: CGSize, rotation: Int) -> CGSize {
        abs(rotation) % 180 == 90 ? CGSize(width: size.height, height: size.width) : size
    }

    /// A quarter turn clockwise: 0 → 90 → 180 → 270 → 0.
    public static func rotateStep(_ rotation: Int) -> Int { (rotation + 90) % 360 }

    /// The scale that fits the image inside `box`. Never above 1: Fit shrinks a big image but does not blow a small one up.
    public static func fitScale(box: CGSize, natural: CGSize) -> Double {
        guard natural.width > 0, natural.height > 0, box.width > 0, box.height > 0 else { return 1 }
        return min(1, Double(box.width / natural.width), Double(box.height / natural.height))
    }

    /// The next zoom percentage: the next multiple of 25 above (`direction` 1) or below (-1) `percent`, within 25 … 800.
    public static func stepZoom(percent: Double, direction: Int) -> Double {
        let steps = percent / step
        let next = direction > 0 ? (floor(steps + 1e-9) + 1) * step : (ceil(steps - 1e-9) - 1) * step
        return min(maxPercent, max(minPercent, next))
    }

    /// "Fit" while fitted, else "125%".
    public static func label(percent: Double?) -> String {
        percent.map { "\(Int($0.rounded()))%" } ?? String(localized: "Fit")
    }

    /// "800 × 600".
    public static func dimensions(width: Int, height: Int) -> String { "\(width) × \(height)" }

    /// The image toolbar's line: "800 × 600 · Fit" / "800 × 600 · 125%" (just the zoom while the size is not known yet).
    public static func status(dimensions: String?, percent: Double?) -> String {
        guard let dimensions else { return label(percent: percent) }
        return "\(dimensions) · \(label(percent: percent))"
    }
}

/// In which passes the preview pane decodes a picture. A camera photo is drawn twice: first small — enough for the pane at Fit,
/// and two to three times as quick (measured: 12 megapixels 31 ms instead of 63, 48 megapixels 76 ms instead of 255) — so arrowing
/// through photos shows each one at once and a picture stepped past costs little; then at full detail for zooming, unless the
/// selection has moved on meanwhile.
public enum ImageDecodePlan {
    /// The long side of the first pass: a 640-point pane (the widest) on a 2x display.
    public static let quickSide = 1280
    /// The long side of the detailed pass (64 MB of bitmap at most; a bigger picture keeps its real size for the zoom).
    public static let fullSide = 4096
    /// A picture of more pixels than this is not decoded in the app at all: Quick Look draws it in its own process.
    public static let quickLookPixels = 64_000_000
    /// The detailed pass starts once the picture has been on screen this long (milliseconds): stepping through photos one by one,
    /// at any pace faster than this, never pays for the detail of a picture that is only passed.
    public static let detailDelayMilliseconds = 150

    /// The long sides to decode at, in order. Empty = Quick Look draws it. A picture that is not at least twice the quick pass
    /// (a screenshot, an icon) is decoded once, as it is; so is one whose size the header does not say.
    public static func sides(width: Int, height: Int, quickSide: Int = quickSide) -> [Int] {
        guard width > 0, height > 0 else { return [fullSide] }
        if width * height > quickLookPixels { return [] }
        let long = max(width, height)
        if long < quickSide * 2 { return [long] }
        return [quickSide, min(long, fullSide)]
    }

    /// The first pass of the picture viewer (X17): the window is as big as the screen allows, so the quick pass is bigger than the
    /// preview pane's — a picture under 4,096 pixels is decoded once, at its own size.
    public static let viewerQuickSide = 2048
}
