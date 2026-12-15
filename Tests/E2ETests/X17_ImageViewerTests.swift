import AppKit
import E2EKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

/// X17 — double-click a picture: a viewer window that steps through the folder. Real pictures (PNG and JPEG made here with ImageIO), a
/// folder that also holds a PDF, a text file and a subfolder, a real double-click, and the viewer's own window driven by its window number
/// (`features.imageviewer.windowNumber`: keys, clicks, elements, the compositor picture). **An e2e app is never active, so it has no key
/// window**: what the menus and shortcuts would do while the viewer is key is tested with `imageviewer.test.make-key` ("this window is the
/// key one") and the pointer over the picture with `imageviewer.test.hover-on`; real active-window behaviour (hover arrows under a real
/// pointer, pinch, smart zoom, full screen from the green button) stays a check by hand.
@Suite("X17 · Picture viewer", .serialized)
struct X17_ImageViewerTests {
    // MARK: fixtures

    /// A gradient picture of `width` × `height` (a different one for every `hue`), as PNG or JPEG.
    static func picture(_ width: Int, _ height: Int, hue: CGFloat, type: UTType = .png) -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let top = NSColor(hue: hue, saturation: 0.55, brightness: 0.95, alpha: 1).usingColorSpace(.deviceRGB)!
        let bottom = NSColor(hue: hue, saturation: 0.75, brightness: 0.45, alpha: 1).usingColorSpace(.deviceRGB)!
        let gradient = CGGradient(colorsSpace: space, colors: [top.cgColor, bottom.cgColor] as CFArray, locations: [0, 1])!
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: CGFloat(height)), end: .zero, options: [])
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.85))
        context.fillEllipse(in: CGRect(x: CGFloat(width) * 0.62, y: CGFloat(height) * 0.58, width: CGFloat(height) * 0.22, height: CGFloat(height) * 0.22))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    /// A one-page PDF (only its kind matters: the viewer must step over it).
    static func pdf() -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 200, height: 100)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// a, b, c, d, e are the pictures (b is a JPEG, c is big enough to need zooming); a PDF, a text file and a folder with a picture of its own.
    static func tree() -> [String: Fixture.Node] {
        [
            "a.png": .data(picture(160, 100, hue: 0.02)), "b.jpg": .data(picture(220, 140, hue: 0.12, type: .jpeg)),
            "c.png": .data(picture(2400, 1800, hue: 0.33)), "d.png": .data(picture(180, 180, hue: 0.55)),
            "e.png": .data(picture(300, 200, hue: 0.78)), "Doc.pdf": .data(pdf()), "notes.txt": "plain notes",
            "Sub": .folder, "Sub/inner.png": .data(picture(100, 100, hue: 0.9)),
        ]
    }

    static let pictures = ["a.png", "b.jpg", "c.png", "d.png", "e.png"]

    static func row(_ fx: Fixture, _ name: String) -> String { "entry:\(fx.path(name))" }

    // MARK: reading the viewer

    static func viewer(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("imageviewer") }

    /// The viewer's window, to drive: keys, clicks and elements go to it.
    static func window(_ app: SuperExplorerApp) async throws -> SuperExplorerApp.OverlayWindow {
        let number = try #require(try await viewer(app)["windowNumber"].int)
        try #require(number > 0)
        return app.overlay(number)
    }

    /// Wait for the viewer to show `name` (its first pass is on screen).
    static func waitShowing(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String) async throws {
        let path = fx.path(name)
        try await app.waitUntil(timeout: 15, "the viewer shows \(name)") { state in
            let v = state.feature("imageviewer")
            return v["open"].bool == true && v["path"].string == path && v["zoom"]["path"].string == path && v["zoom"]["state"].string == "loaded"
        }
    }

    static func waitClosed(_ app: SuperExplorerApp) async throws {
        try await app.waitUntil("the viewer is closed") { $0.feature("imageviewer")["open"].bool != true }
    }

    static func names(_ paths: [String]) -> [String] { paths.map { ($0 as NSString).lastPathComponent } }

    /// Double-click a picture in the folder and wait until the viewer shows it.
    @discardableResult
    static func open(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String) async throws -> SuperExplorerApp.OverlayWindow {
        try await app.doubleClick(identifier: row(fx, name))
        try await waitShowing(app, fx, name)
        let viewer = try await window(app)
        // An e2e app is never active: the first mouse click that reaches a window that was never key is spent on making it key (a toolbar
        // button does nothing with it). A click on the picture (which does nothing) takes that click, so the tests' clicks count.
        try await viewer.click(identifier: "imageviewer.scroll")
        return viewer
    }

    /// Step with the keyboard, in the viewer's window.
    static func stepTo(_ app: SuperExplorerApp, _ viewer: SuperExplorerApp.OverlayWindow, _ fx: Fixture, key: String, shows name: String) async throws {
        _ = try await viewer.key(key)
        try await waitShowing(app, fx, name)
    }

    // MARK: the double-click

    @Test("double-clicking a picture opens the viewer window on it, with every picture of the folder and none of the other files")
    func doubleClickOpensTheViewer() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // nothing is open before
            #expect(try await Self.viewer(app)["open"].bool == false)
            let viewer = try await Self.open(app, fx, "c.png")
            let v = try await Self.viewer(app)
            #expect(Self.names(v["items"].strings) == Self.pictures)
            #expect(v["index"].int == 2 && v["count"].int == 5)
            #expect(v["title"].string == "c.png" && v["subtitle"].string == "3 of 5")
            #expect(v["source"].string == "folder" && v["folder"].string == fx.path)
            // a window of its own: not a tab, not a browser window, not in the session
            #expect(v["tabbingDisallowed"].bool == true)
            let state = try await app.state()
            #expect(state.windows.count == 1 && state.tabCount == 1)
            #expect(state.otherWindows.contains("c.png"))
            // the Open went to the viewer, not to the default app
            #expect(state.opened.isEmpty)
            // the picture is on screen at Fit (it is bigger than the window), the neighbours are decoded ahead
            #expect(v["zoom"]["fit"].bool == true && v["zoom"]["zoomLabel"].string == "Fit")
            #expect(v["zoom"]["natural"]["width"].double == 2400)
            try await app.waitUntil("the neighbours are decoded ahead") { state in
                let ready = state.feature("imageviewer")["ready"].strings
                return ready.contains(fx.path("b.jpg")) && ready.contains(fx.path("d.png")) && !ready.contains(fx.path("a.png"))
            }
            // the pane follows the viewer: the picture on show is the folder's selection
            try await app.waitUntil("c.png is selected in the folder") { $0.pane.selection == [fx.path("c.png")] }
            // the viewer's own window answers: the picture, the filmstrip and the toolbar
            let elements = try await viewer.elements()
            #expect(elements.with(identifier: "imageviewer.scroll") != nil)
            #expect(elements.with(identifier: "imageviewer.filmstrip") != nil)
            for name in Self.pictures { #expect(elements.with(identifier: Self.row(fx, name)) != nil, "a filmstrip tile for \(name)") }
            #expect(elements.with(identifier: Self.row(fx, "Doc.pdf")) == nil && elements.with(identifier: Self.row(fx, "notes.txt")) == nil)
            // the toolbar: ‹ › and zoom, by label
            for label in ["Previous Item", "Next Item", "Zoom Out", "Zoom In", "Zoom to Fit"] {
                #expect(elements.contains { $0.label == label }, "a toolbar button \(label)")
            }
        }
    }

    @Test("← → Home End step through the pictures in the pane's order, skip the PDF, the text file and the folder, and stop at the ends")
    func stepping() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let viewer = try await Self.open(app, fx, "d.png")
            try await Self.stepTo(app, viewer, fx, key: "right", shows: "e.png")
            // at the end it stops (no wrap): nothing changes and nothing is decoded again
            let before = try await Self.viewer(app)["shownCount"].int
            _ = try await viewer.key("right")
            try await Task.sleep(for: .milliseconds(300))
            var v = try await Self.viewer(app)
            #expect(v["path"].string == fx.path("e.png") && v["subtitle"].string == "5 of 5" && v["canStepForward"].bool == false)
            #expect(v["shownCount"].int == before)
            try await Self.stepTo(app, viewer, fx, key: "left", shows: "d.png")
            try await Self.stepTo(app, viewer, fx, key: "home", shows: "a.png")
            v = try await Self.viewer(app)
            #expect(v["subtitle"].string == "1 of 5" && v["canStepBack"].bool == false)
            _ = try await viewer.key("left")
            try await Task.sleep(for: .milliseconds(300))
            #expect(try await Self.viewer(app)["path"].string == fx.path("a.png"))
            try await Self.stepTo(app, viewer, fx, key: "end", shows: "e.png")
            // the pane follows each step
            try await app.waitUntil("e.png is selected in the folder") { $0.pane.selection == [fx.path("e.png")] }
            // the toolbar's ‹ › do the same, and so does the menu bar's Go ▸ Previous Picture while the viewer is the key window
            try await viewer.click(identifier: "toolbar.imageviewer.previous")
            try await Self.waitShowing(app, fx, "d.png")
            #expect(try await app.command("imageviewer.test.make-key"))
            let line = try await app.menu(["Go", "Previous Item"])
            #expect(line.found && line.enabled && line.performed)
            try await Self.waitShowing(app, fx, "c.png")
            let first = try await app.menu(["Go", "First Item"])
            #expect(first.enabled)
            try await Self.waitShowing(app, fx, "a.png")
            #expect(try await app.menu(["Go", "Previous Item"], perform: false).enabled == false)
        }
    }

    @Test("the order is the pane's: sorting the folder differently changes the order the next open steps through")
    func followsThePaneSort() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let viewer = try await Self.open(app, fx, "b.jpg")
            #expect(Self.names(try await Self.viewer(app)["items"].strings) == Self.pictures)
            // close it, sort by name descending, open the same picture again
            _ = try await viewer.key("escape")
            try await Self.waitClosed(app)
            try await app.click(identifier: "column:name")
            try await app.waitUntil("sorted by name, descending") { $0.pane.sortKey == "name" && !$0.pane.sortAscending }
            try await Self.open(app, fx, "b.jpg")
            let v = try await Self.viewer(app)
            #expect(Self.names(v["items"].strings) == Self.pictures.reversed())
            #expect(v["subtitle"].string == "4 of 5")
        }
    }

    @Test("several pictures selected: the viewer steps through exactly those")
    func severalSelected() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.click(identifier: Self.row(fx, "a.png"))
            try await app.click(identifier: Self.row(fx, "d.png"), modifiers: [.cmd])
            try await app.click(identifier: Self.row(fx, "Doc.pdf"), modifiers: [.cmd])
            try await app.waitUntil("three files are selected") { $0.pane.selection.count == 3 }
            _ = try await app.key("cmd+o")
            try await Self.waitShowing(app, fx, "a.png")
            let v = try await Self.viewer(app)
            #expect(Self.names(v["items"].strings) == ["a.png", "d.png"])
            #expect(v["subtitle"].string == "1 of 2" && v["source"].string == "fixed")
            // the PDF went to its own app, the pictures did not
            try await app.waitUntil("the PDF was handed to its app") { $0.opened == [fx.path("Doc.pdf")] }
            let viewer = try await Self.window(app)
            try await Self.stepTo(app, viewer, fx, key: "right", shows: "d.png")
            _ = try await viewer.key("right")
            try await Task.sleep(for: .milliseconds(200))
            #expect(try await Self.viewer(app)["path"].string == fx.path("d.png"))
        }
    }

    @Test("a second double-click shows the picture in the same viewer window and brings it to the front")
    func oneViewerWindow() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let first = try await Self.open(app, fx, "a.png")
            let number = first.number
            try await Self.open(app, fx, "e.png")
            let v = try await Self.viewer(app)
            #expect(v["windowNumber"].int == number)
            #expect(v["requests"].array.count == 2 && v["subtitle"].string == "5 of 5")
            #expect(try await app.state().otherWindows.filter { $0 == "e.png" }.count == 1)
            // a double-click in the browser is not a selection of the viewer's: the pane selects what is on show
            try await app.waitUntil("e.png is selected") { $0.pane.selection == [fx.path("e.png")] }
        }
    }

    // MARK: the filmstrip

    @Test("the filmstrip highlights the picture on show, a click shows another one, and View ▸ Hide Filmstrip is remembered")
    func filmstrip() async throws {
        let fx = try Fixture.make(Self.tree())
        let userData = try Fixture.make([:], prefix: "se-fixture-userdata")
        defer {
            fx.delete()
            userData.delete()
        }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            let viewer = try await Self.open(app, fx, "b.jpg")
            var v = try await Self.viewer(app)
            #expect(v["filmstrip"].bool == true && v["filmstripPaths"].int == 5 && v["filmstripCurrent"].int == 1)
            try await viewer.click(identifier: Self.row(fx, "d.png"), role: "AXCell")
            try await Self.waitShowing(app, fx, "d.png")
            v = try await Self.viewer(app)
            #expect(v["filmstripCurrent"].int == 3 && v["subtitle"].string == "4 of 5")
            // the viewer's own menu lines, while it is the key window
            #expect(try await app.command("imageviewer.test.make-key"))
            let hide = try await app.menu(["View", "Hide Filmstrip"])
            #expect(hide.found && hide.performed)
            try await app.waitUntil("the filmstrip is hidden") { $0.feature("imageviewer")["filmstrip"].bool == false }
            let show = try await app.menu(["View", "Show Filmstrip"], perform: false)
            #expect(show.found && show.enabled)
        }
        // remembered: the next run opens without it
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            try await Self.open(app, fx, "a.png")
            #expect(try await Self.viewer(app)["filmstrip"].bool == false)
        }
    }

    // MARK: zoom

    @Test("⌘+ ⌘− ⌘0 ⌘9 are the viewer's zoom while it is key (the same lines as the preview pane's), and the next picture opens fitted")
    func zoom() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.open(app, fx, "c.png")
            #expect(try await app.command("imageviewer.test.make-key"))
            func zoom() async throws -> JSONValue { try await Self.viewer(app)["zoom"] }
            var z = try await zoom()
            #expect(z["fit"].bool == true && z["zoomLabel"].string == "Fit")
            let fitPercent = try #require(z["zoomPercent"].double)
            #expect(fitPercent < 100)
            // ⌘+ goes up a step from Fit
            #expect(try await app.key("cmd++") == "menu")
            z = try await zoom()
            #expect(z["fit"].bool == false)
            #expect(try #require(z["zoomPercent"].double) > fitPercent)
            // ⌘0: the real size; ⌘9: Fit again; ⌘− from the real size goes down a step
            #expect(try await app.key("cmd+0") == "menu")
            z = try await zoom()
            #expect(z["zoomPercent"].double == 100 && z["zoomLabel"].string == "100%")
            #expect(try await app.key("cmd+-") == "menu")
            #expect(try await zoom()["zoomPercent"].double == 75)
            #expect(try await app.key("cmd+9") == "menu")
            z = try await zoom()
            #expect(z["fit"].bool == true && z["zoomLabel"].string == "Fit")
            // the toolbar's buttons are the same
            let viewer = try await Self.window(app)
            try await viewer.click(identifier: "toolbar.imageviewer.zoom-in")
            try await app.waitUntil("zoomed in") { $0.feature("imageviewer")["zoom"]["fit"].bool == false }
            try await viewer.click(identifier: "toolbar.imageviewer.zoom-fit")
            try await app.waitUntil("fit again") { $0.feature("imageviewer")["zoom"]["fit"].bool == true }
            // a zoomed picture does not carry its zoom to the next one
            _ = try await app.key("cmd+0")
            try await app.waitUntil("100 %") { $0.feature("imageviewer")["zoom"]["zoomPercent"].double == 100 }
            try await Self.stepTo(app, viewer, fx, key: "right", shows: "d.png")
            z = try await zoom()
            #expect(z["fit"].bool == true && z["natural"]["width"].double == 180)
            // the menu lines are the viewer's: View ▸ Zoom Out is enabled only when there is something to zoom out of
            let line = try await app.menu(["View", "Zoom In"], perform: false)
            #expect(line.found && line.enabled)
        }
    }

    // MARK: the folder changes under the viewer

    @Test("a picture added, deleted or renamed in the folder joins, leaves or is renamed in the sequence; the one on show going away shows the next")
    func followsTheFolder() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.open(app, fx, "c.png")
            // a picture joins (and sorts first): the count and the position follow, the picture on show stays
            try Self.picture(90, 90, hue: 0.45).write(to: URL(fileURLWithPath: fx.path("0new.png")))
            try await app.waitUntil(timeout: 15, "the new picture is in the sequence") {
                let v = $0.feature("imageviewer")
                return v["count"].int == 6 && v["subtitle"].string == "4 of 6" && v["path"].string == fx.path("c.png")
            }
            // a picture elsewhere in the folder is deleted: nothing moves on screen
            try FileManager.default.removeItem(atPath: fx.path("a.png"))
            try await app.waitUntil(timeout: 15, "a.png left the sequence") {
                let v = $0.feature("imageviewer")
                return v["count"].int == 5 && v["subtitle"].string == "3 of 5" && v["path"].string == fx.path("c.png")
            }
            // a file that is not a picture changes nothing
            try Data("more".utf8).write(to: URL(fileURLWithPath: fx.path("more.txt")))
            try await Task.sleep(for: .seconds(1))
            #expect(try await Self.viewer(app)["count"].int == 5)
            // the picture on show is deleted: the next one is shown
            try FileManager.default.removeItem(atPath: fx.path("c.png"))
            try await app.waitUntil(timeout: 15, "d.png is shown instead") {
                let v = $0.feature("imageviewer")
                return v["path"].string == fx.path("d.png") && v["count"].int == 4 && v["zoom"]["path"].string == fx.path("d.png")
            }
            // …and it is renamed from outside: that is a delete and an add, the next one is shown
            try FileManager.default.moveItem(atPath: fx.path("d.png"), toPath: fx.path("z-renamed.png"))
            try await app.waitUntil(timeout: 15, "the viewer moved on from d.png") {
                let v = $0.feature("imageviewer")
                return v["path"].string == fx.path("e.png") || v["path"].string == fx.path("z-renamed.png")
            }
            // the pane follows
            try await app.waitUntil(timeout: 15, "the folder selects what is on show") {
                let v = $0.feature("imageviewer")
                return $0.pane.selection == [v["path"].string ?? ""]
            }
            // every picture gone: the viewer closes
            for name in ["0new.png", "b.jpg", "e.png", "z-renamed.png"] { try? FileManager.default.removeItem(atPath: fx.path(name)) }
            try await app.waitUntil(timeout: 20, "the viewer closed with no picture left") { $0.feature("imageviewer")["open"].bool != true }
        }
    }

    @Test("a picture renamed in the app stays on show under its new name")
    func renamedInTheApp() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.open(app, fx, "d.png")
            // the browser renames it (F2, the new name, Return) — the viewer is not the key window, the browser is
            try await app.click(identifier: Self.row(fx, "d.png"))
            try await app.waitUntil("d.png is selected") { $0.pane.selection == [fx.path("d.png")] }
            _ = try await app.key("return")
            try await app.waitUntil("the name is being edited") { $0.feature("fileops")["rename"]["path"].string == fx.path("d.png") }
            try await app.type("renamed")
            _ = try await app.key("return")
            try await app.waitUntil(timeout: 15, "the viewer shows the renamed picture") {
                let v = $0.feature("imageviewer")
                return v["open"].bool == true && (v["path"].string ?? "").hasSuffix("/renamed.png") && v["count"].int == 5
            }
            #expect(try await Self.viewer(app)["title"].string == "renamed.png")
        }
    }

    // MARK: closing

    @Test("Esc closes the viewer, ⌘W closes it, the pane is left on the picture that was on show")
    func closing() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            var viewer = try await Self.open(app, fx, "b.jpg")
            try await Self.stepTo(app, viewer, fx, key: "right", shows: "c.png")
            try await app.waitUntil("c.png is selected") { $0.pane.selection == [fx.path("c.png")] }
            _ = try await viewer.key("escape")
            try await Self.waitClosed(app)
            #expect(try await app.state().otherWindows.contains("c.png") == false)
            // the folder is where it was, c.png selected
            let pane = try await app.state().pane
            #expect(pane.path == fx.path && pane.selection == [fx.path("c.png")])
            // open again: ⌘W (the chord goes to the viewer, never to the browser tab behind it)
            viewer = try await Self.open(app, fx, "e.png")
            #expect(try await viewer.key("cmd+w") == "window")
            try await Self.waitClosed(app)
            let state = try await app.state()
            #expect(state.windows.count == 1 && state.tabCount == 1)
            #expect(state.pane.path == fx.path)
        }
    }

    @Test("full screen shows the picture on black; Esc leaves it, a second Esc closes the viewer; ← → keep working")
    func fullScreen() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let viewer = try await Self.open(app, fx, "b.jpg")
            #expect(try await app.command("imageviewer.test.full-screen"))
            try await app.waitUntil(timeout: 20, "the viewer is full screen") {
                let v = $0.feature("imageviewer")
                return v["fullScreen"].bool == true && v["isChangingFullScreen"].bool == false
            }
            #expect(try await Self.viewer(app)["background"].string == "black")
            #expect(try await Self.viewer(app)["filmstrip"].bool == false)
            try await Self.stepTo(app, viewer, fx, key: "right", shows: "c.png")
            _ = try await viewer.key("escape")
            try await app.waitUntil(timeout: 20, "the viewer left full screen") {
                let v = $0.feature("imageviewer")
                return v["fullScreen"].bool == false && v["isChangingFullScreen"].bool == false
            }
            let v = try await Self.viewer(app)
            #expect(v["open"].bool == true && v["background"].string == "default" && v["filmstrip"].bool == true)
            _ = try await viewer.key("escape")
            try await Self.waitClosed(app)
        }
    }

    // MARK: the window's place

    @Test("the viewer remembers its own size and place, and is not part of the session")
    func remembersItsFrame() async throws {
        let fx = try Fixture.make(Self.tree())
        let userData = try Fixture.make([:], prefix: "se-fixture-userdata")
        defer {
            fx.delete()
            userData.delete()
        }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            _ = try await Self.open(app, fx, "b.jpg")
            let v = try await Self.viewer(app)
            // a first opening is cut to the screen, never below the minimum
            let width = try #require(v["frame"]["width"].double), height = try #require(v["frame"]["height"].double)
            #expect(width >= 640 && height >= 480)
            // the user moves and sizes it
            #expect(try await app.command("imageviewer.test.resize"))
            try await app.waitUntil("the frame is remembered") {
                let f = $0.feature("imageviewer")["rememberedFrame"]
                return f["width"].double == 760 && f["height"].double == 560 && f["x"].double == 120
            }
        }
        // the session file holds the browser window only
        let session = try Data(contentsOf: userData.url.appendingPathComponent("settings/session.json"))
        let json = try #require(try JSONSerialization.jsonObject(with: session) as? [String: Any])
        #expect((json["windows"] as? [[String: Any]])?.count == 1)
        // the next run opens it where it was left
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            _ = try await Self.open(app, fx, "d.png")
            let f = try await Self.viewer(app)["frame"]
            #expect(f["width"].double == 760 && f["height"].double == 560 && f["x"].double == 120 && f["y"].double == 160)
        }
    }

    // MARK: the window while it is key

    @Test("while the viewer is the key window the browser's menu lines and shortcuts do not act on the browser window behind it")
    func menusMeanTheViewer() async throws {
        let fx = try Fixture.make(Self.tree())
        let trash = try Fixture.make([:], prefix: "se-fixture-trash")
        defer {
            fx.delete()
            trash.delete()
        }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_TRASH_DIR": trash.path]) { app in
            // a selection the browser could trash, a folder it could go up from
            try await app.click(identifier: Self.row(fx, "notes.txt"))
            try await app.waitUntil("notes.txt is selected") { $0.pane.selection == [fx.path("notes.txt")] }
            var trashLine = try await app.menu(["File", "Move to Trash"], perform: false)
            #expect(trashLine.found && trashLine.enabled, "the browser's own line works while the browser is the one")
            try await Self.open(app, fx, "a.png")
            #expect(try await app.command("imageviewer.test.make-key"))
            trashLine = try await app.menu(["File", "Move to Trash"], perform: false)
            // X18: Move to Trash is the viewer's own line now (it trashes the item on show); the browser's selection is never its target
            #expect(trashLine.found && trashLine.enabled, "Move to Trash is the viewer's line while it is key")
            #expect(try await app.menu(["Go", "Enclosing Folder"], perform: false).enabled == false)
            #expect(try await app.menu(["Go", "Back"], perform: false).enabled == false)
            // and what the browser had selected is not touched by anything the viewer does
            try await Task.sleep(for: .milliseconds(300))
            #expect(FileManager.default.fileExists(atPath: fx.path("notes.txt")))
            // …and the viewer's own lines are on: Close Window is the viewer's
            let close = try await app.menu(["File", "Close Window"], perform: false)
            #expect(close.found && close.enabled)
            #expect(try await app.state().feature("imageviewer")["isKeyForCommands"].bool == true)
            // File ▸ New Window still works (it needs no window)
            #expect(try await app.menu(["File", "New Window"], perform: false).enabled)
            // the viewer lets go of the menus: the browser's lines are back
            #expect(try await app.command("imageviewer.test.release-key"))
            trashLine = try await app.menu(["File", "Move to Trash"], perform: false)
            #expect(trashLine.enabled)
        }
    }

    @Test("the ‹ › glass buttons over the picture's edges appear on hover and step; one with nowhere to go stays away")
    func edgeButtons() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let viewer = try await Self.open(app, fx, "a.png")
            // not hovering: no buttons
            var hover = try await Self.viewer(app)["hover"]
            #expect(hover["previousVisible"].bool == false && hover["nextVisible"].bool == false)
            #expect(try await app.command("imageviewer.test.hover-on"))
            hover = try await Self.viewer(app)["hover"]
            #expect(hover["hovering"].bool == true)
            // on the first picture there is nothing before it
            #expect(hover["previousVisible"].bool == false && hover["nextVisible"].bool == true)
            try await app.waitUntil("the next button is in the window") { _ in true }
            var edges = try await viewer.elements()
            #expect(edges.contains { $0.label == "Show Next Picture" } && !edges.contains { $0.label == "Show Previous Picture" })
            try await viewer.click(label: "Show Next Picture", role: "AXButton")
            try await Self.waitShowing(app, fx, "b.jpg")
            hover = try await Self.viewer(app)["hover"]
            #expect(hover["previousVisible"].bool == true && hover["nextVisible"].bool == true)
            try await viewer.click(label: "Show Previous Picture", role: "AXButton")
            try await Self.waitShowing(app, fx, "a.png")
            #expect(try await app.command("imageviewer.test.hover-off"))
            hover = try await Self.viewer(app)["hover"]
            #expect(hover["previousVisible"].bool == false && hover["nextVisible"].bool == false)
        }
    }

    // MARK: where the pictures come from, and how long the viewer lives

    @Test("a search's results are a fixed set: the viewer steps through exactly the hits (also those of other folders) and loses one only when its file is gone")
    func searchResultsAreTheSource() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.searchFor("png")
            let hits = ["a.png", "c.png", "d.png", "e.png", "Sub/inner.png"]
            try await app.waitForElement("the hits") { $0.identifier == Self.row(fx, "Sub/inner.png") }
            try await app.doubleClick(identifier: Self.row(fx, "Sub/inner.png"))
            try await Self.waitShowing(app, fx, "Sub/inner.png")
            var v = try await Self.viewer(app)
            #expect(v["source"].string == "fixed", "a search's hits are a set of their own, not a folder")
            #expect(Set(v["items"].strings) == Set(hits.map { fx.path($0) }), "exactly the hits: no b.jpg, no PDF, nothing the search did not find")
            #expect(v["count"].int == 5)
            // a file that is deleted leaves the set, the others stay put
            try FileManager.default.removeItem(atPath: fx.path("d.png"))
            try await app.waitUntil(timeout: 15, "d.png left the set") {
                let v = $0.feature("imageviewer")
                return v["count"].int == 4 && v["path"].string == fx.path("Sub/inner.png")
            }
            v = try await Self.viewer(app)
            #expect(!v["items"].strings.contains(fx.path("d.png")))
        }
    }

    @Test("the viewer outlives the tab it was opened from: it still steps and still follows the folder")
    func survivesTheTabClosing() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.key("cmd+t")
            try await app.waitUntil("a second tab") { $0.tabCount == 2 }
            // (no click into the viewer: that would make it the key window, and Close Tab would then close the viewer, as it should)
            try await app.doubleClick(identifier: Self.row(fx, "b.jpg"))
            try await Self.waitShowing(app, fx, "b.jpg")
            let viewer = try await Self.window(app)
            // the tab the viewer was opened from goes away
            #expect(try await app.command("tab.close"))
            try await app.waitUntil("one tab is left") { $0.tabCount == 1 }
            var v = try await Self.viewer(app)
            #expect(v["open"].bool == true && v["path"].string == fx.path("b.jpg"))
            try await Self.stepTo(app, viewer, fx, key: "right", shows: "c.png")
            // …and it still follows the disk
            try Self.picture(90, 90, hue: 0.45).write(to: URL(fileURLWithPath: fx.path("0new.png")))
            try await app.waitUntil(timeout: 15, "the new picture joined") { $0.feature("imageviewer")["count"].int == 6 }
            v = try await Self.viewer(app)
            #expect(v["path"].string == fx.path("c.png") && v["open"].bool == true)
        }
    }

    @Test("with every browser window closed the viewer is the only window: it steps, its menus work, New Window brings a browser back")
    func aloneWithoutABrowserWindow() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // (no click into the viewer: Close Tab / Close Window must mean the browser's here)
            try await app.doubleClick(identifier: Self.row(fx, "b.jpg"))
            try await Self.waitShowing(app, fx, "b.jpg")
            let viewer = try await Self.window(app)
            #expect(try await app.command("tab.close"), "the only tab: the window closes")
            try await app.waitUntil("no browser window is left") { $0.windows.isEmpty }
            #expect(try await Self.viewer(app)["open"].bool == true)
            try await Self.stepTo(app, viewer, fx, key: "right", shows: "c.png")
            // the menus, with no browser context at all, while the viewer is the key window
            #expect(try await app.command("imageviewer.test.make-key"))
            #expect(try await app.menu(["File", "Close Window"], perform: false).enabled, "the viewer's own Close Window")
            #expect(try await app.menu(["Go", "Previous Item"], perform: false).enabled)
            #expect(try await app.menu(["Go", "Back"], perform: false).enabled == false)
            #expect(try await app.menu(["File", "Move to Trash"], perform: false).enabled, "the viewer's own: it trashes the item on show")
            // File ▸ New Window brings a browser window back, beside the viewer
            let opened = try await app.menu(["File", "New Window"])
            #expect(opened.performed)
            try await app.waitUntil("a browser window again") { $0.windows.count == 1 }
            #expect(try await Self.viewer(app)["open"].bool == true)
            #expect(try await app.command("imageviewer.test.release-key"))
        }
    }

    @Test("opening and closing the viewer again and again leaves nothing alive: its controller, window and player go with it")
    func closingFreesTheViewer() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            #expect(try await Self.viewer(app)["liveControllers"].int == 0)
            for round in 0..<6 {
                let viewer = try await Self.open(app, fx, Self.pictures[round % Self.pictures.count])
                #expect(try await Self.viewer(app)["liveControllers"].int == 1, "round \(round): one viewer while it is open")
                _ = try await viewer.key("right")
                _ = try await viewer.key(round.isMultiple(of: 2) ? "escape" : "cmd+w")
                try await Self.waitClosed(app)
                try await app.waitUntil(timeout: 10, "round \(round): the closed viewer was released") {
                    $0.feature("imageviewer")["liveControllers"].int == 0
                }
            }
        }
    }

    @Test("lines that belong to the whole app stay on while the viewer is the key window: New Window, Settings…")
    func appWideLinesStayOn() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.open(app, fx, "a.png")
            #expect(try await app.command("imageviewer.test.make-key"))
            #expect(try await app.menu(["File", "New Window"], perform: false).enabled)
            let name = try #require(try await app.state().mainMenu.first?.title)
            let settings = try await app.menu([name, "Settings…"], perform: false)
            #expect(settings.found && settings.enabled, "Settings… is the app's, not the browser's")
            // ⌘, opens Settings from the viewer too
            _ = try await app.key("cmd+,")
            try await app.waitUntil("the Settings window is open") { $0.feature("settings")["isOpen"].bool == true }
            try await X17SettingsHelpers.closeSettings(app)
            #expect(try await app.command("imageviewer.test.release-key"))
        }
    }

    // MARK: the setting

    @Test("Settings ▸ General ▸ \"Open pictures and videos in Super Explorer's viewer\" is on; off, a picture opens in its default app as before")
    func settingOff() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            #expect(try await Self.viewer(app)["opensInViewer"].bool == true)
            let settings = try await X17SettingsHelpers.openSettings(app)
            try await settings.waitForElement(identifier: "settings.image-viewer")
            try await settings.click(identifier: "settings.image-viewer")
            try await app.waitUntil("the viewer is off") { $0.feature("imageviewer")["opensInViewer"].bool == false }
            try await X17SettingsHelpers.closeSettings(app)
            try await app.doubleClick(identifier: Self.row(fx, "b.jpg"))
            try await app.waitUntil("b.jpg was handed to its default app") { $0.opened == [fx.path("b.jpg")] }
            #expect(try await Self.viewer(app)["open"].bool == false)
            // on again
            let again = try await X17SettingsHelpers.openSettings(app)
            try await again.click(identifier: "settings.image-viewer")
            try await app.waitUntil("the viewer is on") { $0.feature("imageviewer")["opensInViewer"].bool == true }
            try await X17SettingsHelpers.closeSettings(app)
            try await Self.open(app, fx, "b.jpg")
        }
    }
}

/// Settings helpers (K2's, which are not shared across suites).
enum X17SettingsHelpers {
    static func openSettings(_ app: SuperExplorerApp) async throws -> SuperExplorerApp.OverlayWindow {
        try await app.key("cmd+,")
        try await app.waitUntil("the Settings window is open") { $0.feature("settings")["isOpen"].bool == true }
        let number = try #require(try await app.state().feature("settings")["windowNumber"].int)
        return app.overlay(number)
    }

    static func closeSettings(_ app: SuperExplorerApp) async throws {
        let number = try #require(try await app.state().feature("settings")["windowNumber"].int)
        _ = try await app.overlay(number).key("cmd+w")
        try await app.waitUntil("the Settings window is closed") { $0.feature("settings")["isOpen"].bool != true }
    }
}
