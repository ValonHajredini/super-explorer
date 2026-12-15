import Foundation
import SuperExplorerCore
import Testing

/// X18 · The inspector's facts as words, and read from a real file.
@Suite("X18 · The inspector")
struct ViewerInspectorTests {
    static let utc = TimeZone(secondsFromGMT: 0)!
    /// The words are the user's language's (decimal comma or point): the tests fix one.
    static let en = Locale(identifier: "en_US")

    @Test("exposure, aperture, focal length, ISO, flash, resolution and depth are worded as a camera app would")
    func theFactsAsWords() {
        #expect(ViewerInspector.exposureTime(1.0 / 250, locale: Self.en) == "1/250 s")
        #expect(ViewerInspector.exposureTime(1.0 / 3, locale: Self.en) == "1/3 s")
        #expect(ViewerInspector.exposureTime(0.5, locale: Self.en) == "0.5 s")
        #expect(ViewerInspector.exposureTime(2.5, locale: Self.en) == "2.5 s" && ViewerInspector.exposureTime(30, locale: Self.en) == "30 s")
        #expect(ViewerInspector.exposureTime(0, locale: Self.en) == nil && ViewerInspector.exposureTime(.nan, locale: Self.en) == nil)
        #expect(ViewerInspector.fNumber(2.8, locale: Self.en) == "ƒ/2.8" && ViewerInspector.fNumber(8, locale: Self.en) == "ƒ/8" && ViewerInspector.fNumber(0, locale: Self.en) == nil)
        #expect(ViewerInspector.focalLength(35, in35mm: nil, locale: Self.en) == "35 mm")
        #expect(ViewerInspector.focalLength(35, in35mm: 35, locale: Self.en) == "35 mm")
        #expect(ViewerInspector.focalLength(6.8, in35mm: 24, locale: Self.en) == "6.8 mm (24 mm equivalent)")
        #expect(ViewerInspector.flash(0) == "Did not fire" && ViewerInspector.flash(1) == "Fired" && ViewerInspector.flash(0x19) == "Fired (auto)")
        #expect(ViewerInspector.flash(0x10) == "Did not fire (suppressed)" && ViewerInspector.flash(0x20) == "No flash function")
        #expect(ViewerInspector.dpi(width: 72, height: 72, locale: Self.en) == "72 dpi" && ViewerInspector.dpi(width: 72, height: 144, locale: Self.en) == "72 × 144 dpi")
        #expect(ViewerInspector.dpi(width: nil, height: nil, locale: Self.en) == nil && ViewerInspector.dpi(width: 0, height: 0, locale: Self.en) == nil)
        #expect(ViewerInspector.depth(8) == "8 bits per channel")
        #expect(ViewerInspector.dimensions(width: 4032, height: 3024, locale: Self.en) == "4032 × 3024 (12.2 MP)")
        #expect(ViewerInspector.dimensions(width: 800, height: 600, locale: Self.en) == "800 × 600")
        #expect(ViewerInspector.dataRate(8_200_000, locale: Self.en) == "8.2 Mbps" && ViewerInspector.dataRate(640_000, locale: Self.en) == "640 kbps" && ViewerInspector.dataRate(0, locale: Self.en) == nil)
    }

    @Test("numbers follow the user's language: a decimal comma where the region writes one")
    func numbersFollowTheLocale() {
        let de = Locale(identifier: "de_DE")
        #expect(ViewerInspector.fNumber(2.8, locale: de) == "ƒ/2,8")
        #expect(ViewerInspector.dimensions(width: 4032, height: 3024, locale: de) == "4032 × 3024 (12,2 MP)")
        #expect(ViewerInspector.dataRate(8_200_000, locale: de) == "8,2 Mbps")
        #expect(ViewerInspector.focalLength(6.8, in35mm: nil, locale: de) == "6,8 mm")
    }

    @Test("the place is in words: degrees, minutes, seconds and the direction; altitude above or below the sea")
    func thePlace() {
        #expect(ViewerInspector.coordinate(47.3769, positive: "North", negative: "South") == "47° 22′ 37″ North")
        #expect(ViewerInspector.coordinate(-33.8688, positive: "North", negative: "South") == "33° 52′ 8″ South")
        #expect(ViewerInspector.coordinate(8.5417, positive: "East", negative: "West") == "8° 32′ 30″ East")
        // 59.9999… seconds rounds up into the next minute, not to "60″"
        #expect(ViewerInspector.coordinate(10.999999, positive: "N", negative: "S") == "11° 0′ 0″ N")
        #expect(ViewerInspector.altitude(412.4) == "412 m above sea level" && ViewerInspector.altitude(-3) == "3 m below sea level")
    }

    @Test("EXIF dates are read in the zone the file names, else the Mac's")
    func dates() throws {
        let plain = try #require(ViewerInspector.parseExifDate("2026:12:14 09:30:15", offset: nil, timeZone: Self.utc))
        #expect(plain == Date(timeIntervalSince1970: 1_797_240_615))
        let zoned = try #require(ViewerInspector.parseExifDate("2026:12:14 09:30:15", offset: "+01:00", timeZone: Self.utc))
        #expect(zoned == plain.addingTimeInterval(-3600))
        #expect(ViewerInspector.parseExifDate("not a date", offset: nil) == nil && ViewerInspector.parseExifDate(nil, offset: nil) == nil)
        #expect(ViewerInspector.dateTaken(plain, timeZone: Self.utc).contains("2026"))
    }

