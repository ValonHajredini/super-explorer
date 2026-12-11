import AppKit
import ImageIO
import SuperExplorerCore
import UniformTypeIdentifiers

/// What the image preview needs to know about a file, read off the main thread.
nonisolated enum ImageDecoding {
    /// Pictures larger than this (pixels on the long side) are decoded smaller: a 12,000-pixel panorama does not need 576 MB of
    /// bitmap to fill a 300-point pane, and 8,192 still holds 800 % of a 1,000-pixel screenshot.
    static let maxPixelSize = 8192

    enum Decoded: @unchecked Sendable {
        /// A bitmap, EXIF orientation applied, in pixels.
        case bitmap(CGImage)
        /// What ImageIO cannot draw but AppKit can (SVG, animated GIF): the file's bytes, turned into an `NSImage` on the main actor.
        case data(Data)
        case failed
    }

    /// The picture's pixel size as shown (orientation applied), from the file's header only — no decoding.
    @concurrent
    static func displaySize(of url: URL) async -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
            CGImageSourceGetCount(source) > 0,
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, width > 0, height > 0
        else { return await vectorSize(of: url) }
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return ImageZoom.displaySize(width: width, height: height, orientation: orientation)
    }

    /// An SVG has no pixel size of its own; AppKit reports the size its root element names.
    @concurrent
    private static func vectorSize(of url: URL) async -> CGSize? {
        guard url.pathExtension.lowercased() == "svg", let data = try? Data(contentsOf: url) else { return nil }
        return await MainActor.run {
            guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
            return image.size
        }
    }

    @concurrent
    static func decode(_ url: URL) async -> Decoded {
        let type = UTType(filenameExtension: url.pathExtension.lowercased())
        // SVG and animated GIFs go through AppKit, which draws one and animates the other
        if type?.conforms(to: .svg) == true { return (try? Data(contentsOf: url)).map(Decoded.data) ?? .failed }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else { return .failed }
        if CGImageSourceGetCount(source) > 1, type?.conforms(to: .gif) == true {
            return (try? Data(contentsOf: url)).map(Decoded.data) ?? .failed
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,  // EXIF orientation
            kCGImageSourceShouldCacheImmediately: true,  // decode here, not on the main thread at first draw
            kCGImageSourceThumbnailMaxPixelSize: min(maxPixelSize, max(width, height, 1)),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return .failed }
        return .bitmap(image)
    }
}
