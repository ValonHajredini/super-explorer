import CoreGraphics
import Foundation

/// How big a thumbnail is asked for, and how it is fitted into a tile. Pure, so the rules (and the cache keys) are tested
/// without Quick Look.
public enum ThumbnailSizing {
    /// Thumbnails are generated for a handful of sizes only (in points), never for every value the icon-size slider passes
    /// through: dragging the slider re-uses what is cached and asks Quick Look for at most one new size.
    public static let pointBuckets: [CGFloat] = [32, 48, 64, 96, 128, 160, 192, 256]

    /// The smallest bucket that is at least `points` (the largest one for anything bigger).
    public static func bucket(forPoints points: CGFloat) -> CGFloat {
        pointBuckets.first { $0 >= points } ?? pointBuckets[pointBuckets.count - 1]
    }

    /// Buckets to look at in a cache when `bucket` itself is missing, best first: the nearest LARGER ones (they scale down
    /// without blur) and then the nearest smaller ones. Never contains `bucket`.
    public static func fallbackBuckets(for bucket: CGFloat) -> [CGFloat] {
        let larger = pointBuckets.filter { $0 > bucket }
        let smaller = pointBuckets.filter { $0 < bucket }.reversed()
        return larger + smaller
    }

    /// The point size an image of `pixels` takes inside a square `box` (points) at `scale`: its own proportions, as large as
    /// fits, never larger than its own pixels (a 48 × 32 px picture is not blown up into a blurry tile). Q2.3 — a thumbnail
    /// keeps its shape: the proportions come from the pixels, never from the square that was asked for.
    public static func fitted(pixels: CGSize, scale: CGFloat, into box: CGFloat) -> CGSize {
        guard pixels.width > 0, pixels.height > 0, scale > 0, box > 0 else { return .zero }
        let natural = CGSize(width: pixels.width / scale, height: pixels.height / scale)
        let longest = max(natural.width, natural.height)
        // one that is larger than the box is scaled down to it; one that is *almost* the box (Quick Look rounds) fills it;
        // a smaller one keeps its own size
        let factor = longest >= box - 1.5 ? box / longest : 1
        return CGSize(width: (natural.width * factor).rounded(), height: (natural.height * factor).rounded())
    }
}

/// Which entries are worth asking Quick Look about.
public enum ThumbnailPolicy {
    /// Regular files only: a folder, a package (an app's own icon is its picture) or an empty file has no content to draw,
    /// and asking would cost an XPC round trip per tile for nothing.
    public static func wantsThumbnail(_ entry: FileEntry) -> Bool {
        if entry.isDirectory || entry.isPackage { return false }
        if let size = entry.size, size == 0 { return false }
        return true
    }
}

/// What identifies one cached thumbnail: the file as it is NOW (path, modification time, size — an edited file gets a new
/// thumbnail) at one bucket.
public struct ThumbnailKey: Hashable, Sendable {
    /// `path` + modification time + size.
    public let identity: String
    public let bucket: Int

    public init(path: String, modified: Date?, fileSize: Int64?, bucket: CGFloat) {
        identity = "\(modified?.timeIntervalSince1970 ?? 0)|\(fileSize ?? -1)|\(path)"
        self.bucket = Int(bucket)
    }

    public init(identity: String, bucket: Int) {
        self.identity = identity
        self.bucket = bucket
    }

    /// The same file at another bucket.
    public func with(bucket other: CGFloat) -> ThumbnailKey { ThumbnailKey(identity: identity, bucket: Int(other)) }

    /// The `NSCache` key.
    public var string: String { "\(bucket)|\(identity)" }
}
