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

    /// A file's identity at one moment: its inode, size and modification time. If it differs between reading the picture and putting the
    /// result in its place, another app changed the file meanwhile and the turn must not overwrite that.
    public static func stamp(of url: URL) -> [Int]? {
        var info = stat()
        guard stat(url.resolvingSymlinksInPath().path, &info) == 0 else { return nil }
        return [Int(info.st_ino), Int(info.st_size), Int(info.st_mtimespec.tv_sec), Int(info.st_mtimespec.tv_nsec)]
    }

    /// The kinds of auxiliary picture a photo can carry (HDR gain maps, depth, mattes…): a turn must keep every one it had.
    private static var auxiliaryKinds: [CFString] { [
        kCGImageAuxiliaryDataTypeHDRGainMap, kCGImageAuxiliaryDataTypeISOGainMap, kCGImageAuxiliaryDataTypeDepth, kCGImageAuxiliaryDataTypeDisparity,
        kCGImageAuxiliaryDataTypePortraitEffectsMatte, kCGImageAuxiliaryDataTypeSemanticSegmentationHairMatte,
        kCGImageAuxiliaryDataTypeSemanticSegmentationSkinMatte, kCGImageAuxiliaryDataTypeSemanticSegmentationTeethMatte,
        kCGImageAuxiliaryDataTypeSemanticSegmentationGlassesMatte, kCGImageAuxiliaryDataTypeSemanticSegmentationSkyMatte,
    ] }

    private static func auxiliary(_ source: CGImageSource, count: Int) -> Set<String> {
        var kinds: Set<String> = []
        for index in 0..<count {
            for kind in auxiliaryKinds where CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, kind) != nil { kinds.insert("\(index):\(kind)") }
        }
        return kinds
    }

    /// Returns a failure (or `.screenOnly` when this particular file's structure cannot be copied with a new tag), or `nil` when the file now
    /// holds `orientation`. Every exit but the last leaves the file as it was and removes what was made beside it.
    private static func write(_ url: URL, orientation: Int) -> PictureTurnResult? {
        let fm = FileManager.default
        let target = url.resolvingSymlinksInPath()
        let name = target.lastPathComponent
        let cannot = String(localized: "“\(name)” couldn’t be changed.")
        var flags = stat()
        guard stat(target.path, &flags) == 0 else { return .failed(message: String(localized: "The picture couldn’t be read.")) }
        // a locked file (the Finder's "Locked" box) or a read-only one: the picture is never replaced under its owner
        guard flags.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE) == 0, fm.isWritableFile(atPath: target.path) else {
            return .failed(message: String(localized: "“\(name)” can’t be changed. It may be locked or read-only."))
        }
        guard let before = stamp(of: target), let source = CGImageSourceCreateWithURL(target as CFURL, nil), let type = CGImageSourceGetType(source) else {
            return .failed(message: String(localized: "The picture couldn’t be read."))
        }
        let count = CGImageSourceGetCount(source)
        let sizes = (0..<count).map { pixelSize(source, at: $0) }
        let kept = auxiliary(source, count: count)

        // the replacement is made on the file's own volume, outside every listing
        guard let holder = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true) else {
            return .failed(message: String(localized: "“\(name)” couldn’t be changed: there is no room to work beside it."))
        }
        defer { try? fm.removeItem(at: holder) }
        let temp = holder.appendingPathComponent(name)

        guard let destination = CGImageDestinationCreateWithURL(temp as CFURL, type, count, nil) else { return .failed(message: cannot) }
        let options: [CFString: Any] = [kCGImageDestinationOrientation: orientation]
        var error: Unmanaged<CFError>?
        guard CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, &error) else {
            error?.release()
            // ImageIO cannot rewrite the tag without re-encoding this file (a HEIC with an HDR gain map or depth, for one): the picture is
            // not touched and is only turned on the screen
            return .screenOnly(typeIdentifier: type as String)
        }

        // what was written must be the same picture, turned: same images, same sizes, every auxiliary picture, the new tag (else nothing is replaced)
        guard let written = CGImageSourceCreateWithURL(temp as CFURL, nil), CGImageSourceGetCount(written) == count,
            (0..<count).map({ pixelSize(written, at: $0) }) == sizes, readOrientation(written) == orientation
        else { return .failed(message: cannot) }
        guard auxiliary(written, count: count) == kept else { return .screenOnly(typeIdentifier: type as String) }

        // everything the original carried that is not picture data: permissions, owner, ACL, extended attributes (tags, the download
        // mark) and dates — then the modification date is today's. (Only the hidden and no-dump flags are carried over: a locked file was refused above.)
        let creation = (try? fm.attributesOfItem(atPath: target.path))?[.creationDate] as? Date
        _ = copyfile(target.path, temp.path, nil, copyfile_flags_t(COPYFILE_SECURITY | COPYFILE_XATTR | COPYFILE_ACL))
        _ = chmod(temp.path, flags.st_mode & 0o7777)
        _ = chown(temp.path, flags.st_uid, flags.st_gid)
        _ = chflags(temp.path, flags.st_flags & UInt32(UF_HIDDEN | UF_NODUMP))  // still hidden if it was hidden
        var attributes: [FileAttributeKey: Any] = [.modificationDate: Date()]
        if let creation { attributes[.creationDate] = creation }
        try? fm.setAttributes(attributes, ofItemAtPath: temp.path)

        // another app wrote the file while the copy was made: its version stays, nothing of ours replaces it
        guard stamp(of: target) == before else {
            return .failed(message: String(localized: "“\(name)” was changed by another app, so it was left alone."))
        }
        // one atomic step, on the same volume: the file is the old one or the new one, never half of either. (`replaceItemAt` would
        // reset the permissions to 0600, which is why this is `rename`.)
        guard rename(temp.path, target.path) == 0 else {
            switch errno {
            case EACCES, EPERM, EROFS:
                return .failed(message: String(localized: "“\(name)” can’t be changed. Its folder may be read-only, or you may not have permission."))
            default:
                return .failed(message: cannot)
            }
        }
        return nil
    }

    private static func pixelSize(_ source: CGImageSource, at index: Int = 0) -> [Int] {
        let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        return [(props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0, (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0]
    }

    private static func readOrientation(_ source: CGImageSource) -> Int {
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return ImageOrientation.sanitized((props?[kCGImagePropertyOrientation] as? NSNumber)?.intValue)
    }
}
