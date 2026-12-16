import CoreGraphics
import E2EKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

/// V3 — Gallery view. Every test launches the real `dist/Super Explorer.app` on a fixture (`SE_HOME` = a fixture too) and drives it with
/// real mouse and key events; what the gallery shows is read from the accessibility tree (`entry:<path>` cells on the strip) and from
/// `state.features.gallery`.

/// A real JPEG of `width` × `height` pixels carrying EXIF orientation `orientation` (6 = a camera held upright: the pixels are stored on
/// their side and the picture is shown turned).
func galleryJPEG(width: Int, height: Int, orientation: Int = 1) -> Data {
    let png = makePNG(width: width, height: height)
    let source = CGImageSourceCreateWithData(png as CFData, nil)!
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(
        destination, image, [kCGImagePropertyOrientation: orientation, kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
    CGImageDestinationFinalize(destination)
    return data as Data
}

/// A one-page PDF with some text, so Quick Look has a first page to draw.
func galleryPDF(title: String) -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let consumer = CGDataConsumer(data: data)!
    let context = CGContext(consumer: consumer, mediaBox: &box, nil)!
    context.beginPDFPage(nil)
    context.setFillColor(CGColor(red: 0.12, green: 0.32, blue: 0.62, alpha: 1))
    context.fill(CGRect(x: 40, y: 700, width: 532, height: 52))
    context.setFillColor(CGColor(gray: 0.85, alpha: 1))
    for row in 0..<14 { context.fill(CGRect(x: 40, y: 640 - row * 40, width: row % 3 == 2 ? 300 : 532, height: 14)) }
    context.endPDFPage()
    context.closePDF()
    return data as Data
}

/// A real picture of `width` × `height` pixels in another format (HEIC…); `frames` > 1 makes an animation (GIF).
func galleryImage(_ type: UTType, width: Int, height: Int, frames: Int = 1) -> Data {
    let source = CGImageSourceCreateWithData(makePNG(width: width, height: height) as CFData, nil)!
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, frames, nil)!
    for _ in 0..<frames {
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2]] as CFDictionary)
    }
    CGImageDestinationFinalize(destination)
    return data as Data
}

/// A valid black 1-bit PNG of `side` × `side` pixels, written by hand: ~50 KB on disk, `side²` bytes (400 MB for 20,000) when a
/// decoder holds it whole — which ImageIO does for this format.
func galleryEnormousPNG(side: Int) -> Data {
    func crc32(_ bytes: [UInt8]) -> UInt32 {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
            table[i] = c
        }
        var crc: UInt32 = ~0
        for b in bytes { crc = table[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
        return ~crc
    }
    func be(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
    func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
        let typed = [UInt8](type.utf8) + body
        return be(UInt32(body.count)) + typed + be(crc32(typed))
    }
    // every row: a filter byte and the pixels, all zero — so the stream's Adler-32 is (count mod 65521) << 16 | 1
    let raw = Data(count: (1 + (side + 7) / 8) * side)
    let deflated = try! (raw as NSData).compressed(using: .zlib) as Data
    let zlib: [UInt8] = [0x78, 0x01] + [UInt8](deflated) + be((UInt32(raw.count % 65521) << 16) | 1)
    var png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    png += chunk("IHDR", be(UInt32(side)) + be(UInt32(side)) + [1, 0, 0, 0, 0])
    png += chunk("IDAT", zlib)
    png += chunk("IEND", [])
    return Data(png)
}

/// A camera RAW file: a minimal DNG (TIFF with `DNGVersion`, photometric LinearRaw, uncompressed 16-bit RGB, a colour matrix and a
/// neutral white balance) of `width` × `height` pixels — a gradient, so a decode that worked is not one flat colour. ImageIO reads it
/// as `com.adobe.raw-image` through its RAW pipeline, the path a photo from a camera takes.
func galleryDNG(width w: Int, height h: Int) -> Data {
    func u16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
    func u32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)] }
    var pixels = [UInt8]()
    pixels.reserveCapacity(w * h * 6)
    for y in 0..<h {
        for x in 0..<w { pixels += u16(UInt16(x * 65535 / max(1, w - 1))) + u16(UInt16(y * 65535 / max(1, h - 1))) + u16(32768) }
    }
    // XYZ (D65) → camera = the sRGB matrix, as signed rationals over 10,000; white balance neutral
    var matrix: [UInt8] = []
    for v in [3.2406, -1.5372, -0.4986, -0.9689, 1.8758, 0.0415, 0.0557, -0.2040, 1.0570] {
        matrix += u32(UInt32(bitPattern: Int32((v * 10000).rounded()))) + u32(10000)
    }
    let model = Array("Fixture Camera".utf8) + [0]
    let (byte, ascii, short, long, rational, srational): (UInt16, UInt16, UInt16, UInt16, UInt16, UInt16) = (1, 2, 3, 4, 5, 10)
    // (tag, type, count, value) in ascending tag order; 273 (StripOffsets) is filled in below
    let tags: [(UInt16, UInt16, Int, [UInt8])] = [
        (254, long, 1, u32(0)), (256, long, 1, u32(UInt32(w))), (257, long, 1, u32(UInt32(h))), (258, short, 3, u16(16) + u16(16) + u16(16)),
        (259, short, 1, u16(1)), (262, short, 1, u16(34892)), (272, ascii, model.count, model), (273, long, 1, []), (274, short, 1, u16(1)),
        (277, short, 1, u16(3)), (278, long, 1, u32(UInt32(h))), (279, long, 1, u32(UInt32(pixels.count))), (284, short, 1, u16(1)),
        (50706, byte, 4, [1, 4, 0, 0]), (50707, byte, 4, [1, 1, 0, 0]), (50708, ascii, model.count, model),
        (50717, long, 3, u32(65535) + u32(65535) + u32(65535)), (50721, srational, 9, matrix),
        (50728, rational, 3, u32(1) + u32(1) + u32(1) + u32(1) + u32(1) + u32(1)), (50778, short, 1, u16(21)),
    ]
    let extraStart = 8 + 2 + tags.count * 12 + 4
    let pixelOffset = extraStart + tags.reduce(0) { $0 + ($1.3.count > 4 ? ($1.3.count + 1) & ~1 : 0) }
    var entries: [UInt8] = [], extra: [UInt8] = []
    for (tag, type, count, raw) in tags {
        let value = tag == 273 ? u32(UInt32(pixelOffset)) : raw
        entries += u16(tag) + u16(type) + u32(UInt32(count))
        if value.count <= 4 {
            entries += value + [UInt8](repeating: 0, count: 4 - value.count)
        } else {
            entries += u32(UInt32(extraStart + extra.count))
            extra += value
            if extra.count % 2 == 1 { extra.append(0) }
        }
    }
    return Data([0x49, 0x49, 42, 0] + u32(8) + u16(UInt16(tags.count)) + entries + u32(0) + extra + pixels)
}

