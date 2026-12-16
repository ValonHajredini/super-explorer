import CoreGraphics
import Foundation
import ImageIO
import SuperExplorerCore
import Testing
import UniformTypeIdentifiers

/// X18 · A turn is written into the file without re-encoding it, atomically, keeping what the file carried.
@Suite("X18 · Rotating a picture: the file")
struct ImageOrientationFileTests {
    static func xattr(_ path: String, _ name: String) -> Data? {
        let size = getxattr(path, name, nil, 0, 0, 0)
        guard size >= 0 else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, size, 0, 0) }
        return read >= 0 ? data : nil
    }

    /// A JPEG with EXIF (camera, date) and GPS, so "keeps the metadata" is provable.
    static func photo(at url: URL, orientation: Int? = nil) throws {
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        var props: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:14 09:30:15", kCGImagePropertyExifISOSpeedRatings: [200]],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Fixture", kCGImagePropertyTIFFModel: "Camera One"],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 47.3769, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 8.5417,
                kCGImagePropertyGPSLongitudeRef: "E",
            ],
            kCGImageDestinationLossyCompressionQuality: 0.9,
        ]
        if let orientation { props[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(destination, ImageOrientationTests.asymmetric(), props as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
    }

    /// The bytes of a JPEG from its first scan to the end: the entropy-coded picture data, which a lossless turn must not change.
    static func scanBytes(_ url: URL) throws -> Data {
        let data = try Data(contentsOf: url)
        var i = 2
        while i + 4 < data.count {
            guard data[i] == 0xFF else { i += 1; continue }
            let marker = data[i + 1]
            if marker == 0xDA { return data.subdata(in: i..<data.count) }  // start of scan
            if marker == 0xD8 || marker == 0x01 || (0xD0...0xD7).contains(marker) { i += 2; continue }
            i += 2 + Int(data[i + 2]) << 8 + Int(data[i + 3])
        }
        throw ImageFileTestError.noScan
    }

    enum ImageFileTestError: Error { case noScan }

    @Test("a JPEG's turn is its orientation tag: the scan data is byte for byte the same, and so are the EXIF and the GPS")
    func jpegIsRewrittenLosslessly() throws {
        let dir = try ImageOrientationTests.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("photo.jpg")
        try Self.photo(at: url)
        let scanBefore = try Self.scanBytes(url)
        let before = try ImageOrientationTests.shown(url)

        let result = ImageOrientationFile.turn(url, quarterTurns: 1)
        #expect(result == .turned(before: 1, after: 6))

        #expect(try Self.scanBytes(url) == scanBefore, "the picture's data is untouched")
        let after = try ImageOrientationTests.shown(url)
        let expected = ImageOrientationTests.turnedClockwise(before)
        #expect(after.levels == expected.levels && after.width == expected.width && after.height == expected.height, "ImageIO shows it turned")
        // the metadata survived
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect((props[kCGImagePropertyOrientation] as? NSNumber)?.intValue == 6)
        #expect(((props[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String) == "Camera One")
        #expect(((props[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String) == "2026:12:14 09:30:15")
        let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any]
        #expect((gps?[kCGImagePropertyGPSLatitude] as? NSNumber)?.doubleValue ?? 0 > 47.37 && (gps?[kCGImagePropertyGPSLongitudeRef] as? String) == "E")
    }

    @Test("turning right four times, or right and left, comes back to where it started; the tag follows the maths")
    func turnsCompose() throws {
        let dir = try ImageOrientationTests.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("photo.jpg")
        try Self.photo(at: url, orientation: 6)
        #expect(ImageOrientationFile.turn(url, quarterTurns: -1) == .turned(before: 6, after: 1))
        #expect(ImageOrientationFile.turn(url, quarterTurns: -1) == .turned(before: 1, after: 8))
        for expected in [1, 6, 3, 8] { _ = ImageOrientationFile.turn(url, quarterTurns: 1); #expect(ImageOrientationFile.read(url)?.orientation == expected) }
    }

    @Test("an undo puts the old tag back only while the file still holds the one the turn left")
    func setIsGuarded() throws {
        let dir = try ImageOrientationTests.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("photo.jpg")
        try Self.photo(at: url)
        _ = ImageOrientationFile.turn(url, quarterTurns: 1)
        #expect(ImageOrientationFile.set(url, to: 1, whileItHolds: 3) == .changedSince)
        #expect(ImageOrientationFile.read(url)?.orientation == 6, "left alone")
        #expect(ImageOrientationFile.set(url, to: 1, whileItHolds: 6) == .turned(before: 6, after: 1))
        #expect(ImageOrientationFile.read(url)?.orientation == 1)
    }

    @Test("HEIC, TIFF and PNG store the turn; their pictures decode to the same pixels")
    func otherFormats() throws {
        let dir = try ImageOrientationTests.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        for (name, type) in [("a.heic", UTType.heic), ("a.tiff", .tiff), ("a.png", .png)] {
            let url = dir.appendingPathComponent(name)
            try ImageOrientationTests.write(ImageOrientationTests.asymmetric(), as: type, to: url)
            let before = try ImageOrientationTests.shown(url)
            #expect(ImageOrientationFile.turn(url, quarterTurns: 1) == .turned(before: 1, after: 6), "\(name)")
            let after = try ImageOrientationTests.shown(url)
            let expected = ImageOrientationTests.turnedClockwise(before)
            // HEIC is lossy but the coded picture is not re-encoded: the pixels are the same ones, turned
            #expect(after.levels == expected.levels && after.width == expected.width, "\(name) shows turned")
            // the raw, unoriented bitmap is unchanged
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            let raw = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(raw.width == 3 && raw.height == 2, "\(name) keeps its stored size")
        }
    }

    @Test("a GIF cannot store a turn: nothing is written, and the answer says so")
    func gifIsScreenOnly() throws {
        let dir = try ImageOrientationTests.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.gif")
        try ImageOrientationTests.write(ImageOrientationTests.asymmetric(), as: .gif, to: url)
        let bytes = try Data(contentsOf: url)
        #expect(ImageOrientationFile.turn(url, quarterTurns: 1) == .screenOnly(typeIdentifier: "com.compuserve.gif"))
        #expect(try Data(contentsOf: url) == bytes)
    }

    @Test("what is not a picture, and a locked file, fail in plain words and stay as they were")
    func failures() throws {
        let dir = try ImageOrientationTests.folder()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: dir.appendingPathComponent("locked.jpg").path)
            try? FileManager.default.removeItem(at: dir)
        }
        let text = dir.appendingPathComponent("not.jpg")
        try Data("not a picture".utf8).write(to: text)
        guard case .failed = ImageOrientationFile.turn(text, quarterTurns: 1) else { Issue.record("expected a failure"); return }
        #expect(try String(contentsOf: text, encoding: .utf8) == "not a picture")

        let locked = dir.appendingPathComponent("locked.jpg")
        try Self.photo(at: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: locked.path)
        let bytes = try Data(contentsOf: locked)
        guard case .failed(let message) = ImageOrientationFile.turn(locked, quarterTurns: 1) else { Issue.record("expected a failure"); return }
        #expect(message.contains("locked.jpg"))
        #expect(try Data(contentsOf: locked) == bytes)
    }

    @Test("the file keeps its Finder tags, its download mark, its permissions and its creation date; its modification date is now; no half-written file is left")
    func keepsWhatTheFileCarried() throws {
        let dir = try ImageOrientationTests.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("photo.jpg")
        try Self.photo(at: url)
        let tags = Data("bplist-ish tag data".utf8)
        let mark = Data("0081;00000000;Fixture;".utf8)
        for (name, value) in [("com.apple.metadata:_kMDItemUserTags", tags), ("com.apple.quarantine", mark)] {
            let status = value.withUnsafeBytes { setxattr(url.path, name, $0.baseAddress, value.count, 0, 0) }
            try #require(status == 0, "could not set \(name)")
        }
        let markOnDisk = try #require(Self.xattr(url.path, "com.apple.quarantine"))  // the system fills in the rest of the mark itself
        let old = Date(timeIntervalSince1970: 1_500_000_000)
        try FileManager.default.setAttributes([.creationDate: old, .modificationDate: old, .posixPermissions: 0o640], ofItemAtPath: url.path)
        let inodeBefore = (try FileManager.default.attributesOfItem(atPath: url.path))[.systemFileNumber] as? Int

        #expect(ImageOrientationFile.turn(url, quarterTurns: 1) == .turned(before: 1, after: 6))

        #expect(Self.xattr(url.path, "com.apple.metadata:_kMDItemUserTags") == tags, "Finder tags are kept")
        // the system keeps the mark's flags and agent but stamps its own time into it whenever a file is written
        let markAfter = try #require(Self.xattr(url.path, "com.apple.quarantine"), "the download mark is kept")
        #expect(String(decoding: markAfter, as: UTF8.self).hasPrefix("0081;") && String(decoding: markOnDisk, as: UTF8.self).hasPrefix("0081;"))
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attributes[.posixPermissions] as? Int) == 0o640)
        #expect((attributes[.creationDate] as? Date).map { abs($0.timeIntervalSince(old)) < 1 } == true, "the creation date is kept")
        #expect((attributes[.modificationDate] as? Date).map { Date().timeIntervalSince($0) < 60 } == true, "the modification date is today's")
        _ = inodeBefore
        // nothing else is in the folder: no temp file, no backup
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["photo.jpg"])
    }
}
