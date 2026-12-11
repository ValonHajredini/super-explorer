import AppKit
import ImageIO
import QuickLookThumbnailing
import Synchronization
import SuperExplorerCore
import UniformTypeIdentifiers

/// One picture for the big preview.
nonisolated struct GalleryPicture: Sendable {
    let cgImage: CGImage
    /// The picture's own size in pixels: the file's (a photo decoded at less than that to save memory still reports what it has),
    /// or the rendering's (a document page Quick Look drew for the size on show).
    let naturalPixels: CGSize
    /// A rendering that may be drawn at any size (Quick Look made it for the size on show), as opposed to the file's own pixels,
    /// which are never blown up past one point per pixel (`GalleryLayout.maxPointsPerPixel`).
    let isScalable: Bool
    /// Pixels per point the picture was made for.
    let scale: CGFloat

    var cost: Int { cgImage.width * cgImage.height * 4 }
    /// What it was made from: "decoded" (ImageIO, the file's own pixels) or "quicklook".
    var origin: String { isScalable ? "quicklook" : "decoded" }
}

/// What the loader has done (the test driver reads it).
nonisolated struct GalleryLoaderStats: Sendable {
    var requests = 0
    var cacheHits = 0
    var decoded = 0
    var quickLook = 0
    var noPicture = 0
    var cancelled = 0
    var inFlight = 0
    var peakInFlight = 0
}

