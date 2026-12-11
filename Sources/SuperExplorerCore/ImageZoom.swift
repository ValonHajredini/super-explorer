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