extension SuperExplorerApp {
    func gallery() async throws -> JSONValue { try await state().feature("gallery") }

    /// Poll until `predicate` holds for the gallery's state.
    func waitForGallery(timeout: TimeInterval = 8, interval: Duration = .milliseconds(50), _ description: String, _ predicate: @Sendable (JSONValue) -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        var last: JSONValue = .null
        while true {
            last = try await gallery()
            if predicate(last) { return }
            if Date() > deadline { throw E2EError.timeout("\(description) (\(timeout)s). Gallery: \(last.description.prefix(900))") }
            try await Task.sleep(for: interval)
        }
    }
}

/// One strip tile as `state.features.gallery.tiles` reports it.
struct GalleryTile {
    let json: JSONValue
    var name: String { json["name"].string ?? "" }
    var path: String { json["path"].string ?? "" }
    var selected: Bool { json["selected"].bool ?? false }
    var dimmed: Bool { json["dimmed"].bool ?? false }
    var hasThumbnail: Bool { json["hasThumbnail"].bool ?? false }
}

extension JSONValue {
    var galleryTiles: [GalleryTile] { self["tiles"].array.map(GalleryTile.init(json:)) }
    var previewPath: String { self["preview"]["path"].string ?? "" }
    var previewContent: String { self["preview"]["content"].string ?? "" }
    var previewSize: CGSize { CGSize(width: self["preview"]["frameWidth"].double ?? 0, height: self["preview"]["frameHeight"].double ?? 0) }
    var previewAspect: Double { previewSize.height > 0 ? previewSize.width / previewSize.height : 0 }
    var captionName: String { self["caption"]["name"].string ?? "" }
    var captionDetail: String { self["caption"]["detail"].string ?? "" }
    var centerError: Double { self["centerError"].double ?? 9999 }
}

@Suite("V3 · Gallery view", .serialized)
struct GalleryViewTests {
    /// A folder of pictures of every shape, a PDF, some text, folders.
    static func tree() -> [String: Fixture.Node] {
        var tree: [String: Fixture.Node] = [:]
        tree["01-sunrise.png"] = .data(makePNG(width: 1200, height: 800))
        tree["02-portrait.png"] = .data(makePNG(width: 600, height: 900))
        tree["03-panorama.png"] = .data(makePNG(width: 2400, height: 600))
        tree["04-small.png"] = .data(makePNG(width: 160, height: 100))
        tree["05-upright.jpg"] = .data(galleryJPEG(width: 900, height: 600, orientation: 6))
        tree["06-report.pdf"] = .data(galleryPDF(title: "Report"))
        tree["07-notes.md"] = "# Notes\n\nsome text\n"
        tree["08-mystery.xyz123"] = "PK"
        tree["09-Archive/a.txt"] = "x"
        tree["09-Archive/b.txt"] = "x"
        tree["09-Archive/c.txt"] = "x"
        tree["10-Empty"] = .folder
        return tree
    }

    static let names = ["01-sunrise.png", "02-portrait.png", "03-panorama.png", "04-small.png", "05-upright.jpg", "06-report.pdf", "07-notes.md", "08-mystery.xyz123", "09-Archive", "10-Empty"]

    static func entry(_ fx: Fixture, _ name: String) -> String { "entry:\(fx.path(name))" }

    /// Switch the (only) pane to the gallery the way a user does, with the toolbar's view switch.
    static func showGallery(_ app: SuperExplorerApp, expecting count: Int) async throws {
        try await app.click(label: "Gallery", role: "AXRadioButton")
        try await app.waitUntil("the pane shows the gallery") { $0.pane.viewMode == "gallery" }
        try await app.waitForGallery("the strip shows \(count) entries") { $0["entries"].int == count }
    }

    /// Click a tile of the strip and wait until the preview shows it (and its picture, when it has one, has arrived) and the strip
    /// has brought it to the middle — a click's centring waits out the double-click interval, so the next click has to wait for it too.
    static func show(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String, content: String? = nil) async throws {
        try await app.click(identifier: entry(fx, name))
        try await app.waitForGallery("the preview shows \(name), centred") {
            $0.previewPath == fx.path(name) && (content == nil || $0.previewContent == content) && abs($0.centerError) <= 1
        }
    }

    /// Click (or ⌘ / ⇧-click) a tile and wait until the strip has settled: the item on show is in the middle.
    static func pick(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String, _ modifiers: [Modifier] = [], showing shown: String) async throws {
        try await app.click(identifier: entry(fx, name), modifiers: modifiers)
        try await app.waitForGallery("\(shown) is on show and centred after clicking \(name)") { $0.previewPath == fx.path(shown) && abs($0.centerError) <= 1 }
    }

    /// Select `name` the way a user reaches a tile that is not on screen: step with → / ← until it is the selection and on show.
    static func step(to name: String, _ app: SuperExplorerApp, _ fx: Fixture) async throws {
        let target = try #require(names.firstIndex(of: name))
        for _ in 0..<(names.count + 2) {
            guard let current = try await app.state().pane.selectedNames.first, let index = names.firstIndex(of: current) else { break }
            if index == target { break }
            try await app.key(index < target ? "right" : "left")
            try await app.waitUntil("stepped") { $0.pane.selectedNames.first != current }
        }
        try await app.waitForGallery("\(name) is on show") { $0.previewPath == fx.path(name) }
    }

    // MARK: registration

    @Test("the view switch, View ▸ as Gallery and ⌘4 show the gallery; the strip is centred on the selected item")
    func registeredEverywhere() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // the view switch lists it, live (not a dimmed placeholder), after the others
            let segments = try await app.elements().filter { $0.role == "AXRadioButton" && ["Icons", "List", "Columns", "Gallery"].contains($0.label) }  // not SP1's layout switch
            #expect(segments.map(\.label).last == "Gallery", "the view switch: \(segments.map(\.label))")
            #expect(segments.last?.enabled == true)
            #expect(segments.last?.value == "0")

            // View ▸ as Gallery, with ⌘4 (Finder's), unticked in the list
            let menu = try await app.menu(["View", "as Gallery"], perform: false)
            #expect(menu.found && menu.enabled && !menu.checked)
            // Finder's block: as Icons ⌘1 · as List ⌘2 · as Columns ⌘3 · as Gallery ⌘4 in one group (`.view(10, order: 1…4)`), the gallery last of it
            let viewMenu = try #require(try await app.state().menu("View")).items
            let at = try #require(viewMenu.firstIndex { $0.title == "as Gallery" })
            #expect(viewMenu[at].key == "cmd+4")
            #expect(at + 1 == viewMenu.count || viewMenu[at + 1].isSeparator, "as Gallery ends the views' group")
            let group = viewMenu[..<at].reversed().prefix { !$0.isSeparator }
            #expect(!group.isEmpty && group.allSatisfy { $0.title.hasPrefix("as ") }, "as Gallery sits with the other views: \(group.map(\.title))")
            #expect(try await app.key("cmd+4") == "menu", "⌘4 is a View-menu key equivalent")
            try await app.waitUntil("the gallery") { $0.pane.viewMode == "gallery" }
            try await app.waitForGallery("the strip") { $0["entries"].int == Self.names.count }
            #expect(try await app.menu(["View", "as Gallery"], perform: false).checked, "ticked while the pane shows the gallery")
            let els = try await app.elements()
            #expect(els.first { $0.role == "AXRadioButton" && $0.label == "Gallery" }?.value == "1", "Gallery is the selected view")