    @Test("a picture with a camera, an exposure and a place gets all four sections; a screenshot gets General only")
    func sections() {
        var meta = PictureMetadata()
        meta.pixelWidth = 4032
        meta.pixelHeight = 3024
        meta.orientation = 6
        meta.dpiWidth = 72
        meta.dpiHeight = 72
        meta.colorModel = "RGB"
        meta.profileName = "Display P3"
        meta.depth = 8
        meta.make = "Fixture"
        meta.model = "Camera One"
        meta.lens = "Fixture 35 mm f/2"
        meta.exposureTime = 1.0 / 125
        meta.fNumber = 2
        meta.iso = 200
        meta.focalLength = 35
        meta.flash = 0
        meta.dateTaken = Date(timeIntervalSince1970: 1_797_240_615)
        meta.latitude = 47.3769
        meta.longitude = 8.5417
        meta.altitude = 412
        let file = ViewerFileFacts(kind: "JPEG image", size: 2_412_345, created: Date(timeIntervalSince1970: 1_700_000_000), modified: Date(timeIntervalSince1970: 1_700_000_100))
        let all = ViewerInspector.sections(picture: meta, file: file, now: Date(timeIntervalSince1970: 1_800_000_000), timeZone: Self.utc, locale: Self.en)
        #expect(all.map(\.id) == ["general", "camera", "exposure", "location"])
        let rows = Dictionary(uniqueKeysWithValues: all.flatMap(\.rows).map { ($0.id, $0.value) })
        // the picture is stored 4032 × 3024 and turned a quarter: it is shown 3024 × 4032
        #expect(rows["dimensions"] == "3024 × 4032 (12.2 MP)")
        #expect(rows["kind"] == "JPEG image" && rows["size"]?.contains(GetInfoFormat.exactBytes(2_412_345)) == true)
        #expect(rows["dpi"] == "72 dpi" && rows["color-model"] == "RGB" && rows["profile"] == "Display P3" && rows["depth"] == "8 bits per channel")
        #expect(rows["make"] == "Fixture" && rows["model"] == "Camera One" && rows["lens"] == "Fixture 35 mm f/2")
        #expect(rows["exposure"] == "1/125 s" && rows["aperture"] == "ƒ/2" && rows["iso"] == "200" && rows["focal-length"] == "35 mm" && rows["flash"] == "Did not fire")
        #expect(rows["latitude"] == "47° 22′ 37″ North" && rows["longitude"] == "8° 32′ 30″ East" && rows["altitude"] == "412 m above sea level")
        #expect(rows["date-taken"]?.contains("2026") == true)

        var screenshot = PictureMetadata()
        screenshot.pixelWidth = 1200
        screenshot.pixelHeight = 800
        let plain = ViewerInspector.sections(picture: screenshot, file: file, now: Date(timeIntervalSince1970: 1_800_000_000), locale: Self.en)
        #expect(plain.map(\.id) == ["general"])
        // a file ImageIO cannot read still has its file facts
        #expect(ViewerInspector.sections(picture: nil, file: file).first?.rows.map(\.id) == ["kind", "size", "created", "modified"])
    }

    @Test("a video's duration, size, frame rate, codecs and data rate")
    func video() {
        let file = ViewerFileFacts(kind: "MPEG-4 movie", size: 120_000)
        let facts = ViewerVideoFacts(duration: 2, width: 320, height: 240, frameRate: 30, codecs: ["H.264", "AAC"], dataRate: 480_000)
        let all = ViewerInspector.sections(video: facts, file: file, locale: Self.en)
        #expect(all.map(\.id) == ["general", "video"])
        let rows = Dictionary(uniqueKeysWithValues: all.flatMap(\.rows).map { ($0.id, $0.value) })
        #expect(rows["duration"] == "0:02" && rows["dimensions"] == "320 × 240" && rows["frame-rate"] == "30 fps")
        #expect(rows["codecs"] == "H.264, AAC" && rows["data-rate"] == "480 kbps" && rows["kind"] == "MPEG-4 movie")
        #expect(ViewerInspector.sections(video: nil, file: file).map(\.id) == ["general"])
    }

    @Test("read from a real JPEG: the camera, the exposure, the date and the place come back")
    func readsARealFile() throws {
        let dir = try ImageOrientationTests.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("photo.jpg")
        try ImageOrientationFileTests.photo(at: url, orientation: 6)
        let meta = try #require(PictureMetadata.read(url))
        #expect(meta.pixelWidth == 3 && meta.pixelHeight == 2 && meta.orientation == 6)
        #expect(meta.displayWidth == 2 && meta.displayHeight == 3)
        #expect(meta.make == "Fixture" && meta.model == "Camera One" && meta.iso == 200)
        #expect(meta.typeIdentifier == "public.jpeg")
        let taken = try #require(meta.dateTaken)
        #expect(ViewerInspector.dateTaken(taken).contains("2026"))
        #expect(meta.hasPlace)
        #expect(abs((meta.latitude ?? 0) - 47.3769) < 0.001 && abs((meta.longitude ?? 0) - 8.5417) < 0.001)
        // a picture without EXIF reads as just its size
        let plain = dir.appendingPathComponent("plain.png")
        try ImageOrientationTests.write(ImageOrientationTests.asymmetric(), as: .png, to: plain)
        let bare = try #require(PictureMetadata.read(plain))
        #expect(bare.make == nil && bare.iso == nil && !bare.hasPlace && bare.displayWidth == 3)
        // not a picture
        let text = dir.appendingPathComponent("x.jpg")
        try Data("text".utf8).write(to: text)
        #expect(PictureMetadata.read(text) == nil)
    }
}
