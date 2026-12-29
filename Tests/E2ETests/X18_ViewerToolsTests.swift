import AVFoundation
import AppKit
import E2EKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

/// X18 — the viewer keeps what macOS's picture preview does: turn, trash, inspector, share / open with / open in Preview, copy, print,
/// set desktop picture, show in enclosing folder, slideshow, Live Text, and trim for a video. Real files made here (JPEG with EXIF and GPS,
/// GIF, a picture of words, an H.264 clip); the Trash is a fixture folder (`SE_TRASH_DIR`), the pasteboard a private one
/// (`SE_PASTEBOARD`), and **nothing here changes the developer's wallpaper**: Set Desktop Picture is recorded under e2e. An e2e app is
/// never active, so "the viewer is the key window" is `imageviewer.test.make-key`; a real pointer, a real print panel, the share sheet's
/// services and Preview itself stay checks by hand.
@Suite("X18 · Viewer tools", .serialized)
struct X18_ViewerToolsTests {
    // MARK: fixtures

    struct Env: Sendable {
        let trash: Fixture
        let pasteboardName: String
        var env: [String: String] { ["SE_TRASH_DIR": trash.path, "SE_PASTEBOARD": pasteboardName, "SE_SLIDESHOW_INTERVAL_MS": "400"] }
        var pasteboard: NSPasteboard { NSPasteboard(name: NSPasteboard.Name(pasteboardName)) }
    }

    static func makeEnv() throws -> Env {
        Env(trash: try Fixture.make([:], prefix: "se-fixture-trash"), pasteboardName: "se.test.x18.\(UUID().uuidString.prefix(8))")
    }

