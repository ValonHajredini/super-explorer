import AppKit
import ImageIO
import QuickLookThumbnailing
import SuperExplorerCore
import UniformTypeIdentifiers

/// What the image preview needs to know about a file, read off the main thread.
nonisolated enum ImageDecoding {
    /// Pictures larger than this (pixels on the long side) are decoded smaller: a 20,000-pixel scan does not need 1.6 GB of bitmap
    /// to fill a 300-point pane (4,096 pixels are 64 MB at most, and still hold 400 % of a 1,000-pixel screenshot at full detail;
    /// "Open Full Size" shows every pixel through Quick Look).
    static let maxPixelSize = 4096

    /// A picture of more than this many pixels is not decoded here at all: ImageIO reads some formats (a PNG) whole whatever size is
    /// asked for — a 20,000 × 20,000 scan cost 400 MB of this app's memory — so Quick Look draws it, in its own process, as the
    /// gallery view does. The pane then shows that picture (at the real size's proportions) and "Open Full Size" every pixel.
    static let quickLookPixels = 64_000_000
    /// The long side of the picture Quick Look makes for such a file.
    static let quickLookSide: CGFloat = 2048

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
        if width * height > quickLookPixels { return await quickLookPicture(of: url) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,  // EXIF orientation
            kCGImageSourceShouldCacheImmediately: true,  // decode here, not on the main thread at first draw
            kCGImageSourceThumbnailMaxPixelSize: min(maxPixelSize, max(width, height, 1)),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return .failed }
        return .bitmap(image)
    }

    /// Quick Look's picture of the file, made in Quick Look's own process.
    @concurrent
    private static func quickLookPicture(of url: URL) async -> Decoded {
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: quickLookSide, height: quickLookSide), scale: 1, representationTypes: .thumbnail)
        guard let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else { return .failed }
        return .bitmap(representation.cgImage)
    }
}
