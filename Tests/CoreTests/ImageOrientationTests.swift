import CoreGraphics
import Foundation
import ImageIO
import SuperExplorerCore
import Testing
import UniformTypeIdentifiers

/// X18 · A turn is an orientation tag: the EXIF 1…8 maths, which formats can hold it, and — on real files — that the tag really turns what
/// ImageIO draws and that the picture's data is left alone.
@Suite("X18 · Rotating a picture: the orientation maths")
struct ImageOrientationTests {
    // MARK: the maths

    @Test("a quarter turn right walks 1 → 6 → 3 → 8 → 1; left walks it back")
    func plainTurns() {
        #expect(ImageOrientation.rotated(1, quarterTurns: 1) == 6)
        #expect(ImageOrientation.rotated(6, quarterTurns: 1) == 3)
        #expect(ImageOrientation.rotated(3, quarterTurns: 1) == 8)
        #expect(ImageOrientation.rotated(8, quarterTurns: 1) == 1)
        #expect(ImageOrientation.rotated(1, quarterTurns: -1) == 8)
        #expect(ImageOrientation.rotated(8, quarterTurns: -1) == 3)
        #expect(ImageOrientation.rotated(3, quarterTurns: -1) == 6)
        #expect(ImageOrientation.rotated(6, quarterTurns: -1) == 1)
        #expect(ImageOrientation.rotated(1, quarterTurns: 2) == 3 && ImageOrientation.rotated(1, quarterTurns: 4) == 1)
    }

    @Test("a mirrored picture turns as a mirrored picture: 2 → 7 → 4 → 5 → 2")
    func mirroredTurns() {
        #expect(ImageOrientation.rotated(2, quarterTurns: 1) == 7)
        #expect(ImageOrientation.rotated(7, quarterTurns: 1) == 4)
        #expect(ImageOrientation.rotated(4, quarterTurns: 1) == 5)
        #expect(ImageOrientation.rotated(5, quarterTurns: 1) == 2)
    }

    @Test("every orientation: four turns come back, a turn and its opposite cancel, and 1…8 stays within 1…8")
    func theGroupIsClosed() {
        for o in 1...8 {
            #expect(ImageOrientation.rotated(o, quarterTurns: 4) == o)
            #expect(ImageOrientation.rotated(ImageOrientation.rotated(o, quarterTurns: 1), quarterTurns: -1) == o)
            #expect(ImageOrientation.rotated(o, quarterTurns: 3) == ImageOrientation.rotated(o, quarterTurns: -1))
            for t in -5...5 { #expect((1...8).contains(ImageOrientation.rotated(o, quarterTurns: t))) }
            // a quarter turn swaps width and height: 1↔6 and 5↔… alternate between swapping and not
            #expect(ImageOrientation.swapsAxes(ImageOrientation.rotated(o, quarterTurns: 1)) != ImageOrientation.swapsAxes(o))
        }
        // no tag, or a garbled one, is an unturned picture
        #expect(ImageOrientation.sanitized(nil) == 1 && ImageOrientation.sanitized(0) == 1 && ImageOrientation.sanitized(9) == 1)
        #expect(ImageOrientation.rotated(0, quarterTurns: 1) == 6)
    }

    @Test("which orientations are plain turns")
    func quarterTurnsOf() {
        #expect(ImageOrientation.quarterTurns(of: 1) == 0 && ImageOrientation.quarterTurns(of: 6) == 1)
        #expect(ImageOrientation.quarterTurns(of: 3) == 2 && ImageOrientation.quarterTurns(of: 8) == 3)
        for mirrored in [2, 4, 5, 7] { #expect(ImageOrientation.quarterTurns(of: mirrored) == nil) }
    }

    @Test("JPEG, HEIC, TIFF and PNG can store a turn; GIF, WebP, AVIF, BMP, RAW and SVG cannot")
    func whichFormatsStoreATurn() {
        for ok in ["public.jpeg", "public.heic", "public.heif", "public.tiff", "public.png"] {
            #expect(ImageOrientation.canStore(typeIdentifier: ok), "\(ok)")
        }
        for no in ["com.compuserve.gif", "org.webmproject.webp", "public.avif", "com.microsoft.bmp", "public.camera-raw-image", "public.svg-image", "com.adobe.photoshop-image"] {
            #expect(!ImageOrientation.canStore(typeIdentifier: no), "\(no)")
        }
        #expect(!ImageOrientation.canStore(typeIdentifier: nil))
    }

    @Test("the Edit menu's words")
    func actionNames() {
        #expect(ImageOrientation.actionName(quarterTurns: 1) == "Rotate Right")
        #expect(ImageOrientation.actionName(quarterTurns: -1) == "Rotate Left")
        #expect(ImageOrientation.screenOnlyMessage(kind: "GIF").contains("only turned here"))
    }

    // MARK: against what ImageIO draws

    /// A 3 × 2 picture whose six pixels are all different (grey levels 10 … 60, row by row).
    static func asymmetric() -> CGImage {
        let width = 3, height = 2
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            let level = UInt8((i + 1) * 10)
            bytes[i * 4] = level
            bytes[i * 4 + 1] = level
            bytes[i * 4 + 2] = level
        }
        let context = CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        return context.makeImage()!
    }

    static func write(_ image: CGImage, as type: UTType, to url: URL, orientation: Int? = nil) throws {
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        var props: [CFString: Any] = [:]
        if let orientation { props[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(destination, image, props as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
    }

    /// The grey levels of what ImageIO draws for the file (orientation applied), row by row, and the size.
    static func shown(_ url: URL) throws -> (levels: [Int], width: Int, height: Int) {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 100]
        let image = try #require(CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary))
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(
            data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let levels = (0..<(image.width * image.height)).map { Int(bytes[$0 * 4]) }
        return (levels, image.width, image.height)
    }

    /// A picture's levels turned a quarter clockwise: the first row of the result is the first column of the picture, read bottom to top.
    static func turnedClockwise(_ shown: (levels: [Int], width: Int, height: Int)) -> (levels: [Int], width: Int, height: Int) {
        var out: [Int] = []
        for x in 0..<shown.width {
            for y in (0..<shown.height).reversed() { out.append(shown.levels[y * shown.width + x]) }
        }
        return (out, shown.height, shown.width)
    }

    @Test("for every orientation, one more quarter turn right makes ImageIO draw the picture turned a quarter clockwise")
    func theMathsMatchesWhatImageIODraws() throws {
        let dir = try Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        for o in 1...8 {
            let before = dir.appendingPathComponent("o\(o).png")
            let after = dir.appendingPathComponent("o\(o)-turned.png")
            try Self.write(Self.asymmetric(), as: .png, to: before, orientation: o)
            try Self.write(Self.asymmetric(), as: .png, to: after, orientation: ImageOrientation.rotated(o, quarterTurns: 1))
            let expected = Self.turnedClockwise(try Self.shown(before))
            let actual = try Self.shown(after)
            #expect(actual.levels == expected.levels && actual.width == expected.width && actual.height == expected.height, "orientation \(o)")
        }
    }

    static func folder() throws -> URL {
        let dir = URL(fileURLWithPath: "/private/tmp/se-x18-core-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
