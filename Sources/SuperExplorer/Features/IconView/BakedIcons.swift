import AppKit
import SuperExplorerCore

/// The system's file icons as plain bitmaps. `NSWorkspace` icons are lazy `NSISIconImageRep`s: every `NSImageView` that gets one
/// goes through IconServices again — a placeholder, a locale lookup, a render — which costs more than the rest of a tile put
/// together while a big folder scrolls (measured: half of the main thread's time at 100 tiles a second). Rendered ONCE at the size
/// a tile needs and kept as a `CGImage`-backed image, putting an icon into a tile is a pointer assignment.
final class BakedIcons {
    static let shared = BakedIcons()

    private let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    /// The icon for `entry` for a tile `points` wide on a screen of `scale`: folders, packages and links by their own path (they
    /// may carry a custom icon), everything else by its content type.
    func icon(for entry: FileEntry, points: CGFloat, scale: CGFloat) -> NSImage {
        let pixels = Int((points * scale).rounded())
        let identity: String
        if entry.isDirectory || entry.isPackage || entry.isSymlink {
            identity = "path|\(entry.url.path)"
        } else {
            identity = "type|\(entry.contentTypeIdentifier ?? "ext:\(entry.ext)")"
        }
        let key = "\(identity)|\(pixels)" as NSString
        if let known = cache.object(forKey: key) { return known }
        let baked = Self.bake(AppServices.shared.icons.icon(for: entry, size: points), points: points, pixels: pixels)
        cache.setObject(baked, forKey: key, cost: pixels * pixels * 4)
        return baked
    }

    /// Render `source` into a bitmap of `pixels` × `pixels` and present it at `points` × `points`.
    private static func bake(_ source: NSImage, points: CGFloat, pixels: Int) -> NSImage {
        var rect = NSRect(x: 0, y: 0, width: pixels, height: pixels)
        guard let cg = source.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return source }
        return NSImage(cgImage: cg, size: NSSize(width: points, height: points))
    }
}
