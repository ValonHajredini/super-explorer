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

    /// How often each path's own icon was declared stale (`invalidate`), part of its cache key: of every path whose icon was rendered. (Not of
    /// others: thousands of files that were copied into the folder pushed the icons of all its folders out, X28.)
    private var generations: [String: Int] = [:]

    /// The icon for `entry` for a tile `points` wide on a screen of `scale`: folders, packages and links by their own path (they
    /// may carry a custom icon), everything else by its content type.
    ///
    /// **A path's icon can change** — a custom icon is pasted in Get Info, an app is updated. Both change the item's modification
    /// time (a custom folder icon is an `Icon\r` file inside it), so the stamp is part of the key: the next listing that carries the
    /// new stamp draws the new icon. Something that learns of a change before a listing does (the icon view's child-folder watcher)
    /// calls `invalidate(path:)`. Path icons are asked from `NSWorkspace` directly, not through `IconProvider`, which keeps what it
    /// read per path for the life of the app.
    func icon(for entry: FileEntry, points: CGFloat, scale: CGFloat) -> NSImage {
        // a real folder: Quick Look's icon — Finder's paper sheet and colour — as soon as it has arrived (X16); `NSWorkspace`'s plain
        // folder is drawn (and cached below) until then, and the views repaint when `FolderIcons.didChange`
        if let folder = FolderIcons.shared.icon(for: entry, points: points, scale: scale) { return folder }
        let pixels = Int((points * scale).rounded())
        let byPath = entry.hasPathIcon  // folders, packages and links (aliases carry the arrow badge — C1)
        let identity: String
        if byPath {
            let path = entry.url.path
            identity = "path|\(path)|\(entry.modified?.timeIntervalSince1970 ?? 0)|\(generations[path] ?? 0)"
        } else {
            identity = "type|\(entry.contentTypeIdentifier ?? "ext:\(entry.ext)")"
        }
        let key = "\(identity)|\(pixels)" as NSString
        if let known = cache.object(forKey: key) { return known }
        let source = byPath ? NSWorkspace.shared.icon(forFile: entry.url.path) : AppServices.shared.icons.icon(for: entry, size: points)
        let baked = Self.bake(source, points: points, pixels: pixels)
        if byPath {
            if generations.count > 20_000 { generations.removeAll(keepingCapacity: true); cache.removeAllObjects() }
            generations[entry.url.path, default: 0] += 0
        }
        cache.setObject(baked, forKey: key, cost: pixels * pixels * 4)
        bakes += 1
        return baked
    }

    /// The icon of the item at `path` may have changed: the next ask reads it again.
    func invalidate(path: String) {
        if let known = generations[path] { generations[path] = known + 1 }
    }

    /// How many icons were rendered (tests: a changed icon is rendered again, an unchanged one is not).
    private(set) var bakes = 0

    /// Render `source` into a bitmap of `pixels` × `pixels` and present it at `points` × `points`.
    private static func bake(_ source: NSImage, points: CGFloat, pixels: Int) -> NSImage {
        var rect = NSRect(x: 0, y: 0, width: pixels, height: pixels)
        guard let cg = source.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return source }
        return NSImage(cgImage: cg, size: NSSize(width: points, height: points))
    }
}