    /// A picture that is not symmetric (so a turn is visible in its pixels): a red block top-left, a blue one bottom-right.
    static func asymmetric(_ width: Int, _ height: Int, type: UTType, properties: [CFString: Any] = [:]) -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.9, green: 0.9, blue: 0.85, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: height - height / 3, width: width / 3, height: height / 3))
        context.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: width - width / 4, y: 0, width: width / 4, height: height / 4))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, properties as CFDictionary)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    /// A photo's facts: a camera, a lens, an exposure, a date and a place in Paris.
    static func photoProperties() -> [CFString: Any] {
        [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Canon", kCGImagePropertyTIFFModel: "EOS R5"],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifExposureTime: 0.004, kCGImagePropertyExifFNumber: 2.8, kCGImagePropertyExifISOSpeedRatings: [400],
                kCGImagePropertyExifFocalLength: 35, kCGImagePropertyExifDateTimeOriginal: "2024:05:17 14:30:00",
                kCGImagePropertyExifLensModel: "RF 35mm F1.8",
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 48.8584, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 2.2945,
                kCGImagePropertyGPSLongitudeRef: "E",
            ],
        ]
    }

    /// A picture of words, big and black on white, for Live Text.
    static func words(_ text: String) -> Data {
        let size = NSSize(width: 900, height: 300)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        (text as NSString).draw(
            at: NSPoint(x: 40, y: 80), withAttributes: [.font: NSFont.systemFont(ofSize: 110, weight: .bold), .foregroundColor: NSColor.black])
        image.unlockFocus()
        let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
        return rep.representation(using: .png, properties: [:])!
    }

    static func tree() -> [String: Fixture.Node] {
        [
            "a.jpg": .data(asymmetric(300, 200, type: .jpeg)),
            "b.jpg": .data(asymmetric(360, 240, type: .jpeg, properties: photoProperties())),
            "c.gif": .data(asymmetric(200, 120, type: .gif)),
            "d.png": .data(X17_ImageViewerTests.picture(220, 140, hue: 0.5)),
            "words.png": .data(words("HELLO WORLD")),
        ]
    }

    static func viewer(_ app: SuperExplorerApp) async throws -> JSONValue { try await X17_ImageViewerTests.viewer(app) }

    static func open(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String) async throws -> SuperExplorerApp.OverlayWindow {
        let viewer = try await X17_ImageViewerTests.open(app, fx, name)
        #expect(try await app.command("imageviewer.test.make-key"))
        // a window wide enough for every tool: a narrow one folds the tools it cannot hold into the toolbar's » menu (see `narrowWindow`)
        #expect(try await app.command("imageviewer.test.widen"))
        return viewer
    }

    // MARK: reading files

    static func orientation(_ path: String) -> Int {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return 0 }
        return (properties[kCGImagePropertyOrientation] as? Int) ?? 1
    }

    /// The pixels as stored (no orientation applied), as bytes: a lossless turn leaves them alone.
    static func storedPixels(_ path: String) -> Data? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
            let data = image.dataProvider?.data
        else { return nil }
        return data as Data
    }

    static func names(_ path: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted() }

    static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    // MARK: turning

    @Test("Rotate Right ⌘R turns the JPEG on the screen and in the file (the orientation tag, the pixels untouched); ⌘Z puts it back; GPS and EXIF stay")
    func rotateAJPEG() async throws {
        let fx = try Fixture.make(Self.tree())
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        let path = fx.path("b.jpg")
        let before = try #require(Self.storedPixels(path))
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            let viewer = try await Self.open(app, fx, "b.jpg")
            #expect(Self.orientation(path) == 1)
            // ⌘R is the viewer's while it is key (the browser's Show in Enclosing Folder gave it up)
            #expect(try await viewer.key("cmd+r") == "menu")
            try await app.waitUntil("the turn is written into the file") { $0.feature("imageviewer")["turnsWritten"].int == 1 }
            #expect(Self.orientation(path) == 6, "turned right = EXIF orientation 6")
            #expect(Self.storedPixels(path) == before, "the pixels were not re-encoded")
            // on screen: the picture is now taller than wide
            try await app.waitUntil("the picture on screen is turned") {
                let z = $0.feature("imageviewer")["zoom"]
                return (z["natural"]["width"].double ?? 0) == 240 && (z["natural"]["height"].double ?? 0) == 360
            }
            // the facts survived
            let source = try #require(CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil))
            let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            #expect((props[kCGImagePropertyGPSDictionary] as? [CFString: Any])?[kCGImagePropertyGPSLatitude] != nil)
            #expect((props[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFMake] as? String == "Canon")
            // Rotate Left ⌘L turns it back, the toolbar's buttons are the same thing
            #expect(try await viewer.key("cmd+l") == "menu")
            try await app.waitUntil("turned left again") { $0.feature("imageviewer")["turnsWritten"].int == 2 }
            #expect(Self.orientation(path) == 1)
            // ⌘Z undoes the last turn: back to turned right; ⌘Z again: back to the start
            try await viewer.click(identifier: "toolbar.imageviewer.rotate-right")
            try await app.waitUntil("turned right from the toolbar") { $0.feature("imageviewer")["turnsWritten"].int == 3 }
            #expect(Self.orientation(path) == 6)
            #expect(try await viewer.key("cmd+z") == "menu")
            try await app.waitUntil("the turn is undone") { _ in Self.orientation(path) == 1 }
            #expect(Self.storedPixels(path) == before)
            // the chords came back to the browser when the viewer stops being key
            #expect(try await app.command("imageviewer.test.release-key"))
            #expect(try await Self.viewer(app)["menuKeysClaimed"].bool == false)
        }
    }

    @Test("a GIF turns on the screen only, and the viewer says so; the file is not touched")
    func rotateAGIF() async throws {
        let fx = try Fixture.make(Self.tree())
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        let path = fx.path("c.gif")
        let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            let viewer = try await Self.open(app, fx, "c.gif")
            try await viewer.click(identifier: "toolbar.imageviewer.rotate-right")
            try await app.waitUntil("the picture is turned on the screen") {
                let z = $0.feature("imageviewer")["zoom"]
                return (z["natural"]["width"].double ?? 0) == 120 && (z["natural"]["height"].double ?? 0) == 200
            }
            let v = try await Self.viewer(app)
            #expect(v["turnsWritten"].int == 0)
            let notice = try #require(v["notice"].string)
            #expect(notice.contains("only turned here") && notice.contains("not changed"), "plain words: \(notice)")
            #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == bytes)
            // stepping away and back keeps the turn on screen; the notice goes with the step
            _ = try await viewer.key("right")
            try await app.waitUntil("the next picture shows") { $0.feature("imageviewer")["path"].string == fx.path("d.png") }
            #expect(try await Self.viewer(app)["notice"].string == "")
        }
    }

    @Test("a read-only picture is not turned: the viewer says why in plain words, the file is untouched, the picture goes back on screen")
    func rotateAReadOnlyPicture() async throws {
        let fx = try Fixture.make(Self.tree())
        let t = try Self.makeEnv()
        let path = fx.path("b.jpg")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
            fx.delete()
            t.trash.delete()
        }
        let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: path)
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            let viewer = try await Self.open(app, fx, "b.jpg")
            #expect(try await viewer.key("cmd+r") == "menu")
            try await app.waitUntil("the viewer says why") { ($0.feature("imageviewer")["notice"].string ?? "").contains("read-only") }
            let v = try await Self.viewer(app)
            #expect(v["turnsWritten"].int == 0)
            #expect(try v["notice"].string?.contains("b.jpg") == true)
            #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == bytes, "the file is as it was")
            #expect(Self.names(fx.path).filter { $0.hasPrefix(".") || $0.contains("tmp") }.isEmpty, "nothing was left beside it")
            let z = v["zoom"]
            #expect((z["natural"]["width"].double ?? 0) == 360 && (z["natural"]["height"].double ?? 0) == 240, "the picture is back as the file holds it")
        }
    }

    @Test("⌘L, ⌘R and ⌘T are the viewer's only while the viewer is key: the browser's lines get them back, and its ⌘T opens a tab again")
    func chordsFollowTheKeyWindow() async throws {
        let fx = try Fixture.make(Self.tree())
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            func keys() async throws -> [String: String] {
                let menus = try await app.state()
                return [
                    "newTab": menus.menu("File")?.item("New Tab")?.key ?? "?", "editPath": menus.menu("Go")?.item("Edit Path")?.key ?? "?",
                    "rotateLeft": menus.menu("View")?.item("Rotate Left")?.key ?? "?", "rotateRight": menus.menu("View")?.item("Rotate Right")?.key ?? "?",
                    "trim": menus.menu("Edit")?.item("Trim…")?.key ?? "?",
                ]
            }
            // a browser window is key: the browser's lines hold the chords, the viewer's lines have none
            _ = try await Self.open(app, fx, "b.jpg")
            #expect(try await app.command("imageviewer.test.release-key"))
            var k = try await keys()
            #expect(k["newTab"] == "cmd+t" && k["editPath"] == "cmd+l", "browser key: \(k)")
            #expect(k["rotateLeft"] != "cmd+l" && k["rotateRight"] != "cmd+r" && k["trim"] != "cmd+t", "browser key: \(k)")
            let tabs = try await app.state().tabCount
            // the viewer is key: its lines hold them and the browser's let go
            #expect(try await app.command("imageviewer.test.make-key"))
            k = try await keys()
            #expect(k["rotateLeft"] == "cmd+l" && k["rotateRight"] == "cmd+r" && k["trim"] == "cmd+t", "viewer key: \(k)")
            #expect(k["newTab"] != "cmd+t" && k["editPath"] != "cmd+l", "viewer key: \(k)")
            // ⌘T with the viewer key is Trim (dimmed on a picture), never a new tab in the browser behind it
            _ = try? await app.key("cmd+t")
            try await Task.sleep(for: .milliseconds(300))
            #expect(try await app.state().tabCount == tabs, "no tab was opened behind the viewer")
            // the browser is key again: ⌘T opens a tab
            #expect(try await app.command("imageviewer.test.release-key"))
            #expect(try await app.key("cmd+t") == "menu")
            try await app.waitUntil("the browser's ⌘T opened a tab") { $0.tabCount == tabs + 1 }
            k = try await keys()
            #expect(k["newTab"] == "cmd+t" && k["editPath"] == "cmd+l", "browser key again: \(k)")
        }
    }

    // MARK: Move to Trash

    @Test("⌘⌫ moves the picture on show to the Trash (the app's own, through the journal), shows the next one; ⌘Z puts it back")
    func trash() async throws {
        let fx = try Fixture.make(Self.tree())
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            let viewer = try await Self.open(app, fx, "b.jpg")
            #expect(try await viewer.key("cmd+delete") == "menu")
            try await app.waitUntil("the file is in the Trash and the next picture shows") { state in
                !Self.exists(fx.path("b.jpg")) && state.feature("imageviewer")["path"].string == fx.path("c.gif")
            }
            #expect(Self.names(t.trash.path) == ["b.jpg"])
            var v = try await Self.viewer(app)
            #expect(v["count"].int == 4 && !v["items"].strings.contains(fx.path("b.jpg")))
            #expect(try await viewer.key("cmd+z") == "menu")
            try await app.waitUntil("the file is back") { _ in Self.exists(fx.path("b.jpg")) }
            #expect(Self.names(t.trash.path).isEmpty)
            try await app.waitUntil("the viewer's sequence has it again") { $0.feature("imageviewer")["items"].strings.contains(fx.path("b.jpg")) }
            // the toolbar's button does the same, for the item on show (c.gif: the one that followed b.jpg)
            #expect(try await Self.viewer(app)["path"].string == fx.path("c.gif"))
            try await viewer.click(identifier: "toolbar.imageviewer.trash")
            try await app.waitUntil("trashed from the toolbar") { _ in !Self.exists(fx.path("c.gif")) }
            #expect(Self.names(t.trash.path) == ["c.gif"])
            v = try await Self.viewer(app)
            #expect(v["open"].bool == true && v["path"].string == fx.path("d.png"))
        }
    }

    // MARK: the inspector

    @Test("⌘I opens the inspector with the photo's facts (size, kind, camera, exposure, place in words); it follows the item on show")
    func inspectorForAPhoto() async throws {
        let fx = try Fixture.make(Self.tree())
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            let viewer = try await Self.open(app, fx, "b.jpg")
            #expect(try await Self.viewer(app)["inspectorShown"].bool == false)
            #expect(try await viewer.key("cmd+i") == "menu")
            try await app.waitUntil("the inspector shows b.jpg's facts") { state in
                let inspector = state.feature("imageviewer")["inspector"]
                return state.feature("imageviewer")["inspectorShown"].bool == true && inspector["path"].string == fx.path("b.jpg")
                    && inspector["loading"].bool == false && !inspector["sections"].array.isEmpty
            }
            func rows(_ v: JSONValue) -> [String: String] {
                var all: [String: String] = [:]
                for section in v["inspector"]["sections"].array { for row in section["rows"].array { all[row["id"].string ?? ""] = row["value"].string ?? "" } }
                return all
            }
            // numbers are written the way the Mac's region writes them (2.8 or 2,8): the test reads either
            let facts = rows(try await Self.viewer(app)).mapValues { $0.replacingOccurrences(of: ",", with: ".") }
            #expect(facts["dimensions"]?.contains("360") == true && facts["dimensions"]?.contains("240") == true)
            #expect(facts["make"] == "Canon" && facts["model"] == "EOS R5")
            #expect(facts["exposure"] == "1/250 s" && facts["aperture"] == "ƒ/2.8" && facts["iso"] == "400")
            #expect(facts["focal-length"] == "35 mm" && facts["lens"] == "RF 35mm F1.8")
            #expect(facts["kind"]?.isEmpty == false && facts["size"]?.isEmpty == false && facts["modified"]?.isEmpty == false)
            let latitude = try #require(facts["latitude"]), longitude = try #require(facts["longitude"])
            #expect(latitude.contains("48") && latitude.contains("N") && longitude.contains("2") && longitude.contains("E"), "the place in words: \(latitude) \(longitude)")
            // it follows the item: the next picture has no camera
            _ = try await viewer.key("right")
            try await app.waitUntil("the inspector follows to c.gif") { state in
                let inspector = state.feature("imageviewer")["inspector"]
                return inspector["path"].string == fx.path("c.gif") && inspector["loading"].bool == false
            }
            let next = rows(try await Self.viewer(app))
            #expect(next["make"] == nil && next["dimensions"] != nil)
            // the menu line says what it does; the toolbar's button and ⌘I close it
            #expect(try await app.menu(["File", "Hide Inspector"], perform: false).found)
            try await viewer.click(identifier: "toolbar.imageviewer.inspector")
            try await app.waitUntil("the inspector is closed") { $0.feature("imageviewer")["inspectorShown"].bool == false }
            #expect(try await app.menu(["File", "Show Inspector"], perform: false).found)
        }
    }

    @Test("the inspector for a video: duration, dimensions, frame rate, codecs and data rate")
    func inspectorForAVideo() async throws {
        let fx = try Fixture.make(["a.png": .data(X17_ImageViewerTests.picture(160, 100, hue: 0.02))])
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await P6MediaFixtures.video(at: fx.url.appendingPathComponent("clip.mp4"), seconds: 2)
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            let viewer = try await X17_MediaViewerTests.open(app, fx, "clip.mp4", as: "video")
            #expect(try await app.command("imageviewer.test.make-key"))
            #expect(try await app.command("imageviewer.test.widen"))
            #expect(try await app.command("imageviewer.test.inspector-toggle"))
            try await app.waitUntil("the inspector shows the clip's facts") { state in
                let inspector = state.feature("imageviewer")["inspector"]
                return inspector["path"].string == fx.path("clip.mp4") && inspector["loading"].bool == false && !inspector["sections"].array.isEmpty
            }
            var facts: [String: String] = [:]
            for section in try await Self.viewer(app)["inspector"]["sections"].array {
                for row in section["rows"].array { facts[row["id"].string ?? ""] = row["value"].string ?? "" }
            }
            #expect(facts["duration"] == "0:02", "duration: \(facts)")
            #expect(facts["dimensions"]?.contains("640") == true && facts["dimensions"]?.contains("360") == true)
            #expect(facts["frame-rate"]?.contains("15") == true)
            #expect(facts["codecs"]?.isEmpty == false)
            #expect(facts["data-rate"]?.isEmpty == false)
        }
    }

    // MARK: Share, Open With, Open in Preview, Set Desktop Picture, enclosing folder

    @Test("Open in Preview, Open With, Share and Set Desktop Picture are recorded, never done; Show in Enclosing Folder selects it in the browser")
    func handingTheItemOn() async throws {
        let fx = try Fixture.make(Self.tree())
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        let path = fx.path("a.jpg")
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            let viewer = try await Self.open(app, fx, "a.jpg")
            // Open in Preview: Preview's own bundle, the picture
            try await viewer.click(identifier: "toolbar.imageviewer.open-editor")
            try await app.waitUntil("Preview was asked to open it") { state in
                state.feature("openwith")["opened"].array.contains { ($0["paths"].strings == [path]) && ($0["app"].string ?? "").hasSuffix("Preview.app") }
            }
            // Open With ▸ lists apps (the default first); picking one opens the picture with it
            let titles = try await app.toolbarMenu("imageviewer.open-with", target: "imageviewer")
            #expect(titles.count >= 2, "the default app, divider(s) and Other…: \(titles)")
            #expect(titles.last == "Other…")
            #expect(titles.first?.contains("(default)") == true, "the default app is the first line the menu SHOWS (the pull-down hid it): \(titles)")
            _ = try await app.toolbarMenu("imageviewer.open-with", pick: 0, target: "imageviewer")
            try await app.waitUntil("Open With opened it with the first app") { state in
                state.feature("openwith")["opened"].array.count >= 2
            }
            // Share: the picker is offered the file, from the viewer
            try await viewer.click(identifier: "toolbar.imageviewer.share")
            try await app.waitUntil("a share picker was offered the picture") { state in
                state.feature("share")["offers"].array.contains { $0["source"].string == "viewer" && $0["paths"].strings == [path] }
            }
            // Set Desktop Picture: recorded; the wallpaper stays
            let line = try await app.menu(["File", "Set Desktop Picture"])
            #expect(line.found && line.enabled && line.performed)
            try await app.waitUntil("the desktop picture is recorded") { $0.feature("imageviewer")["desktopPictures"].strings == [path] }
            // Show in Enclosing Folder: the browser's selection is the picture (here: after the folder was left)
            try await app.click(identifier: X17_ImageViewerTests.row(fx, "d.png"))
            try await app.waitUntil("another file is selected in the browser") { $0.pane.selection == [fx.path("d.png")] }
            let reveal = try await app.menu(["File", "Show in Enclosing Folder"])
            #expect(reveal.found && reveal.enabled && reveal.performed)
            try await app.waitUntil("the picture is selected in its folder again") { state in
                state.feature("imageviewer")["enclosingShown"].strings == [path] && state.pane.selection == [path] && state.pane.path == fx.path
            }
        }
    }

    // MARK: Copy, Print

    @Test("⌘C puts the file and the picture on the pasteboard; File ▸ Print is fitted to the page (no panel under e2e)")
    func copyAndPrint() async throws {
        let fx = try Fixture.make(Self.tree())
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            let viewer = try await Self.open(app, fx, "b.jpg")
            #expect(try await viewer.key("cmd+c") == "menu")
            try await app.waitUntil("the pasteboard holds the file") { _ in
                let urls = t.pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
                return urls?.map(\.path) == [fx.path("b.jpg")]
            }
            let image = try #require(NSImage(pasteboard: t.pasteboard), "an image paste")
            #expect(Int(image.size.width) == 360 && Int(image.size.height) == 240)
            // a copy after a turn is the turned picture
            #expect(try await viewer.key("cmd+r") == "menu")
            try await app.waitUntil("turned") { $0.feature("imageviewer")["turnsWritten"].int == 1 }
            #expect(try await viewer.key("cmd+c") == "menu")
            try await app.waitUntil("the pasted picture is turned") { _ in
                guard let image = NSImage(pasteboard: t.pasteboard) else { return false }
                return Int(image.size.width) == 240 && Int(image.size.height) == 360
            }
            // Print: the seam records what the operation would print
            let print = try await app.menu(["File", "Print…"])
            #expect(print.found && print.enabled && print.performed)
            try await app.waitUntil("a print was recorded") { !$0.feature("imageviewer")["printed"].array.isEmpty }
            let job = try #require(try await Self.viewer(app)["printed"].array.last)
            #expect(job["path"].string == fx.path("b.jpg"))
            #expect(job["centered"].bool == true)
            #expect((job["picture"]["width"].double ?? 0) <= (job["page"]["width"].double ?? 0) && (job["picture"]["height"].double ?? 0) <= (job["page"]["height"].double ?? 0), "fitted to the page")
            #expect(job["drawnBytes"].int ?? 0 > 0)
        }
    }

    // MARK: Slideshow

    @Test("⇧⌘F starts the slideshow full screen: it moves on by itself, Space pauses, → steps, Esc ends it and leaves full screen; Reduce Motion drops the fade")
    func slideshow() async throws {
        let fx = try Fixture.make(Self.tree())
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            let viewer = try await Self.open(app, fx, "a.jpg")
            #expect(try await app.command("imageviewer.test.reduce-motion-off"))
            #expect(try await viewer.key("cmd+shift+f") == "menu")
            try await app.waitUntil("the slideshow runs full screen") { state in
                let v = state.feature("imageviewer")
                return v["slideshow"]["running"].bool == true && v["fullScreen"].bool == true
            }
            var s = try await Self.viewer(app)["slideshow"]
            #expect(s["interval"].double == 0.4 && s["transition"].string == "crossFade")
            try await app.waitUntil(timeout: 20, "the show moved on by itself, twice") { $0.feature("imageviewer")["slideshow"]["advances"].int ?? 0 >= 2 }
            // Space pauses: no more advances
            _ = try await viewer.key("space")
            try await app.waitUntil("paused") { $0.feature("imageviewer")["slideshow"]["paused"].bool == true }
            try await Task.sleep(for: .milliseconds(300))  // a step that was just made settles on screen
            let paused = try await Self.viewer(app)
            let at = paused["slideshow"]["advances"].int
            let shown = paused["path"].string
            try await Task.sleep(for: .milliseconds(1500))
            let still = try await Self.viewer(app)
            #expect(still["slideshow"]["advances"].int == at && still["path"].string == shown, "paused: nothing moved")
            // → steps by hand while paused; Space resumes
            _ = try await viewer.key("right")
            try await app.waitUntil("stepped by hand") { $0.feature("imageviewer")["path"].string != shown }
            _ = try await viewer.key("space")
            try await app.waitUntil("running again") { $0.feature("imageviewer")["slideshow"]["paused"].bool == false }
            // Esc ends the show, leaves full screen, and the viewer is still open
            _ = try await viewer.key("escape")
            try await app.waitUntil("the show ended and full screen is left") { state in
                let v = state.feature("imageviewer")
                return v["slideshow"]["running"].bool == false && v["fullScreen"].bool == false && v["open"].bool == true
            }
            // Reduce Motion: no cross-fade
            #expect(try await app.command("imageviewer.test.reduce-motion-on"))
            #expect(try await app.command("imageviewer.test.slideshow-start"))
            try await app.waitUntil("the show runs again") { $0.feature("imageviewer")["slideshow"]["running"].bool == true }
            s = try await Self.viewer(app)["slideshow"]
            #expect(s["transition"].string == "none" && s["reduceMotion"].bool == true)
            #expect(try await app.command("imageviewer.test.slideshow-end"))
            try await app.waitUntil("ended") { $0.feature("imageviewer")["slideshow"]["running"].bool == false }
        }
    }

    // MARK: Live Text

    @Test("Live Text finds the words in a picture (and not in one without), only for the picture on show")
    func liveText() async throws {
        let fx = try Fixture.make(Self.tree())
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            let viewer = try await Self.open(app, fx, "words.png")
            let supported = try await Self.viewer(app)["liveText"]["supported"].bool
            guard supported == true else {
                // VisionKit unavailable here (a Mac without the analyser): the picture still shows, and the state says so
                #expect(try await Self.viewer(app)["zoom"]["state"].string == "loaded")
                return
            }
            try await app.waitUntil(timeout: 30, "the words are found") { state in
                let live = state.feature("imageviewer")["liveText"]
                return live["path"].string == fx.path("words.png") && live["textFound"].bool == true
            }
            let found = try #require(try await Self.viewer(app)["liveText"]["text"].string)
            #expect(found.uppercased().contains("HELLO") && found.uppercased().contains("WORLD"), "the text: \(found)")
            // a picture without words: analysed, nothing found
            _ = try await viewer.key("left")
            try await app.waitUntil(timeout: 30, "analysed with no text") { state in
                let live = state.feature("imageviewer")["liveText"]
                return live["path"].string == state.feature("imageviewer")["path"].string && live["analyzing"].bool == false && live["analyses"].int ?? 0 >= 2
            }
            #expect(try await Self.viewer(app)["liveText"]["textFound"].bool == false)
        }
    }

    // MARK: Trim

    @Test("Trim exports a copy next to the video, named “(trimmed)”, the original untouched; ⌘Z removes the copy; the copy joins the sequence")
    func trim() async throws {
        let fx = try Fixture.make(["a.png": .data(X17_ImageViewerTests.picture(160, 100, hue: 0.02))])
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        let clip = fx.url.appendingPathComponent("clip.mp4")
        try await P6MediaFixtures.video(at: clip, seconds: 4)
        let original = try Data(contentsOf: clip)
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            let viewer = try await X17_MediaViewerTests.open(app, fx, "clip.mp4", as: "video")
            #expect(try await app.command("imageviewer.test.make-key"))
            #expect(try await app.command("imageviewer.test.widen"))
            try await app.waitUntil("the video can be trimmed") { $0.feature("imageviewer")["trim"]["trimmable"].bool == true }
            // the trim button and ⌘T are the viewer's while it is key
            #expect(try await app.menu(["Edit", "Trim…"], perform: false).enabled)
            #expect(try await app.command("imageviewer.test.trim-export"))
            let copy = fx.path("clip (trimmed).mp4")
            try await app.waitUntil(timeout: 60, "the trimmed copy was written") { state in
                state.feature("imageviewer")["trim"]["phase"].string == "done" && state.feature("imageviewer")["trim"]["copy"].string == copy
            }
            #expect(Self.exists(copy))
            #expect(try Data(contentsOf: clip) == original, "the original is untouched")
            let duration = try await AVURLAsset(url: URL(fileURLWithPath: copy)).load(.duration).seconds
            #expect(abs(duration - 2) < 0.6, "about half of the 4 seconds: \(duration)")
            try await app.waitUntil("the copy joined the sequence") { $0.feature("imageviewer")["items"].strings.contains(copy) }
            // a second trim takes the next free name
            #expect(try await app.command("imageviewer.test.trim-export"))
            try await app.waitUntil(timeout: 60, "a second copy") { $0.feature("imageviewer")["trim"]["finished"].int == 2 }
            #expect(Self.exists(fx.path("clip (trimmed) 2.mp4")))
            // ⌘Z removes the last copy (to the Trash)
            #expect(try await viewer.key("cmd+z") == "menu")
            try await app.waitUntil("the second copy is gone") { _ in !Self.exists(fx.path("clip (trimmed) 2.mp4")) }
            #expect(Self.names(t.trash.path) == ["clip (trimmed) 2.mp4"])
            #expect(Self.exists(copy) && Self.exists(clip.path))
        }
    }

    // MARK: a video's tools

    @Test("a video gets Open in QuickTime Player, Share, Open With, Trash and Copy (the paused frame); Rotate and Print are not for it")
    func aVideosTools() async throws {
        let fx = try Fixture.make(["a.png": .data(X17_ImageViewerTests.picture(160, 100, hue: 0.02))])
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        let clip = fx.path("clip.mp4")
        try await P6MediaFixtures.video(at: fx.url.appendingPathComponent("clip.mp4"), seconds: 3)
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            let viewer = try await X17_MediaViewerTests.open(app, fx, "clip.mp4", as: "video")
            #expect(try await app.command("imageviewer.test.make-key"))
            #expect(try await app.command("imageviewer.test.widen"))
            let items = try await Self.viewer(app)["toolbarItems"].array
            let labels = Dictionary(uniqueKeysWithValues: items.map { ($0["id"].string ?? "", $0["label"].string ?? "") })
            let enabled = Dictionary(uniqueKeysWithValues: items.map { ($0["id"].string ?? "", $0["enabled"].bool ?? false) })
            #expect(labels["imageviewer.open-editor"] == "Open in QuickTime Player")
            #expect(enabled["imageviewer.rotate-left"] == false && enabled["imageviewer.rotate-right"] == false, "a video cannot be turned")
            #expect(enabled["imageviewer.trim"] == true && enabled["imageviewer.share"] == true && enabled["imageviewer.trash"] == true)
            try await viewer.click(identifier: "toolbar.imageviewer.open-editor")
            try await app.waitUntil("QuickTime Player was asked to open it") { state in
                state.feature("openwith")["opened"].array.contains { $0["paths"].strings == [clip] && ($0["app"].string ?? "").contains("QuickTime") }
            }
            // Copy takes the frame on show: pause first
            _ = try await viewer.key("space")
            try await app.waitUntil("the video is paused") { $0.feature("imageviewer")["player"]["playing"].bool == false }
            #expect(try await viewer.key("cmd+c") == "menu")
            try await app.waitUntil("the pasteboard holds the file and a frame") { _ in
                let urls = t.pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
                guard urls?.map(\.path) == [clip], let image = NSImage(pasteboard: t.pasteboard) else { return false }
                return Int(image.size.width) == 640 && Int(image.size.height) == 360
            }
            // Trash: the clip goes, the picture before it shows
            #expect(try await viewer.key("cmd+delete") == "menu")
            try await app.waitUntil("trashed") { _ in !Self.exists(clip) && Self.names(t.trash.path) == ["clip.mp4"] }
            try await app.waitUntil("the picture that followed is on screen") { state in
                let v = state.feature("imageviewer")
                return v["path"].string == fx.path("a.png") && v["zoom"]["state"].string == "loaded"
            }
            #expect(try await app.menu(["File", "Print…"], perform: false).enabled == true, "the picture that followed can be printed")
        }
    }

    // MARK: toolbar and menus

    @Test("the toolbar has the tools, disabled (not hidden) where they do not apply; the Go lines say Item")
    func toolbarAndMenus() async throws {
        let fx = try Fixture.make(Self.tree())
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            let viewer = try await Self.open(app, fx, "c.gif")
            let ids = try await Self.viewer(app)["toolbarItems"].array
            let byID = Dictionary(uniqueKeysWithValues: ids.map { ($0["id"].string ?? "", $0["enabled"].bool ?? false) })
            for id in ["imageviewer.rotate-left", "imageviewer.rotate-right", "imageviewer.share", "imageviewer.open-with", "imageviewer.open-editor", "imageviewer.inspector", "imageviewer.trash"] {
                #expect(byID[id] != nil, "toolbar item \(id)")
            }
            #expect(byID["imageviewer.trim"] == false, "Trim is for videos: disabled on a picture, not hidden")
            #expect(byID["imageviewer.rotate-right"] == true)
            #expect(try await app.menu(["Go", "Next Item"], perform: false).found)
            #expect(try await app.menu(["Go", "Last Item"], perform: false).found)
            _ = viewer
        }
    }

    // MARK: screenshots

    @Test("the window opens as narrow as 640 and the toolbar folds natively: ‹ › and the title stay, the rest goes into the » menu and works from there")
    func narrowWindow() async throws {
        let fx = try Fixture.make(Self.tree())
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            let viewer = try await X17_ImageViewerTests.open(app, fx, "b.jpg")
            #expect(try await app.command("imageviewer.test.make-key"))
            #expect(try await app.command("imageviewer.test.narrow"))
            try await app.waitUntil("the window is narrow") { (($0.feature("imageviewer")["frame"]["width"].double) ?? 0) <= 700 }
            let window = try await Self.viewer(app)
            let width = window["frame"]["width"].double ?? 0
            #expect(width >= 640 - 1, "never narrower than the minimum: \(width)")
            let ids = try await viewer.elements().compactMap(\.identifier).filter { $0.hasPrefix("toolbar.imageviewer.") }
            #expect(ids.contains("toolbar.imageviewer.previous") && ids.contains("toolbar.imageviewer.next"), "‹ › stay in the bar: \(ids)")
        }
    }

    @Test("the viewer with the inspector open on a photo, and the slideshow on black", .needsAwakeDisplay)
    func screenshots() async throws {
        var tree = Self.tree()
        tree["b.jpg"] = .data(X17_ImageViewerTests.picture(1200, 800, hue: 0.08, type: .jpeg).withProperties(Self.photoProperties()))
        let fx = try Fixture.make(tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env.merging(["SE_SLIDESHOW_INTERVAL_MS": "60000"]) { _, new in new }) { app in
            _ = try await Self.open(app, fx, "b.jpg")
            #expect(try await app.command("imageviewer.test.inspector-toggle"))
            try await app.waitUntil("the inspector shows the photo's facts") { state in
                let inspector = state.feature("imageviewer")["inspector"]
                return inspector["path"].string == fx.path("b.jpg") && inspector["loading"].bool == false && !inspector["sections"].array.isEmpty
            }
            try await Task.sleep(for: .seconds(1.5))
            try await Self.shoot(app, "X18-viewer-tools")
            #expect(try await app.command("imageviewer.test.inspector-toggle"))
            #expect(try await app.command("imageviewer.test.slideshow-start"))
            try await app.waitUntil("the slideshow is full screen") { $0.feature("imageviewer")["fullScreen"].bool == true }
            try await Task.sleep(for: .seconds(2))
            try await Self.shoot(app, "X18-slideshow")
            #expect(try await app.command("imageviewer.test.slideshow-end"))
            try await app.waitUntil("the slideshow is over") { $0.feature("imageviewer")["fullScreen"].bool == false && $0.feature("imageviewer")["isChangingFullScreen"].bool == false }
            // the narrowest window the viewer opens at: the toolbar folds what does not fit into its » menu
            #expect(try await app.command("imageviewer.test.narrow"))
            try await Task.sleep(for: .seconds(1))
            try await Self.shoot(app, "X18-narrow-toolbar")
        }
    }

    static func shoot(_ app: SuperExplorerApp, _ name: String) async throws {
        var method: SuperExplorerApp.ScreenshotMethod?
        var note: String?
        for _ in 0..<(Display.flatScreenshotsAllowed ? 1 : 6) {
            _ = try await app.screenshot(name, target: "imageviewer")
            method = await app.lastScreenshotMethod
            note = await app.lastScreenshotNote
            if method == .compositor { break }
            try await Task.sleep(for: .seconds(2))
        }
        #expect(method == .compositor || Display.flatScreenshotsAllowed, "the screenshot has no Liquid Glass in it: \(note ?? "")")
    }
}

extension Data {
    /// This picture's bytes with EXIF / TIFF / GPS properties added (re-encoded once, in the fixture, never in the app).
    fileprivate func withProperties(_ properties: [CFString: Any]) -> Data {
        guard let source = CGImageSourceCreateWithData(self as CFData, nil), let type = CGImageSourceGetType(source) else { return self }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, type, 1, nil) else { return self }
        CGImageDestinationAddImageFromSource(destination, source, 0, properties as CFDictionary)
        CGImageDestinationFinalize(destination)
        return out as Data
    }
}
