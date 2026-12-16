import AppKit
import SuperExplorerCore

/// `features.folderIcons` for the test driver: every folder icon the views show right now (path, where the picture came from, whether
/// it has the paper sheet, the colour of its front flap) and the service's counters.
@MainActor
enum FolderIconsTestState {
    static func snapshot() -> [String: Any] {
        let icons = FolderIcons.shared
        var seen = Set<String>()
        var shown: [[String: Any]] = []
        for surface in FolderIconSurfaces.shared.surfaces {
            for (path, image) in surface.shownFolderIcons where seen.insert("\(path)@\(surface.folderIconPoints)").inserted {
                var row: [String: Any] = ["path": path, "points": Double(surface.folderIconPoints), "source": image == nil ? "none" : "fallback", "sheet": false, "tint": [Int]()]
                if let image, let sample = FolderIconSample(image) {
                    // the picture the view holds IS Quick Look's when it is the very image the service handed out
                    if let cached = icons.cachedImage(forPath: path, points: surface.folderIconPoints), cached.image === image { row["source"] = "quicklook" }
                    row["sheet"] = sample.hasSheet
                    row["sheetScore"] = sample.sheetScore
                    row["tint"] = sample.tint
                }
                shown.append(row)
            }
        }
        // the tab strip's icons (16 pt): the folders the tabs of the key window show
        var tabs: [[String: Any]] = []
        for window in NSApp.windows {
            guard let strip = (window.windowController as? BrowserWindowController)?.tabStrip, window.isKeyWindow || tabs.isEmpty else { continue }
            tabs = strip.items.map { item in
                let (path, image) = item.shownFolderIcon
                var row: [String: Any] = ["path": path, "source": "fallback", "sheet": false]
                if let image, let sample = FolderIconSample(image) {
                    if let cached = icons.cachedImage(forPath: path, points: 16), cached.image === image { row["source"] = "quicklook" }
                    row["sheet"] = sample.hasSheet
                }
                return row
            }
        }
        return [
            "tabIcons": tabs,
            "icons": shown.sorted { ($0["path"] as? String ?? "") < ($1["path"] as? String ?? "") },
            "requests": icons.requests, "cacheHits": icons.cacheHits, "invalidations": icons.invalidations,
            "arrivals": icons.arrivals, "failures": icons.failures, "cached": icons.cachedCount,
            "watchers": FolderIconSurfaces.shared.watchedFolders, "watchersStarted": FolderIconSurfaces.shared.watchersStarted,
            "repaints": FolderIconSurfaces.shared.repaints,
            "surfaces": FolderIconSurfaces.shared.surfaces.count,
            "menu": FolderColorMenu.lastMenu, "holdsPrivacyGuarded": icons.holdsPrivacyGuarded,
        ]
    }
}

/// What a baked folder icon looks like, read from its pixels: the paper sheet is the white band between the back flap and the front
/// flap, about a quarter of the way down at the horizontal centre; the folder's colour is the front flap's, lower down.
struct FolderIconSample {
    let tint: [Int]
    let sheetScore: Int
    var hasSheet: Bool { sheetScore >= Self.sheetThreshold }

    /// The brightest of the darkest channel over the paper band: white paper (255) over a coloured flap (a channel is always low).
    static let sheetThreshold = 200

    init?(_ image: NSImage) {
        var rect = CGRect(origin: .zero, size: image.size)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil), cg.width >= 8, cg.height >= 8 else { return nil }
        // read the pixels in a known format
        let width = cg.width, height = cg.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let ok = data.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }
        func pixel(_ x: Int, _ yFromTop: Int) -> (Int, Int, Int) {
            let y = min(max(yFromTop, 0), height - 1)
            let i = (y * width + min(max(x, 0), width - 1)) * 4
            return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
        }
        let cx = width / 2
        let upper = Int(Double(height) * 0.30)
        var score = 0
        // the band where the sheet's top edge lies (25 % down in Finder's artwork), a few columns around the centre
        for y in max(0, Int(Double(height) * 0.18))...min(height - 1, upper) {
            for dx in -2...2 {
                let (r, g, b) = pixel(cx + dx, y)
                score = max(score, min(r, g, b))
            }
        }
        sheetScore = score
        let (r, g, b) = pixel(cx, Int(Double(height) * 0.72))
        tint = [r, g, b]
    }
}