/// The big pictures of the gallery view, made off the main thread and cancellable.
///
/// - **Images** are decoded by ImageIO at the size they are drawn at (`CGImageSourceCreateThumbnailAtIndex`, honouring the EXIF
///   orientation), never at their own size: a 24-megapixel photo costs a few MB, not 96. `GalleryLayout.decodePixels` says how
///   many pixels. A picture of more than 120 megapixels is left to Quick Look (its own process): ImageIO decodes some formats whole.
/// - **Everything else** — a PDF's first page, a video frame, a document — is a Quick Look thumbnail at the preview size
///   (`QLThumbnailGenerator`; `ThumbnailService` stops at 256 pt, which is a tile, not a preview). A file Quick Look has nothing
///   for gets `nil`: the view draws its big icon.
/// - **Bounded**: two requests at a time, the newest first (`LIFOGate`, the same rule as the thumbnails: the item on screen now
///   asked after the ones the user stepped past), and an `NSCache` of at most `cacheByteLimit` bytes of decoded pixels — a handful
///   of pictures, whatever the folder holds.
/// - **Cancellable**: cancel the awaiting `Task` (the user stepped on) and a queued request leaves the queue; a running Quick Look
///   request is cancelled in Quick Look; an ImageIO decode (a few milliseconds) is finished but its result is not used.
nonisolated final class GalleryPreviewLoader: Sendable {
    static let shared = GalleryPreviewLoader()

    static let maxConcurrent = 2
    static let cacheByteLimit = 96 * 1024 * 1024

    private final class Entry: NSObject {
        /// `nil` = there is no picture for this file (draw its icon).
        let picture: GalleryPicture?
        init(_ picture: GalleryPicture?) { self.picture = picture }
    }

    private final class CacheBox: @unchecked Sendable {
        let cache = NSCache<NSString, Entry>()
    }

    private let box: CacheBox
    private let gate = LIFOGate(limit: GalleryPreviewLoader.maxConcurrent)
    private let statistics = Mutex(GalleryLoaderStats())

    init() {
        box = CacheBox()
        box.cache.totalCostLimit = Self.cacheByteLimit
    }

    var stats: GalleryLoaderStats { statistics.withLock { $0 } }
    func resetStats() { statistics.withLock { $0 = GalleryLoaderStats() } }
    func removeAll() { box.cache.removeAllObjects() }

    // MARK: asking

    /// The key of the picture for `entry` drawn in `previewBox` points on a screen of `scale`: the file as it is now (path, change
    /// time, size) and the size of the area, in steps (a window dragged a little wider asks for nothing new).
    static func key(for entry: FileEntry, box previewBox: CGSize, scale: CGFloat) -> String {
        let step = CGFloat(GalleryLayout.pixelStep)
        let w = Int((previewBox.width * scale / step).rounded(.up)), h = Int((previewBox.height * scale / step).rounded(.up))
        return "\(w)x\(h)|\(entry.modified?.timeIntervalSince1970 ?? 0)|\(entry.size ?? -1)|\(entry.url.path)"
    }

    /// What is cached for this file and area, without any work.
    func cached(for entry: FileEntry, box previewBox: CGSize, scale: CGFloat) -> GalleryPicture? {
        box.cache.object(forKey: Self.key(for: entry, box: previewBox, scale: scale) as NSString)?.picture
    }

    /// `true` when the loader knows the file has no picture to show (its icon is drawn).
    func isKnownWithout(_ entry: FileEntry, box previewBox: CGSize, scale: CGFloat) -> Bool {
        guard let hit = box.cache.object(forKey: Self.key(for: entry, box: previewBox, scale: scale) as NSString) else { return false }
        return hit.picture == nil
    }

    /// The picture for `entry` to be drawn in `previewBox` points. `nil`: the file has none (draw its icon) — or the task was
    /// cancelled (nothing wrong is cached for a cancel).
    @concurrent
    func picture(for entry: FileEntry, box previewBox: CGSize, scale: CGFloat) async -> GalleryPicture? {
        guard ThumbnailPolicy.wantsThumbnail(entry), previewBox.width > 0, previewBox.height > 0 else { return nil }
        statistics.withLock { $0.requests += 1 }
        let key = Self.key(for: entry, box: previewBox, scale: scale) as NSString
        if let hit = box.cache.object(forKey: key) {
            statistics.withLock { $0.cacheHits += 1 }
            return hit.picture
        }
        do { try await gate.acquire() } catch {
            statistics.withLock { $0.cancelled += 1 }
            return nil
        }
        // filled while this request waited (a prefetch and a step to the same file)
        if let hit = box.cache.object(forKey: key) {
            await gate.release()
            statistics.withLock { $0.cacheHits += 1 }
            return hit.picture
        }
        statistics.withLock {
            $0.inFlight += 1
            $0.peakInFlight = max($0.peakInFlight, $0.inFlight)
        }
        let outcome = await Self.make(entry: entry, box: previewBox, scale: scale)
        statistics.withLock { $0.inFlight -= 1 }
        await gate.release()
        switch outcome {
        case .picture(let made):
            box.cache.setObject(Entry(made), forKey: key, cost: made.cost)
            statistics.withLock { if made.isScalable { $0.quickLook += 1 } else { $0.decoded += 1 } }
            return made
        case .none:
            box.cache.setObject(Entry(nil), forKey: key, cost: 64)
            statistics.withLock { $0.noPicture += 1 }
            return nil
        case .cancelled:
            statistics.withLock { $0.cancelled += 1 }
            return nil
        }
    }

    // MARK: making

    private enum Outcome {
        case picture(GalleryPicture)
        case none
        case cancelled
    }

    /// e2e only (`SE_E2E=1` + `SE_GALLERY_DELAY_MS`): every request waits this long before it starts, so a test can step on while
    /// requests are still queued and watch them leave the queue.
    private static let e2eDelayMilliseconds: Int = {
        let env = ProcessInfo.processInfo.environment
        guard env["SE_E2E"] == "1" else { return 0 }
        return env["SE_GALLERY_DELAY_MS"].flatMap { Int($0) }.map { max(0, $0) } ?? 0
    }()

    private static func make(entry: FileEntry, box previewBox: CGSize, scale: CGFloat) async -> Outcome {
        if e2eDelayMilliseconds > 0 {
            try? await Task.sleep(for: .milliseconds(e2eDelayMilliseconds))
        }
        if Task.isCancelled { return .cancelled }
        if isImage(entry), let decoded = decode(entry.url, box: previewBox, scale: scale) {
            return Task.isCancelled ? .cancelled : .picture(decoded)
        }
        if Task.isCancelled { return .cancelled }
        if let rendered = await quickLook(entry.url, box: previewBox, scale: scale) { return .picture(rendered) }
        return Task.isCancelled ? .cancelled : .none
    }

    /// Does the system call this file a picture ImageIO may open? (Anything else goes to Quick Look without opening the file here.)
    private static func isImage(_ entry: FileEntry) -> Bool {
        let type = entry.contentTypeIdentifier.flatMap { UTType($0) } ?? UTType(filenameExtension: entry.ext)
        return type?.conforms(to: .image) ?? false
    }

    /// ImageIO, at the size the picture is drawn at: the EXIF orientation applied, the colour space kept. `nil` when ImageIO cannot
    /// read it (an SVG, a broken file) or the picture is enormous (`GalleryLayout.maxInProcessPixelCount`): Quick Look is asked next.
    private static func decode(_ url: URL, box previewBox: CGSize, scale: CGFloat) -> GalleryPicture? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
            CGImageSourceGetCount(source) > 0
        else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        guard width > 0, height > 0 else { return nil }
        // a picture too big to risk decoding here (not every format is decoded in strips): Quick Look draws it, in its own process
        guard GalleryLayout.decodesInProcess(natural: CGSize(width: width, height: height)) else { return nil }
        // orientations 5…8 turn the picture on its side: what is drawn is height × width
        let orientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let natural = orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: GalleryLayout.decodePixels(natural: natural, box: previewBox, scale: scale),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return GalleryPicture(cgImage: image, naturalPixels: natural, isScalable: false, scale: scale)
    }

    /// The request, carried into the `@Sendable` cancel handler (`QLThumbnailGenerator.cancel(_:)` may be called from any thread).
    private final class RequestBox: @unchecked Sendable {
        let request: QLThumbnailGenerator.Request
        init(_ request: QLThumbnailGenerator.Request) { self.request = request }
    }

    private static func quickLook(_ url: URL, box previewBox: CGSize, scale: CGFloat) async -> GalleryPicture? {
        let points = GalleryLayout.thumbnailPoints(box: previewBox)
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: points, height: points), scale: scale, representationTypes: .thumbnail)
        request.iconMode = false
        let carried = RequestBox(request)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<GalleryPicture?, Never>) in
                QLThumbnailGenerator.shared.generateBestRepresentation(for: carried.request) { representation, _ in
                    guard let representation else { return continuation.resume(returning: nil) }
                    let image = representation.cgImage
                    continuation.resume(
                        returning: GalleryPicture(
                            cgImage: image, naturalPixels: CGSize(width: image.width, height: image.height), isScalable: true, scale: scale))
                }
            }
        } onCancel: {
            QLThumbnailGenerator.shared.cancel(carried.request)
        }
    }
}
