import AppKit
import E2EKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

/// P1 — The preview pane: folders, images and file info. Every test launches the real `dist/Super Explorer.app` on a
/// fixture and drives it through the in-process test driver (real mouse / key events, the real menu bar, the real
/// accessibility tree); the pane's own state (`features.preview`) is asserted next to what the screen shows.
@Suite("P1 · The preview pane: folders, images and file info")
struct P1_PreviewPaneTests {
    // MARK: fixtures

    /// A real PNG of `width` × `height`: a sky gradient with a sun and two hills (recognisably a picture in the screenshot).
    static func png(_ width: Int, _ height: Int) -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let w = CGFloat(width), h = CGFloat(height)
        let colors = [CGColor(red: 0.62, green: 0.78, blue: 0.92, alpha: 1), CGColor(red: 0.93, green: 0.96, blue: 0.98, alpha: 1)]
        let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 1])!
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: h * 0.4), options: [])
        context.setFillColor(CGColor(red: 0.96, green: 0.83, blue: 0.42, alpha: 1))
        context.fillEllipse(in: CGRect(x: w * 0.62, y: h * 0.62, width: h * 0.2, height: h * 0.2))
        context.setFillColor(CGColor(red: 0.38, green: 0.63, blue: 0.41, alpha: 1))
        context.fillEllipse(in: CGRect(x: -w * 0.2, y: -h * 0.55, width: w * 0.9, height: h * 0.95))
        context.setFillColor(CGColor(red: 0.23, green: 0.47, blue: 0.31, alpha: 1))
        context.fillEllipse(in: CGRect(x: w * 0.3, y: -h * 0.65, width: w * 1.0, height: h * 0.95))
        let image = context.makeImage()!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    /// Photos/{one,two,three}.txt, a folder with one file, a small and a big picture, a plain file.
    static func tree() -> [String: Fixture.Node] {
        [
            "Photos": .folder, "Photos/one.txt": "1", "Photos/two.txt": "2", "Photos/three.txt": "3",
            "Solo": .folder, "Solo/only.txt": "x",
            "tiny.png": .data(png(40, 30)), "photo.png": .data(png(800, 600)),
            "data.bin": .sized(2048), "notes.txt": "plain notes",
        ]
    }

    static func entry(_ fx: Fixture, _ name: String) -> String { "entry:\(fx.path(name))" }

    /// What the pane offers for a selection, in order: the header icons (Share — I2's — and Open Full Size), the buttons (Open · Open
    /// With), then More… (Add to Drop Stack — DS1's line — · Copy Path · Show in Finder).
    static let selectionActions = [
        "share.preview", "preview.open", "preview.fullsize", "preview.open-with", "dropstack.preview.add", "preview.more.copy-path", "preview.more.reveal",
    ]

    // MARK: reading the pane

    struct Preview {
        let json: JSONValue
        var target: String { json["target"].string ?? "" }
        var title: String { json["title"].string ?? "" }
        var subtitle: String { json["subtitle"].string ?? "" }
        var shown: Bool { json["shown"].bool ?? false }
        var userWants: Bool { json["userWants"].bool ?? false }
        var width: Double { json["width"].double ?? 0 }
        var renderer: String? { json["renderer"].string }
        var itemCount: Int? { json["itemCount"].int }
        var rows: [String: String] {
            Dictionary(uniqueKeysWithValues: json["rows"].array.map { ($0["label"].string ?? "", $0["value"].string ?? "") })
        }
        var rowLabels: [String] { json["rows"].array.map { $0["label"].string ?? "" } }
        var actions: [String] { json["actions"].strings }
        var image: JSONValue { json["rendererState"] }
    }

    static func preview(_ state: AppState) -> Preview { Preview(json: state.feature("preview")) }

    // MARK: helpers

    /// The one width of the pane in a window of the e2e's default size (`PreviewWidth.standard`).
    static let standardWidth = 300.0
    static let compactWidth = 260.0

    /// Wait for the pane to say it shows `title`.
    static func waitForTitle(_ app: SuperExplorerApp, _ title: String) async throws {
        try await app.waitUntil("the preview shows '\(title)'") { Self.preview($0).title == title }
    }

    /// The image toolbar's line as the accessibility tree shows it.
    static func imageStatus(_ app: SuperExplorerApp) async throws -> String? {
        try await app.elements().first { $0.role == "AXStaticText" && $0.value.contains(" × ") && $0.value.contains(" · ") }?.value
    }

    static func waitForImage(_ app: SuperExplorerApp) async throws {
        try await app.waitUntil("the image is drawn") { Self.preview($0).image["state"].string == "loaded" }
    }

    /// The width of the list (it runs under the sidebar now, so what the preview pane takes away from it shows here).
    static func listWidth(_ app: SuperExplorerApp) async throws -> Double {
        Double(try await app.element(identifier: "list")?.frame.width ?? 0)
    }

    /// Poll until the list is `expected` points wide (± 1).
    static func waitForListWidth(_ app: SuperExplorerApp, _ expected: Double) async throws {
        let deadline = Date().addingTimeInterval(5)
        var last = 0.0
        while Date() < deadline {
            last = try await listWidth(app)
            if abs(last - expected) < 1 { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("the list is \(last) wide, expected \(expected)")
    }

    static func userData() throws -> String {
        let url = URL(fileURLWithPath: "/private/tmp/se-ud-\(UUID().uuidString.lowercased().prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }

    static func settings(_ userData: String) -> [String: Any] {
        let url = URL(fileURLWithPath: userData).appendingPathComponent("settings/preview.json")
        return (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any] ?? [:]
    }

    // MARK: the cards

    @Test("a folder, a file and the folder you are in each get a card; a folder's item count is live")
    func cards() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // nothing selected: the folder you are in, like Hap's
            try await app.waitUntil("the folder card") { Self.preview($0).target == "folder" && Self.preview($0).itemCount == 6 }
            var p = Self.preview(try await app.state())
            #expect(p.title == fx.name)
            #expect(p.subtitle == "Folder · 6 items")
            #expect(p.rowLabels == ["Created", "Modified", "Where", "Size"], "folders have a Size row — FS1 fills it")
            // (FS1 is on main: the row is "Calculating…" and then the folder's size, never the placeholder's two hyphens — FS1's own tests read the numbers)
            try await app.waitUntil(timeout: 15, "FS1 filled the Size row") { !["", "--", "Calculating…"].contains(Self.preview($0).rows["Size"] ?? "") }
            #expect(p.rows["Where"] == "/private/tmp")
            #expect(p.renderer == nil, "a folder is the pane's own card")
            #expect(p.actions == ["preview.fullsize"], "nothing selected: only Open Full Size, which previews the folder you are in, as Finder does")
            // the Quick Look panel needs an awake, unlocked display (it never shows on a locked or sleeping screen); the cards below do not
            if !Display.isUnavailable {
                try await app.click(label: "Open Full Size", role: "AXButton")
                try await app.waitUntil("Quick Look shows the folder") {
                    $0.feature("quicklook")["visible"].bool == true && $0.feature("quicklook")["items"].strings == [fx.path]
                }
                #expect(try await app.command("quicklook.toggle"), "the same command closes it")
                try await app.waitUntil("Quick Look is closed") { $0.feature("quicklook")["visible"].bool == false }
            }

            // a folder: name, "Folder · N items" (singular for one), the same rows
            try await app.click(identifier: Self.entry(fx, "Photos"))
            try await app.waitUntil("Photos card") { Self.preview($0).title == "Photos" && Self.preview($0).itemCount == 3 }
            p = Self.preview(try await app.state())
            #expect(p.target == "single" && p.subtitle == "Folder · 3 items")
            #expect(p.rows["Where"] == fx.path)
            var els = try await app.elements()
            #expect(els.text(identifier: "preview.title") == "Photos", "what is on screen, not only what the model says")
            #expect(els.text(identifier: "preview.subtitle") == "Folder · 3 items")
            #expect(els.text(identifier: "preview.row:Where") == fx.path)
            #expect(els.text(identifier: "preview.row:Size") != nil, "the Size row is on screen (FS1 fills it)")

            try await app.click(identifier: Self.entry(fx, "Solo"))
            try await app.waitUntil("Solo card") { Self.preview($0).subtitle == "Folder · 1 item" }

            // the count follows the folder while the card is up (the shared FSEvents watch)
            try await app.click(identifier: Self.entry(fx, "Photos"))
            try await app.waitUntil("Photos card") { Self.preview($0).subtitle == "Folder · 3 items" }
            try fx.write("Photos/four.txt", "4")
            try await app.waitUntil("a fourth item") { Self.preview($0).subtitle == "Folder · 4 items" }
            try fx.remove("Photos/four.txt")
            try await app.waitUntil("back to three") { Self.preview($0).subtitle == "Folder · 3 items" }

            // a file nobody claims: the info card — kind and size under the name, then the rows
            try await app.click(identifier: Self.entry(fx, "data.bin"))
            try await Self.waitForTitle(app, "data.bin")
            p = Self.preview(try await app.state())
            #expect(p.subtitle.hasSuffix("· 2 KB"), "kind · size — \(p.subtitle)")
            #expect(p.rowLabels == ["Created", "Modified", "Where"], "no Size row for a file: its size is in the subtitle")
            #expect(p.renderer == nil)
            #expect(p.actions == Self.selectionActions)
            els = try await app.elements()
            #expect(els.text(identifier: "preview.row:Created")?.hasPrefix("Today at ") == true)
            let buttons = els.filter { $0.role == "AXButton" }.map(\.label)
            #expect(["Open", "Open With", "More…"].allSatisfy(buttons.contains), "the action bar: Open · Open With · More… — \(buttons)")
            #expect(buttons.contains("Open Full Size"), "and the icon in the corner")
            let order = ["Open", "Open With", "More…"].compactMap { name in els.first { $0.role == "AXButton" && $0.label == name }?.frame.minX }
            #expect(order == order.sorted(), "left to right in that order")
            #expect(p.json["openWithApps"].strings.isEmpty == false, "NSWorkspace knows an application for a data file or a text file: \(p.json["openWithApps"])")

            try await app.click(identifier: Self.entry(fx, "notes.txt"))
            try await Self.waitForTitle(app, "notes.txt")
            #expect(Self.preview(try await app.state()).subtitle.hasSuffix("· 11 bytes"))
        }
    }

    @Test("several items: '3 items' and their total size")
    func several() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.click(identifier: Self.entry(fx, "data.bin"))
            try await app.click(identifier: Self.entry(fx, "notes.txt"), modifiers: [.cmd])
            try await app.waitUntil("two items") { Self.preview($0).target == "multiple" }
            var p = Self.preview(try await app.state())
            #expect(p.title == "2 items")
            #expect(p.subtitle == "2 KB", "2048 + 11 bytes, Finder-style: \(p.subtitle)")
            #expect(p.rowLabels.isEmpty, "no per-file rows for a selection of several")
            #expect(p.actions == Self.selectionActions)

            try await app.click(identifier: Self.entry(fx, "Photos"), modifiers: [.cmd])
            try await app.waitUntil("three items") { Self.preview($0).title == "3 items" }
            p = Self.preview(try await app.state())
            #expect(p.subtitle.hasSuffix("folder sizes not included"), "a folder's size needs a walk: \(p.subtitle)")
            let els = try await app.elements()
            #expect(els.text(identifier: "preview.title") == "3 items")
        }
    }

    // MARK: the card and the pane share one listing and one watch

    @Test("the folder card shares the pane's listing and watch: the folder on screen is listed once, and only a selected subfolder gets a watch of its own")
    func theFolderCardSharesThePanesListing() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        @Sendable func counted(_ state: AppState) -> String? { Self.preview(state).json["countedFolder"].string }
        @Sendable func listings(_ state: AppState) -> Int? { Self.preview(state).json["countedListings"].int }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // the folder you are in: its card counts the pane's own listing — a second listing would load every row / tile again and
            // ask Quick Look for every thumbnail twice. Wait past the watcher's one verification (500 ms) so a late re-list would show
            try await app.waitUntil("the folder card counts the folder on screen") {
                Self.preview($0).target == "folder" && Self.preview($0).itemCount == 6 && counted($0) == fx.path
            }
            try await Task.sleep(for: .milliseconds(1_200))
            var state = try await app.state()
            #expect(listings(state) == 1, "the folder on screen was listed \(listings(state) ?? -1) times; once is the pane's own")
            #expect(state.watchedFolders == 1, "one folder on screen, one watch: \(state.watchedFolders)")

            // the count is still live — through the pane's watch
            try fx.write("new.txt", "new")
            try await app.waitUntil("7 items") { Self.preview($0).itemCount == 7 && $0.pane.visibleNames.contains("new.txt") }
            let afterTheNewFile = try #require(listings(try await app.state()))

            // the icon view: the same listing, the same watch
            try await app.chooseView("Icons")
            try await app.waitUntil("the pane shows icons") { $0.pane.viewMode == "icon" && Self.preview($0).itemCount == 7 }
            try await Task.sleep(for: .milliseconds(700))
            state = try await app.state()
            #expect(listings(state) == afterTheNewFile, "another view of the same folder lists nothing: \(listings(state) ?? -1) ≠ \(afterTheNewFile)")
            #expect(state.watchedFolders == 1)

            // a selected subfolder is not on screen: its card lists and watches it — one more watch, and its count is live
            try await app.click(identifier: Self.entry(fx, "Photos"))
            try await app.waitUntil("Photos is counted") { counted($0) == fx.path("Photos") && Self.preview($0).itemCount == 3 }
            #expect(try await app.state().watchedFolders == 2, "the folder on screen and the one the card counts")
            try fx.write("Photos/four.txt", "4")
            try await app.waitUntil("4 items") { Self.preview($0).itemCount == 4 }

            // … and that watch goes with the selection
            try await app.click(identifier: Self.entry(fx, "notes.txt"))
            try await app.waitUntil("a file: nothing is counted") { Self.preview($0).title == "notes.txt" && counted($0) == nil }
            #expect(try await app.state().watchedFolders == 1)

            // walking into a folder the card counts already: the pane lists it for itself (once), the card joins that listing and
            // that watch — nothing more is listed for it, and the folder we left is let go
            try await app.click(identifier: Self.entry(fx, "Solo"))
            try await app.waitUntil("Solo is counted") { counted($0) == fx.path("Solo") && Self.preview($0).itemCount == 1 }
            let whileSelected = try #require(listings(try await app.state()))
            try await app.doubleClick(identifier: Self.entry(fx, "Solo"))
            try await app.waitUntil("in Solo, its card up") {
                $0.pane.path == fx.path("Solo") && $0.pane.selection.isEmpty && Self.preview($0).target == "folder"
                    && counted($0) == fx.path("Solo") && Self.preview($0).itemCount == 1
            }
            try await Task.sleep(for: .milliseconds(1_200))
            state = try await app.state()
            #expect(
                listings(state) == whileSelected + 1,
                "Solo was listed \((listings(state) ?? -1) - whileSelected) times on the way in; once is the pane's own")
            #expect(state.watchedFolders == 1, "the folder we left is let go: \(state.watchedFolders)")

            // the column view previews the selection itself: the pane is away and counts nothing, whether the user wants it or not
            try await app.key("cmd+3")
            try await app.waitUntil("the column view: the pane is away") { $0.pane.viewMode == "column" && !Self.preview($0).shown && counted($0) == nil }
            let inColumns = try await app.state().watchedFolders
            try await app.key("cmd+shift+p")
            try await app.waitUntil("the pane is not wanted") { !Self.preview($0).userWants }
            #expect(try await app.state().watchedFolders == inColumns, "the pane adds no watch to the column view's own")
        }
    }

    // MARK: images

    @Test("an image fits the pane, zooms with ⌘+ / ⌘−, goes back to Fit on a double-click and shows its dimensions")
    func images() async throws {
        var tree = Self.tree()
        tree["broken.png"] = .file("this is not a picture")
        let fx = try Fixture.make(tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // ---- a small picture is shown as it is, never blown up to fill the pane ----
            try await app.click(identifier: Self.entry(fx, "tiny.png"))
            try await Self.waitForImage(app)
            var p = Self.preview(try await app.state())
            #expect(p.renderer == "preview.image")
            #expect(p.title == "tiny.png" && p.subtitle.hasPrefix("PNG image · "))
            #expect(p.rowLabels == ["Created", "Modified", "Where"], "the size is in the image toolbar, not the rows")
            #expect(p.image["status"].string == "40 × 30 · Fit", "the toolbar line: dimensions · zoom")
            #expect(p.image["natural"]["width"].double == 40 && p.image["natural"]["height"].double == 30)
            #expect(p.image["fit"].bool == true && p.image["zoomPercent"].double == 100)
            #expect(p.image["shown"]["width"].double == 40, "small images are not enlarged by Fit")
            #expect(try await app.element(identifier: "preview.image.scroll") != nil, "the picture is on screen")
            #expect(try await Self.imageStatus(app) == "40 × 30 · Fit", "on screen too")
            var els = try await app.elements()
            let toolbarButtons = els.filter { $0.role == "AXButton" && ["Zoom to Fit", "Zoom Out", "Zoom In", "Rotate"].contains($0.label) }
            #expect(toolbarButtons.map(\.label) == ["Zoom Out", "Zoom In", "Rotate"], "− + Rotate, and Fit only once there is something to fit back to: \(toolbarButtons.map(\.label))")

            // ---- View ▸ Zoom In / ⌘+ / ⌘− ----
            let zoomIn = try await app.menu(["View", "Zoom In"], perform: false)
            #expect(zoomIn.found && zoomIn.enabled, "Zoom In is live while an image is previewed")
            try await app.menu(["View", "Zoom In"])
            try await app.waitUntil("125 %") { Self.preview($0).image["zoomPercent"].double == 125 }
            p = Self.preview(try await app.state())
            #expect(p.image["fit"].bool == false && p.image["fitButtonVisible"].bool == true && p.image["status"].string == "40 × 30 · 125%")
            #expect(p.image["shown"]["width"].double == 50 && p.image["shown"]["height"].double == 37.5)
            #expect(try await Self.imageStatus(app) == "40 × 30 · 125%", "the toolbar says so")
            #expect(try await app.key("cmd++") == "menu")
            try await app.waitUntil("150 %") { Self.preview($0).image["zoomPercent"].double == 150 }
            try await app.key("cmd+-")
            try await app.key("cmd+-")
            try await app.waitUntil("back at Fit") { Self.preview($0).image["fit"].bool == true }
            #expect(Self.preview(try await app.state()).image["fitButtonVisible"].bool == false, "no Fit button while the picture is at Fit")

            // ---- the toolbar's buttons: + − Fit, and Rotate ----
            try await app.click(label: "Zoom In", role: "AXButton")
            try await app.waitUntil("+ zoomed in") { Self.preview($0).image["zoomPercent"].double == 125 }
            try await app.click(label: "Zoom to Fit", role: "AXButton")
            try await app.waitUntil("Fit button fitted") { Self.preview($0).image["fit"].bool == true }
            try await app.click(label: "Rotate", role: "AXButton")
            try await app.waitUntil("turned a quarter") { Self.preview($0).image["rotation"].int == 90 }
            p = Self.preview(try await app.state())
            #expect(p.image["shown"]["width"].double == 30 && p.image["shown"]["height"].double == 40, "a quarter turn swaps width and height: \(p.image)")
            #expect(p.image["status"].string == "40 × 30 · Fit", "the picture's own size, not the turned view's")
            for _ in 0..<3 { try await app.click(label: "Rotate", role: "AXButton") }
            try await app.waitUntil("a full turn") { Self.preview($0).image["rotation"].int == 0 }
            try await app.click(label: "Zoom Out", role: "AXButton")
            try await app.waitUntil("− zoomed out") { Self.preview($0).image["zoomPercent"].double == 75 }
            try await app.click(label: "Zoom to Fit", role: "AXButton")
            try await app.waitUntil("Fit again") { Self.preview($0).image["fit"].bool == true }

            // ---- a big picture is fitted inside the pane ----
            try await app.click(identifier: Self.entry(fx, "photo.png"))
            try await app.waitUntil("photo.png is drawn") {
                Self.preview($0).title == "photo.png" && Self.preview($0).image["state"].string == "loaded"
            }
            p = Self.preview(try await app.state())
            let box = p.image["pane"]["width"].double ?? 0
            let shownWidth = p.image["shown"]["width"].double ?? 0
            #expect(p.image["status"].string == "800 × 600 · Fit")
            #expect(p.image["fit"].bool == true && shownWidth > 100 && shownWidth <= box + 0.5, "fitted: \(shownWidth) in \(box)")
            let ratio = shownWidth / (p.image["shown"]["height"].double ?? 1)
            #expect(abs(ratio - 800.0 / 600.0) < 0.01, "the shape is kept")
            let fitPercent = p.image["zoomPercent"].double ?? 0
            #expect(fitPercent < 100)

            // zoom steps go to the next multiple of 25 from where Fit is
            try await app.key("cmd++")
            try await app.waitUntil("zoomed in") { (Self.preview($0).image["zoomPercent"].double ?? 0) > fitPercent + 1 }
            let stepped = Self.preview(try await app.state()).image["zoomPercent"].double ?? 0
            #expect(stepped == (floor(fitPercent / 25) + 1) * 25, "\(fitPercent) → \(stepped)")

            // double-click: Fit; from Fit, actual size; again, Fit
            try await app.key("cmd++")
            try await app.doubleClick(identifier: "preview.image.scroll")
            try await app.waitUntil("Fit again") { Self.preview($0).image["fit"].bool == true }
            try await app.doubleClick(identifier: "preview.image.scroll")
            try await app.waitUntil("actual size") { Self.preview($0).image["zoomPercent"].double == 100 }
            #expect(Self.preview(try await app.state()).image["fit"].bool == false)
            try await app.key("cmd+9")
            try await app.waitUntil("Zoom to Fit") { Self.preview($0).image["fit"].bool == true }
            try await app.key("cmd+0")
            try await app.waitUntil("Actual Size") { Self.preview($0).image["zoomPercent"].double == 100 }

            // the zoom belongs to the selection: another file and back starts at Fit
            try await app.click(identifier: Self.entry(fx, "data.bin"))
            try await Self.waitForTitle(app, "data.bin")
            #expect(Self.preview(try await app.state()).image.isNull, "no renderer, no zoom state")
            let off = try await app.menu(["View", "Zoom In"], perform: false)
            #expect(off.found && !off.enabled, "Zoom In is dimmed when the pane shows no image")
            try await app.click(identifier: Self.entry(fx, "photo.png"))
            try await app.waitUntil("photo.png at Fit") {
                Self.preview($0).title == "photo.png" && Self.preview($0).image["fit"].bool == true
            }

            // ---- a file that only claims to be a picture says so ----
            try await app.click(identifier: Self.entry(fx, "broken.png"))
            try await app.waitUntil("the failure is shown") { Self.preview($0).image["state"].string == "failed" }
            els = try await app.elements()
            #expect(els.first { $0.identifier == "preview.image.toolbar" } == nil || els.first { $0.role == "AXButton" && $0.label == "Rotate" } == nil, "a picture that cannot be drawn has no toolbar")
        }
    }

    @Test("a huge picture is drawn by Quick Look, not decoded by the app: its memory stays flat and it keeps its real size")
    func hugePicture() async throws {
        let fx = try Fixture.make(["huge.png": .data(Self.png(9000, 9000)), "tiny.png": .data(Self.png(40, 30))])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.click(identifier: Self.entry(fx, "tiny.png"))
            try await Self.waitForImage(app)
            let before = try await app.state().feature("thumbnails")["residentMB"].double ?? 0
            try await app.click(identifier: Self.entry(fx, "huge.png"))
            var peak = before
            var loaded = false
            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline, !loaded {
                let state = try await app.state()
                peak = max(peak, state.feature("thumbnails")["residentMB"].double ?? 0)
                loaded = Self.preview(state).title == "huge.png" && Self.preview(state).image["state"].string == "loaded"
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(loaded, "the picture is shown")
            let p = Self.preview(try await app.state())
            #expect(p.image["status"].string == "9000 × 9000 · Fit", "the file's own size, not the size it was drawn at: \(p.image["status"])")
            #expect(p.image["natural"]["width"].double == 9000)
            #expect(peak < before + 150, "81 megapixels must not be decoded in this app (a PNG costs 324 MB whole): \(before) → \(peak) MB")
        }
    }

    // MARK: ⇧⌘P

    @Test("⇧⌘P, View ▸ Show Preview and the toolbar button hide and show the pane; the choice is remembered")
    func toggling() async throws {
        let fx = try Fixture.make(Self.tree())
        let ud = try Self.userData()
        defer { fx.delete(); try? FileManager.default.removeItem(atPath: ud) }

        try await SuperExplorerApp.withApp(startPath: fx.path, userData: ud) { app in
            try await app.click(identifier: Self.entry(fx, "notes.txt"))
            try await Self.waitForTitle(app, "notes.txt")
            var p = Self.preview(try await app.state())
            #expect(p.shown && p.userWants, "shown until the user hides it")
            let withPane = try await Self.listWidth(app)
            #expect(try await app.menu(["View", "Hide Preview"], perform: false).found, "the menu line says what it will do")

            try await app.key("cmd+shift+p")
            try await app.waitUntil("the pane is gone") { !Self.preview($0).shown }
            p = Self.preview(try await app.state())
            #expect(!p.userWants && p.width == 0)
            let without = try await Self.listWidth(app)
            #expect(without > withPane + Self.standardWidth - 20, "the list takes the room: \(withPane) → \(without)")
            #expect(try await app.menu(["View", "Show Preview"], perform: false).found)
            let titleOnScreen = try await app.element(identifier: "preview.title")
            let windowWidth = Double(try #require(try await app.state().focusedWindow).width)
            #expect(titleOnScreen == nil || Double(titleOnScreen!.frame.minX) >= windowWidth, "nothing of the pane is on screen: \(String(describing: titleOnScreen))")
            #expect(Self.settings(ud)["visible"] as? Bool == false, "remembered in settings: \(Self.settings(ud))")

            // the menu and the toolbar button do the same
            try await app.menu(["View", "Show Preview"])
            try await app.waitUntil("shown again") { Self.preview($0).shown }
            try await Self.waitForTitle(app, "notes.txt")
            try await Self.waitForListWidth(app, withPane)
            try await app.click(identifier: "toolbar.preview.toggle")
            try await app.waitUntil("hidden by the toolbar button") { !Self.preview($0).shown }
            try await app.click(identifier: "toolbar.preview.toggle")
            try await app.waitUntil("shown by the toolbar button") { Self.preview($0).shown }
            try await app.key("cmd+shift+p")
            try await app.waitUntil("hidden once more") { !Self.preview($0).shown }
        }
        #expect(Self.settings(ud)["visible"] as? Bool == false)

        // a new launch with the same settings starts without the pane; ⇧⌘P brings it back
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: ud) { app in
            let p = Self.preview(try await app.state())
            #expect(!p.shown && !p.userWants, "remembered across launches")
            try await app.click(identifier: Self.entry(fx, "notes.txt"))
            try await app.key("cmd+shift+p")
            try await app.waitUntil("shown") { Self.preview($0).shown }
            try await Self.waitForTitle(app, "notes.txt")
            try await app.waitUntil("the default width") { abs(Self.preview($0).width - Self.standardWidth) < 0.5 }
        }
        #expect(Self.settings(ud)["visible"] as? Bool == true)
    }

    // MARK: width

    @Test("the pane keeps one width whatever is selected; dragging its edge resizes it and the width is remembered")
    func width() async throws {
        let fx = try Fixture.make(Self.tree())
        let ud = try Self.userData()
        defer { fx.delete(); try? FileManager.default.removeItem(atPath: ud) }
        nonisolated(unsafe) var finalWidth = 0.0

        try await SuperExplorerApp.withApp(startPath: fx.path, userData: ud) { app in
            // Q2.2: the list must never move under the pointer between the two clicks of a double-click
            var widths: [String: Double] = [:]
            var listWidths: [String: Double] = [:]
            func record(_ key: String) async throws {
                widths[key] = Self.preview(try await app.state()).width
                listWidths[key] = try await Self.listWidth(app)
            }
            try await app.waitUntil("the folder card") { Self.preview($0).target == "folder" }
            try await record("folder you are in")
            for (name, title) in [("Photos", "Photos"), ("tiny.png", "tiny.png"), ("photo.png", "photo.png"), ("data.bin", "data.bin")] {
                try await app.click(identifier: Self.entry(fx, name))
                try await Self.waitForTitle(app, title)
                try await Task.sleep(for: .milliseconds(150))
                try await record(name)
            }
            try await app.click(identifier: Self.entry(fx, "notes.txt"), modifiers: [.cmd])
            try await app.waitUntil("two items") { Self.preview($0).target == "multiple" }
            try await record("two items")
            #expect(Set(widths.values) == [Self.standardWidth], "one width for every kind of selection: \(widths)")
            #expect(Set(listWidths.values).count == 1, "the list never changed width: \(listWidths)")

            // ---- drag the pane's left edge to the left: the divider follows the pointer, the pane gets wider ----
            try await app.click(identifier: Self.entry(fx, "notes.txt"))
            try await Self.waitForTitle(app, "notes.txt")
            let before = try #require(try await app.element(identifier: "preview.pane")).frame
            let y = Double(before.midY)
            /// Drag the edge so the pane ends up `target` wide (the divider is where the pointer is; 1 point of divider).
            func drag(to target: Double) async throws {
                let edge = try #require(try await app.element(identifier: "preview.pane")).frame
                try await app.drag(fromX: Double(edge.minX) - 1, fromY: y, toX: Double(edge.maxX) - target - 1, toY: y, steps: 10)
            }
            try await drag(to: 400)
            try await app.waitUntil("the pane is about 400 wide") { abs(Self.preview($0).width - 400) < 3 }
            let wider = try #require(try await app.element(identifier: "preview.pane")).frame
            #expect(abs(wider.maxX - before.maxX) < 1, "its right edge stays at the window's: \(wider)")
            #expect(abs(wider.width - Self.preview(try await app.state()).width) < 1)
            try await app.waitUntil("the width is saved") { Self.preview($0).json["savedWidth"].double != nil }
            let saved = try #require(Self.preview(try await app.state()).json["savedWidth"].double)
            #expect(abs(saved - 400) < 3)

            // selecting something else leaves the chosen width alone
            try await app.click(identifier: Self.entry(fx, "photo.png"))
            try await Self.waitForImage(app)
            #expect(abs(Self.preview(try await app.state()).width - saved) < 1)
            try await app.click(identifier: Self.entry(fx, "Photos"))
            try await Self.waitForTitle(app, "Photos")
            #expect(abs(Self.preview(try await app.state()).width - saved) < 1)

            // as wide as three quarters of the window (1400 pt here), with the sidebar showing: the list gives way to a narrow strip
            try await drag(to: 2000)
            try await app.waitUntil("the pane reaches three quarters of the window") { Self.preview($0).width > 1000 }
            let widest = Self.preview(try await app.state()).width
            try await app.waitUntil("the widest width is saved") { abs(($0.feature("preview")["savedWidth"].double ?? 0) - widest) < 1.5 }
            let listAtWidest = try await Self.listWidth(app)
            #expect(abs(widest - 1050) <= 2, "the pane stops at 75% of the 1400 pt window: \(widest)")
            #expect(listAtWidest >= 159, "the list keeps its narrowest strip: pane \(widest), list \(listAtWidest)")

            // dragging the edge shut is the system's way of hiding an inspector: the same as ⇧⌘P, so it is remembered the same way
            try await drag(to: 100)
            try await app.waitUntil("dragged shut") { !Self.preview($0).shown }
            try await Task.sleep(for: .milliseconds(500))  // the closing animation and the debounced save
            var shut = Self.preview(try await app.state())
            #expect(!shut.userWants, "a pane the user closed is closed next time too")
            #expect(abs((shut.json["savedWidth"].double ?? 0) - widest) < 1.5, "the width it was dragged through on its way shut is not remembered")
            try await app.key("cmd+shift+p")
            try await app.waitUntil("shown again") { Self.preview($0).shown }
            shut = Self.preview(try await app.state())
            #expect(abs(shut.width - widest) < 1.5, "it comes back at the width it had: \(shut.width) vs \(widest)")
            try await Task.sleep(for: .milliseconds(800))  // the pane holds its width while it opens, then lets the edge be dragged

            // and back to 400 for the next launch
            try await drag(to: 400)
            try await app.waitUntil("about 400 again") { abs(Self.preview($0).width - 400) < 3 }
            try await Task.sleep(for: .milliseconds(600))  // the setting is written a moment after the drag ends
            let final = Self.preview(try await app.state()).width
            #expect(abs((Self.settings(ud)["width"] as? Double ?? 0) - final) <= 1, "kept in settings: \(Self.settings(ud)) for \(final)")
            finalWidth = final
        }

        // the next launch opens the pane at the width the user chose
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: ud) { app in
            let remembered = finalWidth
            do {
                try await app.waitUntil("the saved width is back") { abs(Self.preview($0).width - remembered) < 1.5 }
            } catch {
                let now = Self.preview(try await app.state())
                Issue.record("the pane opens \(now.width) wide, expected \(remembered); settings \(Self.settings(ud)) shown \(now.shown)")
            }
        }
    }

    @Test("a pane saved wider than the old 640 pt limit opens at that width,")
    func widePaneSurvivesRelaunch() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        let ud = try Self.userData()
        let dir = URL(fileURLWithPath: ud).appendingPathComponent("settings")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"visible":true,"width":1050}"#.utf8).write(to: dir.appendingPathComponent("preview.json"))
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: ud) { app in
            try await app.waitUntil("the pane opens at 1050, three quarters of the window") { Self.preview($0).shown && abs(Self.preview($0).width - 1050) < 2 }
            #expect(abs(Self.preview(try await app.state()).width - 1050) < 2)
            _ = try await app.screenshot("P1-preview-pane-wide")
        }
    }

    // MARK: actions

    @Test("Open opens the selection; the Where link shows the folder around it")
    func actions() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // a file: its default app (recorded, not launched, under e2e)
            try await app.click(identifier: Self.entry(fx, "notes.txt"))
            try await Self.waitForTitle(app, "notes.txt")
            try await app.click(label: "Open", role: "AXButton")
            try await app.waitUntil("notes.txt was opened") { $0.opened == [fx.path("notes.txt")] }

            // a folder: Open goes into it, like the Open command
            try await app.click(identifier: Self.entry(fx, "Photos"))
            try await Self.waitForTitle(app, "Photos")
            try await app.click(label: "Open", role: "AXButton")
            try await app.waitUntil("Photos is open") { $0.pane.path == fx.path("Photos") }

            // inside it, with nothing selected the pane shows the folder you are in: Where leads to its parent, selecting it
            try await app.waitUntil("the folder card of Photos") { Self.preview($0).target == "folder" && Self.preview($0).title == "Photos" }
            try await app.click(identifier: "preview.row:Where")
            try await app.waitUntil("back in the fixture, Photos selected") {
                $0.pane.path == fx.path && $0.pane.selectedNames == ["Photos"]
            }
        }
    }

    @Test("Open Full Size (the corner icon) is Quick Look: the system's panel opens on the selection and the same command closes it", .needsAwakeDisplay)
    func openFullSize() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.click(identifier: Self.entry(fx, "notes.txt"))
            try await Self.waitForTitle(app, "notes.txt")
            // the pane lays itself out for the text it now shows (a tenth of a second): the button is pressed where it comes to rest
            var places: [CGFloat] = []
            for _ in 0..<40 where places.count < 3 || Set(places.suffix(3)).count > 1 {
                try await Task.sleep(for: .milliseconds(100))
                places.append(try await app.elements().first { $0.label == "Open Full Size" && $0.role == "AXButton" }?.frame.minY ?? 0)
            }
            // Q1's `quicklook.toggle`, the same as ⌘Y and Space
            try await app.click(label: "Open Full Size", role: "AXButton")
            try await app.waitUntil("Quick Look shows notes.txt") { $0.feature("quicklook")["items"].strings == [fx.path("notes.txt")] }
            #expect(try await app.state().feature("quicklook")["visible"].bool == true)
            #expect(try await app.command("quicklook.toggle"), "the same command closes it again")
            try await app.waitUntil("Quick Look is closed") { $0.feature("quicklook")["visible"].bool == false }
        }
    }

    @Test("Open With lists the right-click menu's apps and opens with the one picked; More… copies the path and shows the file in Finder")
    func menus() async throws {
        let fx = try Fixture.make(Self.tree())
        let name = "se.test.\(UUID().uuidString.prefix(8))"
        defer { fx.delete() }
        @Sendable func pasteboard() -> NSPasteboard { NSPasteboard(name: NSPasteboard.Name(name)) }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_PASTEBOARD": name]) { app in
            try await app.click(identifier: Self.entry(fx, "notes.txt"))
            try await Self.waitForTitle(app, "notes.txt")

            // a popup is modal: an e2e app keeps the button's menu for the driver (`["Context Menu", …]`) instead of showing it
            func popUp(_ label: String) async throws -> [String] {
                let before = try await app.state().feature("contextmenu")["popups"].int ?? 0
                try await app.click(label: label, role: "AXButton")
                try await app.waitUntil("the \(label) menu was built") { ($0.feature("contextmenu")["popups"].int ?? 0) > before }
                return try await app.state().feature("contextmenu")["last"].array.map { $0["separator"].bool == true ? "-" : ($0["title"].string ?? "?") }
            }

            // Open With: C1's list — the default app first and marked, a divider, the others, "Other…" last
            let apps = try await popUp("Open With")
            let defaultTitle = try #require(apps.first, "\(apps)")
            #expect(defaultTitle.hasSuffix(" (default)") && apps.last == "Other…", "\(apps)")
            #expect(try await app.menu(["Context Menu", defaultTitle]).performed)
            try await app.waitUntil("opened with the default app") { $0.feature("openwith")["opened"].array.count == 1 }
            #expect(try await app.state().feature("openwith")["opened"].array[0]["paths"].strings == [fx.path("notes.txt")])

            // More…: Add to Drop Stack (DS1) · Copy Path (Edit ▸ Copy as Pathname — the app's pasteboard, never the developer's clipboard) ·
            // Show in Finder
            #expect(try await popUp("More…") == ["Add to Drop Stack", "Copy Path", "Show in Finder"])
            #expect(try await app.menu(["Context Menu", "Copy Path"]).performed)
            try await app.waitUntil("the path is on the clipboard") { _ in pasteboard().string(forType: .string) == fx.path("notes.txt") }
            _ = try await popUp("More…")
            #expect(try await app.menu(["Context Menu", "Show in Finder"]).performed)
            try await app.waitUntil("shown in Finder (recorded under e2e)") { Self.preview($0).json["revealed"].array.map(\.strings) == [[fx.path("notes.txt")]] }
        }
    }

    @Test("a folder's card says whose launcher apps it uses (LB1) and its link opens the setup sheet for that folder")
    func launcherCard() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.click(identifier: Self.entry(fx, "Photos"))
            try await Self.waitForTitle(app, "Photos")
            #expect(Self.preview(try await app.state()).json["sections"].strings == ["preview.launcher"])
            // E2EKit's launcher default is Terminal, set on the (fixture) home and used by every folder
            let summary = try await app.waitForElement("the launcher card") { $0.identifier == "preview.launcher.summary" }
            #expect(summary.text.hasPrefix("Uses the launcher from ") && summary.text.hasSuffix(": Terminal."), "\(summary.text)")
            let link = try #require(try await app.element(identifier: "preview.launcher.setup"))
            #expect(link.text == "Set apps just for Photos…")
            // a file has no such card
            try await app.click(identifier: Self.entry(fx, "notes.txt"))
            try await Self.waitForTitle(app, "notes.txt")
            #expect(try await app.element(identifier: "preview.launcher.summary") == nil)
            // the link opens LB1's sheet for the folder it names
            try await app.click(identifier: Self.entry(fx, "Photos"))
            try await Self.waitForTitle(app, "Photos")
            try await app.click(identifier: "preview.launcher.setup")
            _ = try await app.waitForSheetElement("the setup sheet") { $0.identifier == "launcher.save" }
            #expect(try await app.sheetElement(identifier: "launcher.sheet.title")?.text == "Apps for “Photos”")
            try await app.key("escape")
        }
    }

    @Test("arrowing through pictures faster than they decode: the ones stepped past are cancelled, only the last one is drawn, no renderer is left behind")
    func fastArrowing() async throws {
        var tree: [String: Fixture.Node] = [:]
        let picture = Self.png(320, 240)
        for index in 0..<40 { tree[String(format: "img-%02d.png", index)] = .data(picture) }
        let fx = try Fixture.make(tree)
        defer { fx.delete() }
        // every decode waits 400 ms once it has its slot: far slower than the arrow key
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_PREVIEW_DELAY_MS": "400"]) { app in
            try await app.click(identifier: Self.entry(fx, "img-00.png"))
            try await Self.waitForImage(app)
            let started = Date()
            for _ in 1..<40 { try await app.key("down") }
            let elapsed = Date().timeIntervalSince(started)
            try await Self.waitForTitle(app, "img-39.png")
            try await Self.waitForImage(app)
            try await app.waitUntil("the renderers stepped past are gone") { $0.feature("preview-image")["liveRenderers"].int == 1 }
            let stats = try await app.state().feature("preview-image")
            let decoded = stats["decoded"].int ?? -1, peak = stats["peakInFlight"].int ?? -1
            #expect(decoded >= 2 && decoded <= 4, "the first and the last picture, not the 38 in between: \(stats)")
            #expect(peak <= 2, "never more than two decodes at once: \(stats)")
            #expect((stats["cancelled"].int ?? 0) + decoded == (stats["requests"].int ?? -1), "every other request was cancelled: \(stats)")
            #expect(stats["inFlight"].int == 0)
            // the main thread answered every arrow key at once (39 driver round trips), it never waited for a decode
            #expect(elapsed < 39 * 0.4, "39 arrow keys took \(elapsed) s")
        }
    }

    @Test("a big photo is drawn small first, then in full detail — and the zoom you chose meanwhile stays")
    func twoPasses() async throws {
        let fx = try Fixture.make(["photo.png": .data(Self.png(3000, 2000)), "shot.png": .data(Self.png(1600, 900))])
        defer { fx.delete() }
        // every decode waits 1.5 s once it has its slot, so the first pass can be seen before the second one lands
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_PREVIEW_DELAY_MS": "1500"]) { app in
            try await app.click(identifier: Self.entry(fx, "photo.png"))
            try await app.waitUntil(timeout: 10, "the quick pass is on screen") {
                Self.preview($0).image["state"].string == "loaded" && Self.preview($0).image["bitmapSide"].int == 1280
            }
            var image = Self.preview(try await app.state()).image
            #expect(image["natural"]["width"].double == 3000 && image["status"].string == "3000 × 2000 · Fit", "the file's own size from the start: \(image)")
            try await app.key("cmd++")
            try await app.waitUntil("zoomed in") { Self.preview($0).image["fit"].bool == false }
            let zoomed = Self.preview(try await app.state()).image["zoomPercent"].double
            try await app.waitUntil(timeout: 10, "the detailed pass replaced it") { Self.preview($0).image["bitmapSide"].int == 3000 }
            image = Self.preview(try await app.state()).image
            #expect(image["fit"].bool == false && image["zoomPercent"].double == zoomed, "the zoom stayed: \(String(describing: zoomed)) → \(image)")
            #expect(image["natural"]["width"].double == 3000)

            // a screenshot is drawn once, as it is
            let before = try await app.state().feature("preview-image")["requests"].int ?? -1
            try await app.click(identifier: Self.entry(fx, "shot.png"))
            try await Self.waitForTitle(app, "shot.png")
            try await app.waitUntil(timeout: 10, "drawn") { Self.preview($0).image["state"].string == "loaded" }
            let stats = try await app.state()
            #expect(Self.preview(stats).image["bitmapSide"].int == 1600)
            #expect(stats.feature("preview-image")["requests"].int == before + 1, "one request for a small picture")
        }
    }

    @Test("a damaged picture says so in plain words where the picture would be; the card under it stays")
    func damagedPicture() async throws {
        let fx = try Fixture.make(["broken.png": "this is not a picture", "photo.png": .data(Self.png(80, 60))])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.click(identifier: Self.entry(fx, "broken.png"))
            try await app.waitUntil("the image renderer gave up on it") {
                Self.preview($0).renderer == "preview.image" && Self.preview($0).image["state"].string == "failed"
            }
            try await app.waitForText(identifier: "preview.message", equals: "This image can’t be shown. It may be damaged or unsupported.")
            let p = Self.preview(try await app.state())
            #expect(p.title == "broken.png" && p.rowLabels.contains("Where"), "the info card is still there: \(p.title) \(p.rowLabels)")
            // the next picture is drawn as usual
            try await app.key("down")
            try await Self.waitForTitle(app, "photo.png")
            try await Self.waitForImage(app)
        }
    }

    // MARK: what every renderer can rely on (and cannot do)

    @Test("a renderer is a guest: left alone while its file is unchanged, replaced when the file changes, let go of when the pane is away, and never able to widen the pane")
    func aRendererIsAGuest() async throws {
        let fx = try Fixture.make(["a.seprobe": "one", "b.seprobe": "two", "other.txt": "x", "Folder": .folder, "Folder/in.txt": "y"])
        defer { fx.delete() }
        // the probe renderer: a plain NSViewController (it cannot refresh in place) that wants to be 2,000 points wide
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_PREVIEW_PROBE": "1"]) { app in
            @Sendable func probe(_ state: AppState) -> (made: Int, loaded: Int, live: Int) {
                let p = state.feature("preview-probe")
                return (p["made"].int ?? -1, p["loaded"].int ?? -1, p["live"].int ?? -1)
            }
            try await app.click(identifier: Self.entry(fx, "a.seprobe"))
            try await app.waitUntil("the probe renders a.seprobe") { Self.preview($0).renderer == "preview.probe" && probe($0).loaded == 1 }
            try await app.waitForText(identifier: "preview.probe", equals: "probe 1")

            // it asked for 2,000 points: the pane keeps its one width, and the title under it is still inside the window
            var state = try await app.state()
            #expect(abs(Self.preview(state).width - Self.standardWidth) < 0.5, "the pane is \(Self.preview(state).width) wide")
            let windowWidth = Double(try #require(state.focusedWindow).width)
            let title = try #require(try await app.element(identifier: "preview.title"))
            #expect(Double(title.frame.minX) > windowWidth - Self.standardWidth && Double(title.frame.maxX) <= windowWidth, "the title: \(title.frame)")
            // and the renderer's own view starts at the pane's left edge: it was given the pane's room, not the room it asked for
            let label = try #require(try await app.element(identifier: "preview.probe"))
            #expect(Double(label.frame.minX) >= windowWidth - Self.standardWidth && Double(label.frame.maxX) <= windowWidth, "the renderer's view: \(label.frame)")

            // another file of the folder changes, a file appears: none of the renderer's business — the same controller stays
            try fx.write("other.txt", "changed, and longer")
            try fx.write("new.txt", "new")
            try await app.waitUntil("the list shows the new file") { $0.pane.visibleNames.contains("new.txt") }
            state = try await app.state()
            #expect(probe(state).made == 1 && probe(state).live == 1, "left alone: \(probe(state))")

            // its own file changes: a renderer that cannot refresh in place is replaced, and the NEW one is on screen
            try fx.write("a.seprobe", "one, saved again with more in it")
            try await app.waitUntil("a fresh controller for the changed file") { probe($0).made == 2 && probe($0).loaded == 2 }
            try await app.waitForText(identifier: "preview.probe", equals: "probe 2")
            try await app.waitUntil("the old one is gone") { probe($0).live == 1 }

            // the selection moves on: the renderer goes with it (a folder has the info card)
            try await app.click(identifier: Self.entry(fx, "Folder"))
            try await Self.waitForTitle(app, "Folder")
            try await app.waitUntil("no probe is left") { probe($0).live == 0 && Self.preview($0).renderer == nil }
            try await app.waitUntil("the folder is counted, and watched for it") { Self.preview($0).json["countedFolder"].string == fx.path("Folder") }

            // the pane is away (⇧⌘P): nothing is rendered, counted or watched for a pane nobody sees
            try await app.key("cmd+shift+p")
            try await app.waitUntil("hidden, and at rest") {
                !Self.preview($0).shown && Self.preview($0).target == "none" && Self.preview($0).json["countedFolder"].string == nil
            }
            try await app.click(identifier: Self.entry(fx, "b.seprobe"))
            try await app.waitUntil("b.seprobe is selected") { $0.pane.selectedNames == ["b.seprobe"] }
            try await app.click(identifier: Self.entry(fx, "Folder"))
            try await app.waitUntil("Folder is selected") { $0.pane.selectedNames == ["Folder"] }
            try await app.click(identifier: Self.entry(fx, "b.seprobe"))
            try await app.waitUntil("b.seprobe is selected again") { $0.pane.selectedNames == ["b.seprobe"] }
            state = try await app.state()
            #expect(probe(state).made == 2 && probe(state).live == 0, "no renderer was made for the hidden pane: \(probe(state))")
            #expect(Self.preview(state).renderer == nil && state.watchedFolders == 1, "only the pane's own folder is watched: \(state.watchedFolders)")

            // back: it picks up what is selected now
            try await app.key("cmd+shift+p")
            try await app.waitUntil("shown, with a renderer for b.seprobe") {
                Self.preview($0).shown && Self.preview($0).title == "b.seprobe" && probe($0).made == 3 && probe($0).live == 1
            }
            try await app.waitForText(identifier: "preview.probe", equals: "probe 3")

            // the column view takes the pane away: the same rest
            try await app.key("cmd+3")
            try await app.waitUntil("the column view: no renderer of the pane's is alive") { $0.pane.viewMode == "column" && probe($0).live == 0 }
            try await app.key("cmd+2")
            try await app.waitUntil("the list again: rendered again") { Self.preview($0).shown && probe($0).live == 1 && probe($0).made == 4 }
        }
    }

    // MARK: the column view previews the selection itself

    @Test("the column view hides the pane (it previews the selection itself) without forgetting the user's choice; other views bring it back")
    func columnViewHidesThePane() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.click(identifier: Self.entry(fx, "notes.txt"))
            try await Self.waitForTitle(app, "notes.txt")
            #expect(Self.preview(try await app.state()).shown)

            try await app.key("cmd+3")
            try await app.waitUntil("the column view, pane away") { $0.pane.viewMode == "column" && !Self.preview($0).shown }
            var p = Self.preview(try await app.state())
            #expect(p.userWants, "the pane is stepping aside, not turned off: ⇧⌘P's answer is kept")
            #expect(p.width == 0)

            try await app.key("cmd+1")
            try await app.waitUntil("icons, pane back") { $0.pane.viewMode == "icon" && Self.preview($0).shown }
            try await app.key("cmd+2")
            try await app.waitUntil("list, pane back at its width") {
                $0.pane.viewMode == "list" && abs(Self.preview($0).width - Self.standardWidth) < 0.5
            }
            p = Self.preview(try await app.state())
            #expect(p.userWants && p.shown)
        }
    }

    // MARK: a window too narrow

    @Test("a window too narrow for sidebar + a column + the pane can still be made narrow: the pane steps aside and comes back")
    func narrowWindow() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.click(identifier: Self.entry(fx, "notes.txt"))
            try await Self.waitForTitle(app, "notes.txt")
            let window = try #require(try await app.state().focusedWindow)
            func resize(_ width: Double) async throws -> CGRect {
                try await app.setFrame(CGRect(x: window.x, y: window.y, width: width, height: window.height))
            }
            // the roomy default is 300; a window under 1100 gets the compact 260
            _ = try await resize(1000)
            try await app.waitUntil("compact width") { Self.preview($0).shown && abs(Self.preview($0).width - Self.compactWidth) < 0.5 }

            // too narrow: the window keeps the size it was given (the pane does not hold it open) and the pane is away
            _ = try await resize(680)
            try await app.waitUntil("the pane stepped aside") { !Self.preview($0).shown }
            try await app.waitUntil("the window is 680 wide") { ($0.focusedWindow?.width ?? 0) == 680 }
            var p = Self.preview(try await app.state())
            #expect(p.userWants, "stepping aside is not the user's choice: ⇧⌘P still says shown")
            #expect(try await app.menu(["View", "Hide Preview"], perform: false).found, "the menu still offers to hide it")

            // wide enough again: it comes back at the width it had
            _ = try await resize(1000)
            try await app.waitUntil("back, compact") { Self.preview($0).shown && abs(Self.preview($0).width - Self.compactWidth) < 0.5 }
            p = Self.preview(try await app.state())
            #expect(p.userWants)
            _ = try await resize(1400)
            try await app.waitUntil("roomy again: 300") { abs(Self.preview($0).width - Self.standardWidth) < 0.5 }
        }
    }

    // MARK: tags

    @Test("Finder tags show in the info card as coloured dots with their names; an untagged item has no Tags row")
    func tags() async throws {
        let fx = try Fixture.make(["tagged.txt": "x", "plain.txt": "y"])
        defer { fx.delete() }
        try URL(fileURLWithPath: fx.path("tagged.txt")).setTagNamesForTest(["Red", "Work"])
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.click(identifier: Self.entry(fx, "plain.txt"))
            try await Self.waitForTitle(app, "plain.txt")
            try await Task.sleep(for: .milliseconds(300))
            #expect(Self.preview(try await app.state()).rows["Tags"] == nil)

            try await app.click(identifier: Self.entry(fx, "tagged.txt"))
            try await app.waitUntil("the tags are read") { Self.preview($0).rows["Tags"] != nil }
            let p = Self.preview(try await app.state())
            #expect(p.rows["Tags"] == "Red, Work")
            #expect(p.rowLabels.filter { $0 != "Lines" } == ["Created", "Modified", "Where", "Tags"], "Tags comes last (a text file also has the text renderer's Lines row, P2)")
            #expect(try await app.element(identifier: "preview.row:Tags")?.text == "Red, Work", "the tags are on screen (their dots are in the screenshot)")
        }
    }

    // MARK: the look

    @Test("light mode: an image in the pane")
    func lightScreenshot() async throws { try await screenshotRun(.light, name: "P1-preview-pane", folderName: "P1-preview-folder") }

    @Test("dark mode: the same pane, dark")
    func darkScreenshot() async throws { try await screenshotRun(.dark, name: "P1-preview-pane-dark", folderName: "P1-preview-folder-dark") }

    private func screenshotRun(_ appearance: Appearance, name: String, folderName: String) async throws {
        let fx = try Fixture.make(Self.tree())
        let home = try Fixture.makeHome(["Projects": .folder])
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, appearance: appearance) { app in
            try await app.click(identifier: Self.entry(fx, "photo.png"))
            try await app.waitUntil("photo.png is drawn") {
                Self.preview($0).title == "photo.png" && Self.preview($0).image["state"].string == "loaded"
            }
            try await Task.sleep(for: .milliseconds(300))
            let file = try await Self.shoot(app, name)
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
            #expect(size > 20_000, "the screenshot at \(file.path) looks empty (\(size) bytes)")

            try await app.click(identifier: Self.entry(fx, "Photos"))
            try await app.waitUntil("Photos card") { Self.preview($0).title == "Photos" && Self.preview($0).itemCount == 3 }
            try await Task.sleep(for: .milliseconds(300))
            _ = try await Self.shoot(app, folderName)
        }
    }

    /// A screenshot of the real glass: the compositor capture needs a display that is awake, so try again before settling for the
    /// flat in-process render (which `SE_ALLOW_FLAT_SCREENSHOTS=1` accepts, as on a locked screen).
    static func shoot(_ app: SuperExplorerApp, _ name: String) async throws -> URL {
        var url = try await app.screenshot(name)
        for _ in 0..<5 where await app.lastScreenshotMethod != .compositor {
            try await Task.sleep(for: .seconds(4))
            url = try await app.screenshot(name)
        }
        let method = await app.lastScreenshotMethod
        let note = await app.lastScreenshotNote ?? ""
        #expect(method == .compositor || Display.flatScreenshotsAllowed, "\(name): the screenshot has no Liquid Glass in it: \(note)")
        return url
    }
}
