import CoreGraphics
import Foundation
import ImageIO
import SuperExplorerCore
import Testing
import UniformTypeIdentifiers

/// X18 (review) · Writing a turn into the user's file: every way it can go wrong leaves the file as it was and no stray file beside it.
@Suite("X18 · Rotating a picture: the file stays safe")
struct ImageOrientationSafetyTests {
    private func fixture(_ name: String = "photo.jpg", in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try ImageOrientationFileTests.photo(at: url)
        return url
    }

    private func names(_ dir: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() }

    @Test("a locked file (uchg) is refused in plain words and left byte for byte as it was")
    func lockedFile() throws {
        let dir = try ImageOrientationTests.folder()
        let url = try fixture(in: dir)
        let bytes = try Data(contentsOf: url)
        _ = chflags(url.path, UInt32(UF_IMMUTABLE))
        defer {
            _ = chflags(url.path, 0)
            try? FileManager.default.removeItem(at: dir)
        }
        guard case .failed(let message) = ImageOrientationFile.turn(url, quarterTurns: 1) else { Issue.record("expected a refusal"); return }
        #expect(message.contains("photo.jpg"))
        #expect(try Data(contentsOf: url) == bytes)
        #expect(try names(dir) == ["photo.jpg"], "no temp file is left beside it")
        #expect(ImageOrientationFile.read(url)?.orientation == 1)
    }

    @Test("a file in a folder that cannot be written to is refused and left as it was")
    func readOnlyFolder() throws {
        let dir = try ImageOrientationTests.folder()
        let url = try fixture(in: dir)
        let bytes = try Data(contentsOf: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: dir)
        }
        guard case .failed(let message) = ImageOrientationFile.turn(url, quarterTurns: 1) else { Issue.record("expected a refusal"); return }
        #expect(message.contains("photo.jpg"))
        #expect(try Data(contentsOf: url) == bytes)
        #expect(try names(dir) == ["photo.jpg"])
    }

    @Test("a symbolic link: the picture it points to is turned and the link stays a link")
    func symlink() throws {
        let dir = try ImageOrientationTests.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = try fixture("real.jpg", in: dir)
        let link = dir.appendingPathComponent("link.jpg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(ImageOrientationFile.turn(link, quarterTurns: 1) == .turned(before: 1, after: 6))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == target.path, "still a link to the same file")
        #expect(ImageOrientationFile.read(target)?.orientation == 6)
        #expect(try names(dir) == ["link.jpg", "real.jpg"])
    }

    @Test("a picture with a gain map keeps it, or the turn is refused and the file is untouched — never a silently flattened photo")
    func gainMapIsNeverDropped() throws {
        let dir = try ImageOrientationTests.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        for type in [UTType.heic, UTType.jpeg] {
            let url = dir.appendingPathComponent("hdr.\(type == .heic ? "heic" : "jpg")")
            try Self.hdr(at: url, as: type)
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            try #require(CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeISOGainMap) != nil, "the fixture has a gain map")
            let bytes = try Data(contentsOf: url)
            switch ImageOrientationFile.turn(url, quarterTurns: 1) {
            case .turned:
                let after = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
                #expect(CGImageSourceCopyAuxiliaryDataInfoAtIndex(after, 0, kCGImageAuxiliaryDataTypeISOGainMap) != nil, "\(type.identifier): gain map kept")
            case .screenOnly:
                #expect(try Data(contentsOf: url) == bytes, "\(type.identifier): refused, untouched")
            default:
                Issue.record("\(type.identifier): neither turned nor screen-only")
            }
            #expect(try names(dir).filter { $0 != "hdr.heic" && $0 != "hdr.jpg" }.isEmpty)
        }
    }

    @Test("a turn never touches the picture's pixels: PNG's compressed data and HEIC's coded picture decode to the very same bitmap")
    func pixelsAreNeverReencoded() throws {
        let dir = try ImageOrientationTests.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        for (name, type) in [("a.heic", UTType.heic), ("a.tiff", .tiff), ("a.png", .png), ("a.jpg", .jpeg)] {
            let url = dir.appendingPathComponent(name)
            try ImageOrientationTests.write(ImageOrientationTests.asymmetric(), as: type, to: url)
            let before = try Self.rawPixels(url)
            let idat = type == .png ? try Self.pngData(url) : nil
            #expect(ImageOrientationFile.turn(url, quarterTurns: 1) == .turned(before: 1, after: 6), "\(name)")
            #expect(try Self.rawPixels(url) == before, "\(name): the stored bitmap is unchanged")
            if let idat { #expect(try Self.pngData(url) == idat, "PNG: the compressed picture data is byte for byte the same") }
        }
    }

    @Test("a hidden picture stays hidden")
    func hiddenStaysHidden() throws {
        let dir = try ImageOrientationTests.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try fixture(in: dir)
        _ = chflags(url.path, UInt32(UF_HIDDEN))
        #expect(ImageOrientationFile.turn(url, quarterTurns: 1) == .turned(before: 1, after: 6))
        var info = stat()
        #expect(stat(url.path, &info) == 0 && info.st_flags & UInt32(UF_HIDDEN) != 0)
    }

    @Test("the replaced-file guard sees a file that another app rewrote (its identity, size and date are compared before the swap)")
    func changedUnderneath() throws {
        let dir = try ImageOrientationTests.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try fixture(in: dir)
        // the guard compares the file's identity and size and date before and after the replacement is made
        let stamp = ImageOrientationFile.stamp(of: url)
        #expect(stamp != nil)
        try Data("another app's version".utf8).write(to: url)
        #expect(ImageOrientationFile.stamp(of: url) != stamp)
    }

    // MARK: fixtures

    static func rawPixels(_ url: URL) throws -> [UInt8] {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(
            CGContext(
                data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return bytes
    }

    /// The concatenated data of a PNG's IDAT chunks (the compressed picture).
    static func pngData(_ url: URL) throws -> Data {
        let data = try Data(contentsOf: url)
        var i = 8
        var out = Data()
        while i + 8 <= data.count {
            let length = Int(data[i]) << 24 | Int(data[i + 1]) << 16 | Int(data[i + 2]) << 8 | Int(data[i + 3])
            let type = String(decoding: data[(i + 4)..<(i + 8)], as: UTF8.self)
            if type == "IDAT" { out.append(data.subdata(in: (i + 8)..<(i + 8 + length))) }
            i += 12 + length
        }
        return out
    }

    /// An HDR picture written with an ISO gain map (what a modern phone's photo carries).
    static func hdr(at url: URL, as type: UTType) throws {
        let width = 64, height = 48
        var pixels = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                pixels[i] = Float16(Float(x) / Float(width) * 3)
                pixels[i + 1] = Float16(Float(y) / Float(height))
                pixels[i + 2] = 0.2
                pixels[i + 3] = 1
            }
        }
        let data = pixels.withUnsafeBytes { Data($0) }
        let space = try #require(CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
        let info = CGBitmapInfo(rawValue: CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
        let image = try #require(
            CGImage(
                width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: width * 8, space: space, bitmapInfo: info,
                provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        let options: [CFString: Any] = [kCGImageDestinationEncodeRequest: kCGImageDestinationEncodeToISOGainmap, kCGImageDestinationLossyCompressionQuality: 0.8]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
    }
}
