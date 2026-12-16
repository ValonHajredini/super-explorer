import AppKit
import ImageIO
import QuickLookThumbnailing
import Synchronization
import SuperExplorerCore
import UniformTypeIdentifiers

/// What the image preview's decoder has done (the driver reads it: `features.preview-image`).
nonisolated struct ImageDecodeStats: Sendable {
    var requests = 0
    var decoded = 0
    var cancelled = 0
    var inFlight = 0
    var peakInFlight = 0
}

/// What the image preview needs to know about a file, read off the main thread.
nonisolated enum ImageDecoding {
    /// At most this many pictures are decoded at once, the newest request first (`LIFOGate`): arrowing through a folder of photos
    /// faster than they decode leaves the ones stepped past in the queue — their renderer is released, its task cancelled, and a
    /// cancelled request leaves the queue without decoding. One decode that is already running is finished but not shown.
    static let maxConcurrent = 2
    private static let gate = LIFOGate(limit: maxConcurrent)
    private static let statistics = Mutex(ImageDecodeStats())
    static var stats: ImageDecodeStats { statistics.withLock { $0 } }

    /// e2e only (`SE_E2E=1` + `SE_PREVIEW_DELAY_MS`): every decode waits this long (cancellably) once it has its slot, so a test can
    /// step on faster than pictures decode and watch the stepped-past ones be cancelled.
    private static let e2eDelayMilliseconds: Int = {
        let env = ProcessInfo.processInfo.environment
        guard env["SE_E2E"] == "1" else { return 0 }
        return env["SE_PREVIEW_DELAY_MS"].flatMap { Int($0) }.map { max(0, $0) } ?? 0
    }()

    /// `decode(_:)` for the preview pane: bounded and cancellable. `nil` = the calling task was cancelled (the selection moved on).
    /// `maxSide` = the long side to decode at (`ImageDecodePlan`: a big picture is asked for twice, small first).
    @concurrent
    static func decodeForPreview(_ url: URL, maxSide: Int = maxPixelSize, hdr: Bool = false) async -> Decoded? {
        statistics.withLock { $0.requests += 1 }
        do { try await gate.acquire() } catch {
            statistics.withLock { $0.cancelled += 1 }
            return nil
        }
        statistics.withLock {
            $0.inFlight += 1
            $0.peakInFlight = max($0.peakInFlight, $0.inFlight)
        }
        if e2eDelayMilliseconds > 0 { try? await Task.sleep(for: .milliseconds(e2eDelayMilliseconds)) }
        let result: Decoded? = Task.isCancelled ? nil : await decode(url, maxSide: maxSide, hdr: hdr)
        await gate.release()
        let cancelled = result == nil || Task.isCancelled
        statistics.withLock {
            $0.inFlight -= 1
            if cancelled { $0.cancelled += 1 } else { $0.decoded += 1 }
        }
        return cancelled ? nil : result
    }

    /// Pictures larger than this (pixels on the long side) are decoded smaller: a 20,000-pixel scan does not need 1.6 GB of bitmap
    /// to fill a 300-point pane (4,096 pixels are 64 MB at most, and still hold 400 % of a 1,000-pixel screenshot at full detail;
    /// "Open Full Size" shows every pixel through Quick Look).
    static let maxPixelSize = ImageDecodePlan.fullSide

    /// A picture of more than this many pixels is not decoded here at all: ImageIO reads some formats (a PNG) whole whatever size is
    /// asked for — a 20,000 × 20,000 scan cost 400 MB of this app's memory — so Quick Look draws it, in its own process, as the
    /// gallery view does. The pane then shows that picture (at the real size's proportions) and "Open Full Size" every pixel.
    static let quickLookPixels = ImageDecodePlan.quickLookPixels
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
    static func decode(_ url: URL, maxSide: Int = maxPixelSize, hdr: Bool = false) async -> Decoded {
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
            kCGImageSourceThumbnailMaxPixelSize: min(maxPixelSize, max(maxSide, 1), max(width, height, 1)),
        ]
        // X17's viewer asks for HDR: a photo with a gain map (HEIC / JPEG / AVIF from a phone) keeps its extra range, which the preview
        // pane's SDR bitmap throws away. Anything that cannot be decoded that way is decoded as before.
        if hdr, CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap) != nil {
            var hdrOptions = options
            hdrOptions[kCGImageSourceDecodeRequest] = kCGImageSourceDecodeToHDR
            if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, hdrOptions as CFDictionary) { return .bitmap(image) }
        }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return .failed }
        return .bitmap(image)
    }

    /// Quick Look's picture of the file, made in Quick Look's own process.
    @concurrent
    private static func quickLookPicture(of url: URL) async -> Decoded {
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: quickLookSide, height: quickLookSide), scale: 1, representationTypes: .thumbnail)
        let carried = RequestBox(request)
        // a selection that moves on cancels the request in Quick Look too (its process stops drawing a huge picture nobody waits for)
        return await withTaskCancellationHandler {
            guard let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: carried.request) else {
                return .failed
            }
            return .bitmap(representation.cgImage)
        } onCancel: {
            QLThumbnailGenerator.shared.cancel(carried.request)
        }
    }

    /// The request, carried into the `@Sendable` cancel handler (`QLThumbnailGenerator.cancel(_:)` may be called from any thread).
    private final class RequestBox: @unchecked Sendable {
        let request: QLThumbnailGenerator.Request
        init(_ request: QLThumbnailGenerator.Request) { self.request = request }
    }
}
