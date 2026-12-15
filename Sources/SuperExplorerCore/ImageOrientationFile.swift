import Foundation
import ImageIO

/// What a turn did to a file.
public enum PictureTurnResult: Sendable, Equatable {
    /// The turn is in the file now: its orientation tag went from `before` to `after` (1…8); no pixel was touched.
    case turned(before: Int, after: Int)
    /// This format cannot store a turn (GIF, WebP, AVIF, a camera RAW, SVG…): nothing was written, the picture is only turned on the screen.
    case screenOnly(typeIdentifier: String?)
    /// The file is not what an undo expected (it was turned again or replaced since): nothing was written.
    case changedSince
    /// The file could not be written; `message` is plain words. The file is as it was.
    case failed(message: String)
}

/// **Writes a picture's turn into its file without re-encoding it (X18).** `CGImageDestinationCopyImageSource` with
/// `kCGImageDestinationOrientation` copies the picture's data as it is and rewrites only the metadata (the EXIF / TIFF orientation tag; a
/// JPEG's scan data, a HEIC's coded image and a TIFF's strips stay byte for byte, which `ImageOrientationFileTests` proves on decoded
/// pixels and on the JPEG's own scan bytes). The result is made beside the file in the system's replacement folder (same volume), given
/// the original's permissions, owner, ACL, extended attributes (Finder tags, the download mark, the colour label…) and creation date, and
/// then put in the file's place in one atomic step (`rename(2)`) — a crash or a full disk leaves the old file, never half of a new one.
/// The modification date is now, as any save's. Blocking: call it off the main thread.
public enum ImageOrientationFile {
    /// The picture's type (`CGImageSourceGetType`) and orientation (1 when the file says nothing); `nil` when ImageIO cannot read it.
    public static func read(_ url: URL) -> (type: String?, orientation: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
            CGImageSourceGetCount(source) > 0
        else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (props?[kCGImagePropertyOrientation] as? NSNumber)?.intValue
        return (CGImageSourceGetType(source) as String?, ImageOrientation.sanitized(orientation))
    }

    /// Turn the picture `quarterTurns` quarter turns clockwise (negative = counter-clockwise) in its file.
    public static func turn(_ url: URL, quarterTurns: Int) -> PictureTurnResult {
        guard let current = read(url) else { return .failed(message: String(localized: "The picture couldn’t be read.")) }
        guard ImageOrientation.canStore(typeIdentifier: current.type) else { return .screenOnly(typeIdentifier: current.type) }
        let wanted = ImageOrientation.rotated(current.orientation, quarterTurns: quarterTurns)
        if let failure = write(url, orientation: wanted) { return failure }
        return .turned(before: current.orientation, after: wanted)
    }

    /// Put orientation `orientation` into the file — what an undo or a redo does — but only while the file still holds `expected`
    /// (a picture turned again or replaced since is left alone: `.changedSince`).
    public static func set(_ url: URL, to orientation: Int, whileItHolds expected: Int) -> PictureTurnResult {
        guard let current = read(url) else { return .failed(message: String(localized: "The picture couldn’t be read.")) }
        guard ImageOrientation.canStore(typeIdentifier: current.type) else { return .screenOnly(typeIdentifier: current.type) }
        guard current.orientation == ImageOrientation.sanitized(expected) else { return .changedSince }
        if let failure = write(url, orientation: ImageOrientation.sanitized(orientation)) { return failure }
        return .turned(before: current.orientation, after: ImageOrientation.sanitized(orientation))
    }

    // MARK: writing

    /// Returns a failure, or `nil` when the file now holds `orientation`.
    private static func write(_ url: URL, orientation: Int) -> PictureTurnResult? {
        let fm = FileManager.default
        let target = url.resolvingSymlinksInPath()
        guard fm.isWritableFile(atPath: target.path) else {
            return .failed(message: String(localized: "“\(target.lastPathComponent)” can’t be changed. It may be locked or read-only."))
        }
        guard let source = CGImageSourceCreateWithURL(target as CFURL, nil), let type = CGImageSourceGetType(source) else {
            return .failed(message: String(localized: "The picture couldn’t be read."))
        }
        let count = CGImageSourceGetCount(source)
        let originalSize = pixelSize(source)

        // the replacement is made on the file's own volume, outside every listing
        guard let holder = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true) else {
            return .failed(message: String(localized: "“\(target.lastPathComponent)” couldn’t be changed: there is no room to work beside it."))
        }
        defer { try? fm.removeItem(at: holder) }
        let temp = holder.appendingPathComponent(target.lastPathComponent)

        guard let destination = CGImageDestinationCreateWithURL(temp as CFURL, type, count, nil) else {
            return .failed(message: String(localized: "“\(target.lastPathComponent)” couldn’t be changed."))
        }
        let options: [CFString: Any] = [kCGImageDestinationOrientation: orientation]
        var error: Unmanaged<CFError>?
        guard CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, &error) else {
            error?.release()
            return .failed(message: String(localized: "“\(target.lastPathComponent)” couldn’t be changed."))
        }

        // what was written must be the same picture, turned: same size, same count, the new tag (else nothing is replaced)
        guard let written = CGImageSourceCreateWithURL(temp as CFURL, nil), CGImageSourceGetCount(written) == count,
            pixelSize(written) == originalSize, readOrientation(written) == orientation
        else {
            return .failed(message: String(localized: "“\(target.lastPathComponent)” couldn’t be changed."))
        }

        // everything the original carried that is not picture data: permissions, owner, ACL, extended attributes (tags, the download
        // mark), flags and dates — then the modification date is today's
        let creation = (try? fm.attributesOfItem(atPath: target.path))?[.creationDate] as? Date
        _ = copyfile(target.path, temp.path, nil, copyfile_flags_t(COPYFILE_METADATA))
        var attributes: [FileAttributeKey: Any] = [.modificationDate: Date()]
        if let creation { attributes[.creationDate] = creation }
        try? fm.setAttributes(attributes, ofItemAtPath: temp.path)

        // one atomic step, on the same volume: the file is the old one or the new one, never half of either. (`replaceItemAt` would
        // reset the permissions to 0600, which is why this is `rename`.)
        guard rename(temp.path, target.path) == 0 else {
            return .failed(message: String(localized: "“\(target.lastPathComponent)” couldn’t be changed."))
        }
        return nil
    }

    private static func pixelSize(_ source: CGImageSource) -> [Int] {
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return [(props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0, (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0]
    }

    private static func readOrientation(_ source: CGImageSource) -> Int {
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return ImageOrientation.sanitized((props?[kCGImagePropertyOrientation] as? NSNumber)?.intValue)
    }
}