            // nothing was selected in the list: the first item is, as in Finder, and the strip is centred on it
            try await app.waitUntil("the first item is selected") { $0.pane.selectedNames == ["01-sunrise.png"] }
            try await app.waitForGallery("the preview shows the first item") { $0.previewPath == fx.path("01-sunrise.png") }
            let g = try await app.gallery()
            #expect(g.captionName == "01-sunrise.png")
            #expect(abs(g.centerError) <= 1, "the selected tile is in the middle of the strip: \(g.centerError)")

            // back to the list and the other views
            try await app.click(label: "List", role: "AXRadioButton")
            try await app.waitUntil("the list") { $0.pane.viewMode == "list" }
            #expect(try await app.menu(["View", "as Gallery"], perform: false).checked == false)
            try await app.click(label: "Icons", role: "AXRadioButton")
            try await app.waitUntil("icons") { $0.pane.viewMode == "icon" }
            try await app.key("cmd+4")
            try await app.waitUntil("⌘4 from icons") { $0.pane.viewMode == "gallery" }
            #expect(try await app.state().pane.selectedNames == ["01-sunrise.png"], "the selection came along")
        }
    }

    // MARK: the preview

    @Test("pictures keep their shape, small ones are not blown up, a rotated JPEG is turned, a PDF shows its page, a folder its icon and its item count")
    func previewContent() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.showGallery(app, expecting: Self.names.count)

            // a landscape picture: its own proportions (1200 × 800 = 1.5), drawn as a picture decoded for this size
            try await app.waitForGallery("the first picture arrives") { $0.previewContent == "picture" }
            var g = try await app.gallery()
            #expect(abs(g.previewAspect - 1.5) < 0.02, "1200 × 800 is 3 : 2, drawn \(g.previewSize)")
            #expect(g.captionName == "01-sunrise.png")
            #expect(g.captionDetail.hasPrefix("PNG image · "), "the kind and the size: \(g.captionDetail)")
            let pixels = try #require(g["preview"]["pixels"].array.compactMap(\.int) as [Int]?)
            #expect(pixels.max() ?? 0 <= 1200, "decoded for the size it is drawn at, never larger than the file")
            let box = g["preview"]["box"].array.compactMap(\.double)
            #expect(g.previewSize.height <= box[1] + 1 && g.previewSize.width <= box[0] + 1, "inside the area")

            // portrait, panorama
            try await Self.show(app, fx, "02-portrait.png", content: "picture")
            g = try await app.gallery()
            #expect(abs(g.previewAspect - 600.0 / 900.0) < 0.02, "600 × 900, drawn \(g.previewSize)")
            try await Self.show(app, fx, "03-panorama.png", content: "picture")
            g = try await app.gallery()
            #expect(abs(g.previewAspect - 4.0) < 0.05, "2400 × 600, drawn \(g.previewSize)")

            // a small picture stays small: one point per pixel at most
            try await Self.show(app, fx, "04-small.png", content: "picture")
            g = try await app.gallery()
            #expect(g.previewSize == CGSize(width: 160, height: 100), "160 × 100 is not blown up: \(g.previewSize)")

            // a camera's JPEG: stored 900 × 600 with orientation 6, shown upright (600 × 900)
            try await Self.show(app, fx, "05-upright.jpg", content: "picture")
            g = try await app.gallery()
            #expect(abs(g.previewAspect - 600.0 / 900.0) < 0.02, "turned upright by its EXIF orientation: \(g.previewSize)")
            let upright = g["preview"]["pixels"].array.compactMap(\.double)
            #expect(upright.count == 2 && abs(upright[0] / upright[1] - 600.0 / 900.0) < 0.02, "the decoded pixels are turned upright too, not just the frame: \(upright)")
            #expect(g.captionDetail.hasPrefix("JPEG image · "), "\(g.captionDetail)")

            // a document: Quick Look's rendering of its first page, a page's proportions
            try await Self.show(app, fx, "06-report.pdf", content: "quicklook")
            g = try await app.gallery()
            #expect(abs(g.previewAspect - 612.0 / 792.0) < 0.03, "a letter page, drawn \(g.previewSize)")
            #expect(g.captionDetail.hasPrefix("PDF document · "), "\(g.captionDetail)")

            // a file nothing can draw: its big icon, and its kind and size
            try await Self.step(to: "08-mystery.xyz123", app, fx)
            try await app.waitForGallery("the unknown file's big icon") { $0.previewContent == "icon" }
            g = try await app.gallery()
            #expect(g.captionName == "08-mystery.xyz123")
            #expect(g.captionDetail.hasSuffix(" · 2 bytes"), "\(g.captionDetail)")

            // a folder: its big icon, its name and how many items it holds
            try await Self.step(to: "09-Archive", app, fx)
            try await app.waitForGallery("the folder's big icon") { $0.previewContent == "icon" }
            try await app.waitForGallery("the item count arrives") { $0.captionDetail == "Folder · 3 items" }
            #expect(try await app.gallery().previewSize.width >= 128, "a big icon")
            try await Self.show(app, fx, "10-Empty", content: "icon")
            try await app.waitForGallery("an empty folder says so") { $0.captionDetail == "Folder · 0 items" }

            // VoiceOver: the preview is an image named after the item, the caption two texts
            let els = try await app.elements()
            let image = try #require(els.with(identifier: "gallery.preview"))
            #expect(image.role == "AXImage" && image.label == "10-Empty", "\(image)")
            #expect(els.text(identifier: "gallery.name") == "10-Empty")
            #expect(els.text(identifier: "gallery.detail") == "Folder · 0 items")
        }
    }

    // MARK: the strip

    @Test("← and → step through the items, ↑ and ↓ stay; the selected tile stays in the middle; the first key press needs no click")
    func steppingWithTheArrowKeys() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.key("cmd+4")
            try await app.waitForGallery("the gallery") { $0["entries"].int == Self.names.count && $0.previewPath == fx.path("01-sunrise.png") }

            for (step, name) in Self.names.enumerated().dropFirst().prefix(5) {
                try await app.key("right")
                try await app.waitUntil("→ selects \(name)") { $0.pane.selectedNames == [name] }
                try await app.waitForGallery("the preview and the strip follow to \(name) (step \(step))") {
                    $0.previewPath == fx.path(name) && abs($0.centerError) <= 1 && $0.captionName == name
                }
            }
            try await app.key("left")
            try await app.waitUntil("← goes back") { $0.pane.selectedNames == [Self.names[4]] }
            try await app.waitForGallery("the preview is back") { $0.previewPath == fx.path(Self.names[4]) && abs($0.centerError) <= 1 }
            // ↑ and ↓ have nowhere to go in a row
            try await app.key("up")
            try await app.key("down")
            #expect(try await app.state().pane.selectedNames == [Self.names[4]])

            // the ends: the first and the last item sit in the middle too
            for _ in 0..<10 { try await app.key("left") }
            try await app.waitUntil("the first item") { $0.pane.selectedNames == [Self.names[0]] }
            try await app.waitForGallery("centred at the start") { abs($0.centerError) <= 1 && $0["stripOffset"].double == 0 }
            for _ in 0..<12 { try await app.key("right") }
            try await app.waitUntil("the last item") { $0.pane.selectedNames == [Self.names.last!] }
            try await app.waitForGallery("centred at the end") { abs($0.centerError) <= 1 && $0.previewPath == fx.path(Self.names.last!) }
        }
    }

    @Test("clicking a tile shows it big and brings it to the middle; with several selected the strip shows them all and the preview the one last clicked")
    func clickingAndSeveralSelected() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.showGallery(app, expecting: Self.names.count)
            try await Self.show(app, fx, "03-panorama.png", content: "picture")
            try await app.waitUntil("one selected") { $0.pane.selectedNames == ["03-panorama.png"] }
            #expect(try await app.element(identifier: Self.entry(fx, "03-panorama.png"))?.selected == true, "the tile reports itself selected")
            // a press on a tile dragged across the next two selects no range: the icon grid's rubber band has no place in one row
            let from = try #require(try await app.element(identifier: Self.entry(fx, "03-panorama.png")))
            let to = try #require(try await app.element(identifier: Self.entry(fx, "05-upright.jpg")))
            try await app.drag(fromX: from.frame.midX, fromY: from.frame.midY, toX: to.frame.midX, toY: to.frame.midY, steps: 12)
            try await app.waitForGallery("the strip settled after the drag") { abs($0.centerError) <= 1 }
            #expect(try await app.state().pane.selectedNames == ["03-panorama.png"], "a drag across tiles is no rubber band")

            // ⌘-click adds: three tiles selected, the preview is the last one clicked
            try await Self.pick(app, fx, "01-sunrise.png", [.cmd], showing: "01-sunrise.png")
            try await Self.pick(app, fx, "05-upright.jpg", [.cmd], showing: "05-upright.jpg")
            try await app.waitUntil("three selected") { Set($0.pane.selectedNames) == ["01-sunrise.png", "03-panorama.png", "05-upright.jpg"] }
            var g = try await app.gallery()
            #expect(Set(g.galleryTiles.filter(\.selected).map(\.name)) == ["01-sunrise.png", "03-panorama.png", "05-upright.jpg"], "the strip shows the selection")
            #expect(g.captionName == "05-upright.jpg")
            #expect(try await app.element(identifier: Self.entry(fx, "01-sunrise.png"))?.selected == true)
            // ⇧↑ / ⇧↓ have nowhere to go in one row: the selection stays as it is (the icon grid's would turn it into a range)
            try await app.key("shift+up")
            try await app.key("shift+down")
            try await app.key("up")
            #expect(Set(try await app.state().pane.selectedNames) == ["01-sunrise.png", "03-panorama.png", "05-upright.jpg"], "↑ / ↓ leave the selection alone")
            #expect(try await app.gallery().previewPath == fx.path("05-upright.jpg"))

            // ⌘-click on a selected one takes it out; the preview moves to the last one left
            try await app.click(identifier: Self.entry(fx, "05-upright.jpg"), modifiers: [.cmd])
            try await app.waitUntil("two selected") { Set($0.pane.selectedNames) == ["01-sunrise.png", "03-panorama.png"] }
            try await app.waitForGallery("the preview moved to a selected item") { $0.previewPath == fx.path("03-panorama.png") && abs($0.centerError) <= 1 }

            // ⇧-click selects the range from the last plain click; the preview shows where it ended
            try await Self.show(app, fx, "02-portrait.png")
            try await Self.pick(app, fx, "06-report.pdf", [.shift], showing: "06-report.pdf")
            try await app.waitUntil("a range") { Set($0.pane.selectedNames) == Set(Self.names[1...5]) }
            g = try await app.gallery()
            #expect(g.galleryTiles.filter(\.selected).count == 5)

            // ⇧ + → extends from the anchor, and the preview follows
            try await app.key("shift+right")
            try await app.waitUntil("⇧→") { Set($0.pane.selectedNames) == Set(Self.names[1...6]) }
            try await app.waitForGallery("the preview follows ⇧→") { $0.previewPath == fx.path("07-notes.md") && abs($0.centerError) <= 1 }

            // ⌘A selects everything; a plain click on one of several collapses to it
            try await app.key("cmd+a")
            try await app.waitUntil("everything") { $0.pane.selectedNames.count == Self.names.count }
            try await app.waitForGallery("all tiles are selected") { $0.galleryTiles.allSatisfy(\.selected) }
            try await Self.show(app, fx, "08-mystery.xyz123")
            try await app.waitUntil("collapsed to the clicked one") { $0.pane.selectedNames == ["08-mystery.xyz123"] }

            // the selection the list had is what the gallery shows when it opens: the last of it
            try await app.click(label: "List", role: "AXRadioButton")
            try await app.waitUntil("list") { $0.pane.viewMode == "list" }
            try await app.click(identifier: Self.entry(fx, "02-portrait.png"))
            try await app.click(identifier: Self.entry(fx, "03-panorama.png"), modifiers: [.cmd])
            try await app.key("cmd+4")
            try await app.waitForGallery("the gallery shows a selection the list made") { $0.previewPath == fx.path("03-panorama.png") && $0.galleryTiles.filter(\.selected).count == 2 && abs($0.centerError) <= 1 }
        }
    }

    // MARK: open, rename, cut

    @Test("double-click and ⌘↓ open (a file with its app, a folder in the gallery); Return renames under the preview")
    func openAndRename() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.showGallery(app, expecting: Self.names.count)

            // a double-click on a tile opens it (the strip does not move under the pointer between the two clicks)
            try await Self.step(to: "07-notes.md", app, fx)
            try await app.waitForGallery("centred") { abs($0.centerError) <= 1 }
            // (a picture opens in the viewer window since X17 — the viewer's own suite covers that; here it is a PDF that goes to its app)
            try await app.doubleClick(identifier: Self.entry(fx, "06-report.pdf"))
            try await app.waitUntil("the file was opened") { $0.opened == [fx.path("06-report.pdf")] }
            #expect(try await app.state().pane.path == fx.path, "a file does not navigate")
            #expect(try await app.state().pane.selectedNames == ["06-report.pdf"])
            try await app.waitForGallery("and it moved to the middle") { $0.previewPath == fx.path("06-report.pdf") && abs($0.centerError) <= 1 }

            // ⌘↓ opens the one on show
            try await Self.show(app, fx, "07-notes.md")
            try await app.key("cmd+down")
            try await app.waitUntil("⌘↓ opened the file") { $0.opened.contains(fx.path("07-notes.md")) }

            // Return renames: the name under the preview becomes a field with the name (not the extension) selected
            try await Self.show(app, fx, "04-small.png")
            try await app.key("return")
            try await app.waitUntil("the name is being edited") { $0.feature("fileops")["rename"]["path"].string == fx.path("04-small.png") }
            let rename = try await app.state().feature("fileops")["rename"]
            #expect(rename["text"].string == "04-small.png" && rename["selectionLength"].int == "04-small".count, "the base name is selected: \(rename)")
            #expect(try await app.element(identifier: "rename.field") != nil)
            try await app.type("tiny")
            try await app.key("return")
            try await app.waitUntil("renamed, still selected") { $0.pane.selectedNames == ["tiny.png"] && $0.feature("fileops")["rename"].isNull }
            try await app.waitForGallery("the preview and the caption show the new name") { $0.previewPath == fx.path("tiny.png") && $0.captionName == "tiny.png" }
            #expect(FileManager.default.fileExists(atPath: fx.path("tiny.png")))
            // the keyboard went back to the strip: ← steps on (tiny.png sorts last now)
            try await app.key("left")
            try await app.waitUntil("← works after the rename") { $0.pane.selectedNames == ["10-Empty"] }

            // Esc cancels
            try await Self.step(to: "07-notes.md", app, fx)
            try await app.key("return")
            try await app.waitUntil("editing again") { $0.feature("fileops")["rename"]["path"].string == fx.path("07-notes.md") }
            try await app.type("zzz")
            try await app.key("escape")
            try await app.waitUntil("cancelled") { $0.feature("fileops")["rename"].isNull }
            #expect(FileManager.default.fileExists(atPath: fx.path("07-notes.md")))
            #expect(try await app.gallery().captionName == "07-notes.md")

            // a folder opens in the gallery (⌘↓), and Up leaves it selected
            try await Self.step(to: "09-Archive", app, fx)
            try await app.key("cmd+down")
            try await app.waitUntil("in Archive") { $0.pane.path == fx.path("09-Archive") }
            try await app.waitForGallery("Archive's strip") { $0["entries"].int == 3 }
            #expect(try await app.state().pane.viewMode == "gallery", "still the gallery inside the folder")
            try await app.waitUntil("the first item is selected") { $0.pane.selectedNames == ["a.txt"] }
            try await app.key("cmd+up")
            try await app.waitUntil("back, with Archive selected") { $0.pane.path == fx.path && $0.pane.selectedNames == ["09-Archive"] }
            try await app.waitForGallery("and shown, centred") { $0.previewPath == fx.path("09-Archive") && abs($0.centerError) <= 1 }
        }
    }

    @Test("⌘X fades the cut item's tile and the preview until it is pasted")
    func cutIsFaded() async throws {
        let fx = try Fixture.make(["Dest": .folder, "a.png": .data(makePNG(width: 400, height: 300)), "b.png": .data(makePNG(width: 400, height: 300))])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.showGallery(app, expecting: 3)
            try await Self.show(app, fx, "a.png", content: "picture")
            try await app.key("cmd+x")
            try await app.waitForGallery("the tile and the preview of a.png are faded, b.png's tile is not") { g in
                g["preview"]["dimmed"].bool == true && g.galleryTiles.filter(\.dimmed).map(\.name) == ["a.png"]
            }
            // another item on show is not faded
            try await Self.show(app, fx, "b.png", content: "picture")
            #expect(try await app.gallery()["preview"]["dimmed"].bool == false)
            // pasting a.png into Dest moves it: its tile leaves this folder
            try await Self.show(app, fx, "Dest")
            try await app.key("cmd+down")
            try await app.waitUntil("in Dest") { $0.pane.path == fx.path("Dest") }
            try await app.key("cmd+v")
            try await app.waitForGallery("a.png arrived, not faded") { g in
                g.galleryTiles.contains { $0.name == "a.png" && !$0.dimmed } && g["preview"]["dimmed"].bool == false
            }
        }
    }

    // MARK: live updates

    @Test("files that appear and vanish are followed: the strip, the preview and the centring")
    func liveUpdates() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.showGallery(app, expecting: Self.names.count)
            try await Self.show(app, fx, "03-panorama.png", content: "picture")
            try await app.waitForGallery("centred") { abs($0.centerError) <= 1 }

            // a new picture arrives before the one on show: the strip has one more tile, the preview stays, the tile stays in the middle
            try fx.create("00-new.png", .data(makePNG(width: 500, height: 500)))
            try await app.waitForGallery("the new file is in the strip") { $0["entries"].int == Self.names.count + 1 }
            try await app.waitForGallery("the item on show is still centred") { $0.previewPath == fx.path("03-panorama.png") && abs($0.centerError) <= 1 }
            #expect(try await app.state().pane.selectedNames == ["03-panorama.png"])

            // the item on show is edited: a new picture of it (a different shape)
            try fx.create("03-panorama.png", .data(makePNG(width: 800, height: 800)))
            try await app.waitForGallery("the new picture is shown") { abs($0.previewAspect - 1.0) < 0.02 && $0.previewPath == fx.path("03-panorama.png") }

            // the item on show is deleted from outside: the one that took its place is selected and shown
            try fx.remove("03-panorama.png")
            try await app.waitForGallery("the next item is on show, centred") { $0.previewPath == fx.path("04-small.png") && abs($0.centerError) <= 1 }
            try await app.waitUntil("and selected") { $0.pane.selectedNames == ["04-small.png"] }
            #expect(try await app.gallery()["entries"].int == Self.names.count)
        }
    }

    @Test("the view is remembered per folder: a folder chosen as gallery opens as gallery, one chosen as a list stays a list")
    func rememberedPerFolder() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.showGallery(app, expecting: Self.names.count)
            try await Self.step(to: "09-Archive", app, fx)
            try await app.key("cmd+down")
            try await app.waitUntil("in Archive") { $0.pane.path == fx.path("09-Archive") }
            // Archive was never given a view: it keeps the gallery. Choose a list for it.
            try await app.click(label: "List", role: "AXRadioButton")
            try await app.waitUntil("Archive is a list") { $0.pane.viewMode == "list" }
            try await app.key("cmd+up")
            try await app.waitUntil("the parent is a gallery again, by itself") { $0.pane.path == fx.path && $0.pane.viewMode == "gallery" }
            try await app.key("cmd+down")  // Archive is still selected (Up left it so)
            try await app.waitUntil("Archive is a list again, by itself") { $0.pane.path == fx.path("09-Archive") && $0.pane.viewMode == "list" }
        }
    }

    // MARK: big folders, fast stepping

    @Test("stepping quickly through a folder cancels the pictures it passed: only the one it stops on, and its neighbours, are decoded")
    func fastSteppingCancelsTheLoads() async throws {
        var tree: [String: Fixture.Node] = [:]
        for i in 0..<60 { tree[String(format: "p-%03d.png", i)] = .data(makePNG(width: 900 + i, height: 600)) }
        let fx = try Fixture.make(tree)
        defer { fx.delete() }
        // every decode waits 400 ms first (cancellably), so a picture that is stepped past is still waiting when the next key arrives
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_GALLERY_DELAY_MS": "400"]) { app in
            try await app.key("cmd+4")
            try await app.waitForGallery(timeout: 20, "the first picture arrives") { $0.previewContent == "picture" && $0["entries"].int == 60 }
            let before = try await app.gallery()["loader"]
            for _ in 0..<25 { try await app.key("right") }
            try await app.waitUntil("25 steps") { $0.pane.selectedNames == ["p-025.png"] }
            try await app.waitForGallery(timeout: 20, "the last picture is shown") { $0.previewPath == fx.path("p-025.png") && $0.previewContent == "picture" }
            // let the neighbour prefetch settle, then count
            try await Task.sleep(for: .seconds(1.5))
            let g = try await app.gallery()
            let stats = g["loader"]
            let requests = (stats["requests"].int ?? 0) - (before["requests"].int ?? 0)
            let cancelled = (stats["cancelled"].int ?? 0) - (before["cancelled"].int ?? 0)
            let decoded = (stats["decoded"].int ?? 0) - (before["decoded"].int ?? 0)
            print("V3-BENCH fast stepping: 25 steps → \(requests) requests, \(cancelled) cancelled, \(decoded) decoded, peak in flight \(stats["peakInFlight"])")
            #expect(cancelled >= 10, "the pictures stepped past were cancelled before they decoded: \(stats)")
            #expect(decoded <= 8, "only the one it stopped on (and its neighbours) were decoded, not all 25: \(stats)")
            #expect((stats["peakInFlight"].int ?? 99) <= 2, "never more than two decodes at once: \(stats)")
            #expect(abs(g.centerError) <= 1)
        }
    }

    @Test("a folder of 5,000 images opens at once, the strip has only the tiles on screen, and it scrolls without dropping frames")
    func fiveThousandImagesScrollSmoothly() async throws {
        let pictures = (0..<20).map { makePNG(width: 120 + $0 * 4, height: 80 + ($0 % 5) * 8) }
        var tree: [String: Fixture.Node] = [:]
        for i in 0..<5000 { tree[String(format: "photo-%04d.png", i)] = .data(pictures[i % pictures.count]) }
        let fx = try Fixture.make(tree)
        defer { fx.delete() }
        // the strip is 390,000 points long: a very fast flick (20,000 points a second, 250 tiles a second) crosses it in about 20 s
        let speed = ProcessInfo.processInfo.environment["SE_GALLERY_BENCH_SPEED"] ?? "20000"
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_GALLERY_BENCH_SPEED": speed]) { app in
            let opened = Date()
            try await app.key("cmd+4")
            try await app.waitForGallery(timeout: 30, "the first screen has thumbnails and the picture") {
                $0["entries"].int == 5000 && $0["tilesWithThumbnail"].int ?? 0 >= 8 && $0.previewContent == "picture"
            }
            let firstScreen = Date().timeIntervalSince(opened)
            let early = try await app.gallery()
            #expect((early["visibleTiles"].int ?? 9999) < 60, "the strip is windowed: only the tiles on screen exist, got \(early["visibleTiles"])")
            let thumbsEarly = try await app.state().feature("thumbnails")
            #expect((thumbsEarly["requests"].int ?? 0) < 200, "nothing was asked for beyond the screen: \(thumbsEarly["requests"])")

            #expect(try await app.command("gallery.bench-scroll"))
            try await Task.sleep(for: .seconds(5))
            try await app.waitForGallery(timeout: 120, interval: .seconds(1), "the scroll reached the end") { $0["bench"]["running"].bool == false }
            let g = try await app.gallery()
            let bench = g["bench"]
            let thumbs = try await app.state().feature("thumbnails")
            let frames = bench["frames"].int ?? 0
            let dropped = bench["droppedFrames"].int ?? 0
            print("""
                V3-BENCH 5,000 images · first screen with thumbnails and the big picture after \(String(format: "%.2f", firstScreen)) s
                V3-BENCH strip scroll (\(bench["source"].string ?? "?")): \(frames) frames in \(String(format: "%.1f", bench["seconds"].double ?? 0)) s, dropped \(dropped) (\(String(format: "%.1f", Double(dropped) * 100 / Double(max(frames, 1)))) %), \
                interval p50 \(String(format: "%.1f", bench["p50Ms"].double ?? 0)) ms p95 \(String(format: "%.1f", bench["p95Ms"].double ?? 0)) ms max \(String(format: "%.1f", bench["maxIntervalMs"].double ?? 0)) ms (display \(String(format: "%.1f", bench["nominalMs"].double ?? 0)) ms)
                V3-BENCH thumbnails: \(thumbs.description)
                V3-BENCH big-preview loader: \(g["loader"].description)
                """)
            #expect(frames > 100, "the scroll ran: \(bench)")
            let hitches = bench["hitches"].int ?? 0
            #expect((bench["p50Ms"].double ?? 999) < 33, "the typical frame gap stays under two 60 Hz frames: \(bench)")
            #expect(Double(hitches) / Double(max(frames, 1)) < 0.03, "fewer than 3 % of the gaps exceed 50 ms: \(bench)")
            #expect((bench["maxIntervalMs"].double ?? 0) < 400, "no single hitch over 0.4 s: \(bench)")
            #expect((thumbs["peakInFlight"].int ?? 99) <= 8)
            // scrolling the strip never touches the big preview: it still shows the item it showed, and decoded nothing new
            #expect(g.previewPath == fx.path("photo-0000.png"))
            #expect((g["loader"]["requests"].int ?? 99) <= 3, "the strip scroll asked the big-picture loader for nothing: \(g["loader"])")
            // 5,000 tiles went past: the thumbnail cache has a cost limit, so memory does not grow with the folder
            let memory = g["residentMB"].double ?? 9999
            print("V3-BENCH memory after the scroll: \(Int(memory)) MB (thumbnail cache limit \(thumbs["cacheLimitMB"]) MB)")
            #expect(memory < 500, "memory stays bounded after scrolling past 5,000 images: \(memory) MB")
            #expect((thumbs["requests"].int ?? 99999) <= 5000 + 100, "each tile asked at most about once: \(thumbs)")

            // at the end the last tiles have their thumbnails; and a step from there goes on from the selection, not from where the strip was
            try await app.waitForGallery(timeout: 30, "the tiles at the end get thumbnails") { g in
                let tiles = g["tiles"].array
                return tiles.count >= 5 && tiles.suffix(5).allSatisfy { $0["hasThumbnail"].bool == true }
            }
            try await app.key("right")
            try await app.waitUntil("→ steps from the selection") { $0.pane.selectedNames == ["photo-0001.png"] }
            try await app.waitForGallery(timeout: 20, "and the strip comes back to it") { $0.previewPath == fx.path("photo-0001.png") && abs($0.centerError) <= 1 }
            try await Self.glassShot(app, "V3-gallery-5000")
        }
    }

    // MARK: how it looks

    @Test("a 20,000 × 20,000 picture costs no memory, HEIC, an animated GIF and a camera RAW show their picture, a press beside the tiles keeps the item on show, hidden files and an empty folder")
    func oddFilesAndEdges() async throws {
        let fx = try Fixture.make([
            "01-photo.heic": .data(galleryImage(.heic, width: 1600, height: 1200)),
            "02-anim.gif": .data(galleryImage(.gif, width: 400, height: 300, frames: 3)),
            "03-enormous.png": .data(galleryEnormousPNG(side: 20000)),
            "04-Empty": .folder,
            // small enough to fit the room the preview has UNDER the launcher bar (LB1): 600 × 400 needed 400 pt of it, and the bar takes ~18 pt
            "05-camera.dng": .data(galleryDNG(width: 480, height: 320)),
            ".secret.png": .data(makePNG(width: 300, height: 200)),
        ])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.showGallery(app, expecting: 5)
            // the strip is one row of tiles with the same room above and below them — also where scroll bars are always shown (a
            // scroll bar in the strip would take that room: the tiles would sit against its top edge)
            let geometry = try await app.gallery()
            #expect(geometry["clipHeight"].double == geometry["stripHeight"].double, "the strip has no scroll bar")
            let tile = try #require(geometry.galleryTiles.first)
            let above = tile.json["y"].double ?? -1, below = (geometry["stripHeight"].double ?? 0) - above - (tile.json["height"].double ?? 0)
            #expect(above == 8 && below == 8, "tiles are centred in the strip's height: \(above) above, \(below) below")

            // HEIC: decoded like any photo, its shape kept
            try await app.waitForGallery("the HEIC photo is on show as a picture") { $0.previewPath == fx.path("01-photo.heic") && $0.previewContent == "picture" }
            #expect(abs(try await app.gallery().previewAspect - 4.0 / 3.0) < 0.02)
            // an animated GIF: its first frame, at its own size
            try await app.key("right")
            try await app.waitForGallery("the GIF is on show as a picture") { $0.previewPath == fx.path("02-anim.gif") && $0.previewContent == "picture" }
            #expect(try await app.gallery().previewSize == CGSize(width: 400, height: 300))

            // the enormous picture: drawn by Quick Look in its own process — this one never holds 400 MB of pixels. (Stepping to the
            // GIF already asked for it: the neighbours are made ahead, so the memory is watched from before that on.)
            let before = try await app.gallery()["residentMB"].double ?? 0
            try await app.key("right")
            var peak = before
            var shown = ""
            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline {
                let g = try await app.gallery()
                peak = max(peak, g["residentMB"].double ?? 0)
                if g.previewPath == fx.path("03-enormous.png"), g["loader"]["inFlight"].int == 0, g.previewContent != "icon" || g["loader"]["noPicture"].int ?? 0 > 0 {
                    shown = g.previewContent
                    break
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            let loader = try await app.gallery()["loader"]
            print(String(format: "V3 enormous picture: shown as %@, memory %.0f MB before, %.0f MB at most; loader %@", shown, before, peak, loader.description))
            #expect(shown == "quicklook", "the enormous picture is Quick Look's to draw")
            #expect(peak < before + 150, "a 20,000 × 20,000 picture must not be decoded whole (400 MB): \(before) → \(peak) MB")
            #expect(try await app.gallery().captionName == "03-enormous.png")

            // a press beside the tiles (the strip's empty end) changes nothing: the item stays selected and on show
            let strip = try await app.gallery()
            let lastTileEnd = strip.galleryTiles.map { ($0.json["x"].double ?? 0) + ($0.json["width"].double ?? 0) }.max() ?? 0
            let stripElement = try #require(try await app.elements().first { $0.identifier == "entry:\(fx.path("03-enormous.png"))" })
            let stripWidth = strip["stripWidth"].double ?? 0
            #expect(lastTileEnd + 60 < stripWidth, "there is empty strip right of the last tile")
            // the selected tile is centred: its frame gives the strip's place in the window
            let emptyX = stripElement.frame.midX + (lastTileEnd + 60 - stripWidth / 2)
            try await app.click(x: emptyX, y: stripElement.frame.midY)
            try await Task.sleep(for: .milliseconds(300))
            #expect(try await app.state().pane.selectedNames == ["03-enormous.png"])
            #expect(try await app.gallery().previewPath == fx.path("03-enormous.png"))
            // …and the keyboard is still the strip's
            try await app.key("left")
            try await app.waitForGallery("← steps back to the GIF") { $0.previewPath == fx.path("02-anim.gif") && abs($0.centerError) <= 1 }

            // hidden files appear in the strip and leave it; the item on show stays on show, in the middle
            try await app.key("cmd+shift+.")
            try await app.waitForGallery("the hidden picture is in the strip") { $0["entries"].int == 6 && $0.galleryTiles.first?.name == ".secret.png" }
            try await app.waitForGallery("the GIF is still on show, centred") { $0.previewPath == fx.path("02-anim.gif") && abs($0.centerError) <= 1 }
            try await app.key("cmd+shift+.")
            try await app.waitForGallery("the hidden picture is gone again") { $0["entries"].int == 5 && $0.previewPath == fx.path("02-anim.gif") && abs($0.centerError) <= 1 }

            // an empty folder: no preview, no caption, the empty-folder line
            try await app.key("right"); try await app.key("right")
            try await app.waitForGallery("the empty folder is on show") { $0.previewPath == fx.path("04-Empty") && $0.captionDetail.hasPrefix("Folder") }
            try await app.key("cmd+down")
            try await app.waitUntil("inside the empty folder, still a gallery") { $0.pane.folderName == "04-Empty" && $0.pane.viewMode == "gallery" && $0.pane.loadState == "loaded" }
            try await app.waitForGallery("nothing on show") { $0["entries"].int == 0 && $0.previewContent == "none" && $0.captionName.isEmpty }
            try await app.waitForText(identifier: "list-message", equals: "This folder is empty")
            // ⌘↑ brings the folder back with the gallery intact
            try await app.key("cmd+up")
            try await app.waitForGallery("back, the folder selected") { $0["entries"].int == 5 && $0.previewPath == fx.path("04-Empty") }

            // a camera RAW (DNG): ImageIO's RAW pipeline draws it at the size on show, its shape kept
            try await app.key("right")
            try await app.waitForGallery("the RAW photo is on show as a picture") { $0.previewPath == fx.path("05-camera.dng") && $0.previewContent == "picture" }
            #expect(abs(try await app.gallery().previewAspect - 1.5) < 0.02)
            #expect(try await app.gallery().previewSize == CGSize(width: 480, height: 320), "a 480 × 320 RAW is drawn at its own size, not blown up")
        }
    }

    // MARK: Quick Look (Q1)

    @Test("Space opens Quick Look on the item on show, out of the big preview; → in the panel steps the gallery; several selected = those items", .needsAwakeDisplay)
    func quickLook() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.showGallery(app, expecting: Self.names.count)
            try await Self.show(app, fx, "02-portrait.png", content: "picture")
            // Space is the key router's (the strip has no type-to-select): the panel opens on the item on show
            #expect(try await app.key("space") == "router")
            try await app.waitUntil("Quick Look shows the portrait") { state in
                let ql = state.feature("quicklook")
                return ql["visible"].bool == true && ql["current"].string == fx.path("02-portrait.png") && ql["items"].strings == [fx.path("02-portrait.png")]
            }
            // the zoom grows out of the big preview's picture, not out of the 64 pt tile (window coordinates, top-left origin)
            let source = try await app.state().feature("quicklook")["source"]
            let (x, y, w, h) = (source["x"].double ?? -1, source["y"].double ?? -1, source["width"].double ?? 0, source["height"].double ?? 0)
            let picture = try #require(try await app.element(identifier: "gallery.preview"))
            #expect(w > 200 && h > 300, "the zoom starts at the big picture: \(w)×\(h)")
            #expect(abs(x - picture.frame.minX) <= 2 && abs(y - picture.frame.minY) <= 2 && abs(w - picture.frame.width) <= 2 && abs(h - picture.frame.height) <= 2,
                "zoom source \(x),\(y) \(w)×\(h) is the preview's picture \(picture.frame)")
            // → typed in the panel goes to the strip: the next item is selected and on show, and the panel follows
            #expect(try await app.command("quicklook.test.right"))
            try await app.waitUntil("→ in the panel selects the panorama") { $0.pane.selectedNames == ["03-panorama.png"] }
            try await app.waitForGallery("the gallery follows") { $0.previewPath == fx.path("03-panorama.png") && abs($0.centerError) <= 1 }
            try await app.waitUntil("the panel follows") { $0.feature("quicklook")["current"].string == fx.path("03-panorama.png") }
            // ↑ in the panel has nowhere to go in the strip
            #expect(try await app.command("quicklook.test.up"))
            try await Task.sleep(for: .milliseconds(300))
            #expect(try await app.state().pane.selectedNames == ["03-panorama.png"])
            #expect(try await app.command("quicklook.test.space"))
            try await app.waitUntil("the panel is closed") { $0.feature("quicklook")["visible"].bool != true }

            // several selected: the panel gets exactly those, in the folder's order
            try await Self.pick(app, fx, "06-report.pdf", [.cmd], showing: "06-report.pdf")
            _ = try await app.key("space")
            try await app.waitUntil("Quick Look has both items") { state in
                let ql = state.feature("quicklook")
                return ql["visible"].bool == true && ql["items"].strings == [fx.path("03-panorama.png"), fx.path("06-report.pdf")]
            }
            _ = try await app.key("space")
            try await app.waitUntil("the panel is closed again") { $0.feature("quicklook")["visible"].bool != true }
            #expect(Set(try await app.state().pane.selectedNames) == ["03-panorama.png", "06-report.pdf"], "closing the panel keeps the selection")
        }
    }

    /// A screenshot as the system draws the window (glass included). The in-process fallback is flat — no sidebar glass, no toolbar
    /// glyphs — so it fails the test unless `SE_ALLOW_FLAT_SCREENSHOTS=1` (a locked or sleeping display cannot be captured).
    static func glassShot(_ app: SuperExplorerApp, _ name: String) async throws {
        try await app.screenshot(name)
        let method = await app.lastScreenshotMethod
        let note = await app.lastScreenshotNote ?? ""
        #expect(
            method == .compositor || Display.flatScreenshotsAllowed,
            "\(name) was taken with \(String(describing: method)), not by the compositor: no Liquid Glass in it. \(note)")
    }

    @Test("screenshots: light and dark, a picture, several selected, a folder")
    func screenshots() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.showGallery(app, expecting: Self.names.count)
            try await Self.show(app, fx, "02-portrait.png", content: "picture")
            try await app.waitForGallery("thumbnails") { $0["tilesWithThumbnail"].int ?? 0 >= 5 }
            try await Self.glassShot(app, "V3-gallery")
            // a document and several selected
            try await Self.show(app, fx, "06-report.pdf", content: "quicklook")
            try await Self.pick(app, fx, "02-portrait.png", [.cmd], showing: "02-portrait.png")
            try await Self.pick(app, fx, "01-sunrise.png", [.cmd], showing: "01-sunrise.png")
            try await app.waitForGallery("three selected, the last clicked on show, centred") { $0.galleryTiles.filter(\.selected).count == 3 && $0.previewPath == fx.path("01-sunrise.png") && abs($0.centerError) <= 1 }
            try await Self.glassShot(app, "V3-gallery-several")
            // a folder: its big icon, "Folder · 3 items"
            try await Self.show(app, fx, "05-upright.jpg")
            try await Self.step(to: "09-Archive", app, fx)
            try await app.waitForGallery("the folder's icon, its count, centred") { $0.previewContent == "icon" && $0.captionDetail.contains("3 items") && abs($0.centerError) <= 1 }
            try await Self.glassShot(app, "V3-gallery-folder")
        }
        try await SuperExplorerApp.withApp(startPath: fx.path, appearance: .dark) { app in
            try await Self.showGallery(app, expecting: Self.names.count)
            try await Self.show(app, fx, "06-report.pdf", content: "quicklook")
            try await app.waitForGallery("thumbnails") { $0["tilesWithThumbnail"].int ?? 0 >= 5 }
            #expect(try await app.state().focusedWindow?.appearance.lowercased().contains("dark") == true)
            try await Self.glassShot(app, "V3-gallery-dark")
        }
    }
}
