import E2EKit
import Foundation
import Testing

/// P3 — Preview PDFs. Every test launches the real `dist/Super Explorer.app` on a fixture folder holding PDFs made by `PDFFixtures`
/// and drives it with real clicks and keys; what the renderer says about itself (`features.preview.rendererState`) is asserted next to
/// what the screen shows. AppKit buttons and fields are found by label / role and place (the driver cannot read the identifier of a
/// control's accessibility proxy, as in P1's image toolbar tests).
@Suite("P3 · Preview PDFs")
struct P3_PreviewPDFTests {
    // MARK: reading the pane

    struct PDF {
        let json: JSONValue
        var state: String { json["state"].string ?? "" }
        var pageCount: Int { json["pageCount"].int ?? 0 }
        var page: Int { json["page"].int ?? 0 }
        var pageLabel: String { json["pageLabel"].string ?? "" }
        var fit: Bool { json["fit"].bool ?? false }
        var zoomPercent: Double { json["zoomPercent"].double ?? 0 }
        var blockedActions: Int { json["blockedActions"].int ?? 0 }
        var openedLinks: [String] { json["openedLinks"].strings }
        var findLabel: String { json["find"]["label"].string ?? "" }
        var findState: String { json["find"]["state"].string ?? "" }
        var findCount: Int { json["find"]["count"].int ?? 0 }
        var findCurrent: Int? { json["find"]["current"].int }
        var findPage: Int? { json["find"]["currentPage"].int }
        var highlighted: Int { json["find"]["highlighted"].int ?? 0 }
        var findCapped: Bool { json["find"]["capped"].bool ?? false }
        var openMilliseconds: Int? { json["openMilliseconds"].int }
        var thumbnailsHidden: Bool { json["thumbnails"]["hidden"].bool ?? true }
        var thumbnailsWidth: Double { json["thumbnails"]["width"].double ?? 0 }
        var locked: Bool { json["locked"].bool ?? false }
        var lockError: Bool { json["lockError"].bool ?? false }
        var message: String { json["message"].string ?? "" }
        var keyboardInPDF: Bool { json["keyboardInPDF"].bool ?? false }
        var selection: String { json["selection"].string ?? "" }
        /// The actions of the context menu on the selected text (PDFKit's menu, as the preview shows it).
        var selectionMenu: [String] { json["selectionMenu"].strings }
    }

    static func digits(_ text: String) -> String { text.filter(\.isNumber) }
    static func pdf(_ state: AppState) -> PDF { PDF(json: state.feature("preview")["rendererState"]) }
    static func preview(_ state: AppState) -> JSONValue { state.feature("preview") }
    static func entry(_ fx: Fixture, _ name: String) -> String { "entry:\(fx.path(name))" }
    static let windowWidth = 1400.0

    /// Select a PDF and wait until the renderer is in `state`.
    static func select(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String, state: String = "loaded", timeout: TimeInterval = 10) async throws {
        try await app.click(identifier: entry(fx, name))
        try await app.waitUntil(timeout: timeout, "\(name) is \(state)") {
            Self.preview($0)["title"].string == name && Self.preview($0)["renderer"].string == "preview.pdf" && Self.pdf($0).state == state
        }
    }

    static func waitForPDF(_ app: SuperExplorerApp, _ what: String, timeout: TimeInterval = 10, _ predicate: @escaping @Sendable (PDF) -> Bool) async throws {
        try await app.waitUntil(timeout: timeout, what) { predicate(Self.pdf($0)) }
    }

    /// The pane's elements: everything right of the list.
    static func paneElements(_ app: SuperExplorerApp) async throws -> [UIElement] {
        let width = Self.preview(try await app.state())["width"].double ?? 300
        let left = windowWidth - width - 2
        return try await app.elements().filter { $0.frame.minX >= left }
    }

    static func button(_ app: SuperExplorerApp, _ label: String) async throws -> UIElement? {
        try await paneElements(app).first { $0.role == "AXButton" && $0.label == label }
    }

    /// The pane's own text field (Find, or the password): the toolbar's search field is up in the toolbar.
    static func field(_ app: SuperExplorerApp) async throws -> UIElement? {
        try await paneElements(app).first { $0.role == "AXTextField" && $0.frame.minY > 80 }
    }

    static func pressButton(_ app: SuperExplorerApp, _ label: String) async throws {
        let button = try #require(try await button(app, label), "the pane has a '\(label)' button")
        try await app.click(x: button.frame.midX, y: button.frame.midY)
    }

    /// The page area (the widest scroll area of the pane): a click here gives the PDF the keyboard.
    static func pageArea(_ app: SuperExplorerApp) async throws -> UIElement {
        let areas = try await paneElements(app).filter { $0.role == "AXScrollArea" }
        return try #require(areas.max { $0.frame.width < $1.frame.width })
    }

    static func focusPDF(_ app: SuperExplorerApp) async throws {
        let area = try await pageArea(app)
        try await app.click(x: area.frame.midX, y: area.frame.midY)
        try await waitForPDF(app, "the PDF has the keyboard") { $0.keyboardInPDF }
    }

    static func focusField(_ app: SuperExplorerApp) async throws {
        let field = try #require(try await field(app), "the pane has a text field")
        try await app.click(x: field.frame.midX, y: field.frame.midY)
    }

    /// The thumbnails the strip has made so far, top to bottom.
    static func thumbnails(_ app: SuperExplorerApp) async throws -> [UIElement] {
        let pane = try await paneElements(app)
        guard let strip = pane.first(where: { $0.role == "AXScrollArea" && $0.frame.width <= 70 }) else { return [] }
        return pane.filter { $0.role == "AXImage" && strip.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }.sorted { $0.frame.minY < $1.frame.minY }
    }

    /// PDFKit builds a page's accessibility elements a moment after the page is drawn: wait for the link's own element.
    static func waitForLinkElement(_ app: SuperExplorerApp, _ name: String) async throws {
        let deadline = Date().addingTimeInterval(8)
        while try await !paneElements(app).contains(where: { $0.role == "AXLink" }) {
            try #require(Date() < deadline, "\(name): the link never appeared in the accessibility tree")
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    static func userData() throws -> String {
        let url = URL(fileURLWithPath: "/private/tmp/se-ud-\(UUID().uuidString.lowercased().prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }

    /// A user-data folder whose saved preview pane is `width` wide.
    static func userData(previewWidth width: Double) throws -> String {
        let ud = try userData()
        let settings = URL(fileURLWithPath: ud).appendingPathComponent("settings", isDirectory: true)
        try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["visible": true, "width": width]).write(to: settings.appendingPathComponent("preview.json"))
        return ud
    }

    static func tree() -> [String: Fixture.Node] {
        ["report.pdf": .data(PDFFixtures.threePages()), "notes.txt": "plain notes"]
    }

    // MARK: the pages

    @Test("a PDF opens in the pane: pages fitted to the width, a strip of thumbnails, Page 1 of 3, a Pages row; the pane keeps its width")
    func opens() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.click(identifier: Self.entry(fx, "notes.txt"))
            try await app.waitUntil("the text file is shown") { Self.preview($0)["title"].string == "notes.txt" }
            let before = Self.preview(try await app.state())["width"].double ?? 0

            try await Self.select(app, fx, "report.pdf")
            let state = try await app.state()
            let p = Self.pdf(state)
            #expect(p.pageCount == 3)
            #expect(p.pageLabel == "Page 1 of 3")
            #expect(p.page == 1)
            #expect(p.fit, "the pages follow the width of the pane")
            #expect(!p.thumbnailsHidden && p.thumbnailsWidth == 60, "the strip of thumbnails stands left of the page")
            #expect(Self.preview(state)["width"].double == before, "a PDF never changes the width of the pane")
            #expect(Self.preview(state)["subtitle"].string?.hasPrefix("PDF document") == true)
            #expect(Self.preview(state)["rows"].array.contains { $0["label"].string == "Pages" && $0["value"].string == "3" })

            // the page really is PDFKit's: its text is in the accessibility tree
            let pane = try await Self.paneElements(app)
            #expect(pane.contains { $0.role == "AXStaticText" && $0.text == "Alpha" })
            #expect(pane.contains { $0.role == "AXStaticText" && $0.text == "Page 1 of 3" })
            #expect(try await Self.thumbnails(app).count == 3)
            let area = try await Self.pageArea(app)
            #expect(area.frame.maxX <= Self.windowWidth, "the page is not cut off on the right")

            // the next file takes the PDF away and leaves the pane where it was
            try await app.click(identifier: Self.entry(fx, "notes.txt"))
            try await app.waitUntil("the PDF is gone") { Self.preview($0)["renderer"].string != "preview.pdf" }
            #expect(Self.preview(try await app.state())["width"].double == before)
        }
    }

    @Test("Next / Previous Page, the thumbnails, Page Up / Page Down and scrolling move the page label")
    func navigation() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.select(app, fx, "report.pdf")
            #expect(try await Self.button(app, "Previous Page")?.enabled == false, "nothing before page 1")

            try await Self.pressButton(app, "Next Page")
            try await Self.waitForPDF(app, "Page 2 of 3 after Next Page") { $0.pageLabel == "Page 2 of 3" }
            #expect(try await Self.button(app, "Previous Page")?.enabled == true)
            try await Self.pressButton(app, "Next Page")
            try await Self.waitForPDF(app, "Page 3 of 3") { $0.pageLabel == "Page 3 of 3" }
            #expect(try await Self.button(app, "Next Page")?.enabled == false, "nothing after the last page")
            try await Self.pressButton(app, "Previous Page")
            try await Self.waitForPDF(app, "Page 2 of 3 after Previous Page") { $0.page == 2 }

            // a click on a thumbnail goes to that page
            let thumbs = try await Self.thumbnails(app)
            try #require(thumbs.count == 3)
            try await app.click(x: thumbs[0].frame.midX, y: thumbs[0].frame.midY)
            try await Self.waitForPDF(app, "Page 1 of 3 after the first thumbnail") { $0.page == 1 }

            // Page Down / Page Up, with the keyboard in the PDF
            try await Self.focusPDF(app)
            try await app.key("pagedown")
            try await Self.waitForPDF(app, "Page 2 after Page Down") { $0.page == 2 }
            try await app.key("pagedown")
            try await Self.waitForPDF(app, "Page 3 after Page Down") { $0.page == 3 }
            try await app.key("pagedown")
            #expect(Self.pdf(try await app.state()).page == 3, "Page Down at the end stays on the last page")
            try await app.key("pageup")
            try await Self.waitForPDF(app, "Page 2 after Page Up") { $0.page == 2 }
            try await app.key("pageup")
            try await Self.waitForPDF(app, "back on page 1") { $0.page == 1 }

            // scrolling with the arrow keys carries the label along
            for _ in 0..<80 {
                try await app.key("down")
                if Self.pdf(try await app.state()).page >= 2 { break }
            }
            #expect(Self.pdf(try await app.state()).page >= 2, "scrolling down far enough reaches page 2")

            // the View menu does what the buttons do
            let next = try await app.menu(["View", "Next Page"], perform: false)
            #expect(next.found && next.enabled)
        }
    }

    // MARK: find

    @Test("Find in PDF: matches are highlighted and counted, next / previous wrap, Esc clears, another file starts clean")
    func find() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.select(app, fx, "report.pdf")
            try await Self.focusField(app)
            try await app.type("Beta")
            try await Self.waitForPDF(app, "two matches for Beta") { $0.findState == "done" && $0.findCount == 2 }
            var p = Self.pdf(try await app.state())
            #expect(p.findLabel == "1 of 2")
            #expect(p.findCurrent == 1 && p.findPage == 2, "the first match is the one on page 2")
            #expect(p.highlighted == 2, "both matches are highlighted")
            try await Self.waitForPDF(app, "the first match is shown: page 2") { $0.page == 2 }
            #expect(try await Self.paneElements(app).contains { $0.role == "AXStaticText" && $0.text == "1 of 2" }, "the counter is on screen")

            try await app.key("return")
            try await Self.waitForPDF(app, "match 2 of 2") { $0.findLabel == "2 of 2" }
            #expect(Self.pdf(try await app.state()).findPage == 3)
            try await Self.waitForPDF(app, "Page 3 of 3") { $0.page == 3 }
            try await app.key("return")
            try await Self.waitForPDF(app, "wraps to 1 of 2") { $0.findLabel == "1 of 2" }
            try await app.key("shift+return")
            try await Self.waitForPDF(app, "Shift-Return goes back (wrapping) to 2 of 2") { $0.findLabel == "2 of 2" }
            try await Self.pressButton(app, "Previous Match")
            try await Self.waitForPDF(app, "Previous Match") { $0.findLabel == "1 of 2" }
            try await Self.pressButton(app, "Next Match")
            try await Self.waitForPDF(app, "Next Match") { $0.findLabel == "2 of 2" }

            // ⌘G is Edit ▸ Find Next in PDF; Find Previous in PDF has no key (⇧⌘G is Go to Folder) but is on the menu
            #expect(try await app.menu(["Edit", "Find Next in PDF"], perform: false).enabled)
            try await app.key("cmd+g")
            try await Self.waitForPDF(app, "⌘G wraps to 1 of 2") { $0.findLabel == "1 of 2" }
            let previous = try await app.menu(["Edit", "Find Previous in PDF"], perform: false)
            #expect(previous.found && previous.enabled)
            try await app.menu(["Edit", "Find Previous in PDF"])
            try await Self.waitForPDF(app, "Find Previous goes back (wrapping) to 2 of 2") { $0.findLabel == "2 of 2" }
            let lines = try await app.state().mainMenu.flatMap { $0.items }.filter { $0.key.contains("shift") && $0.key.contains("cmd") && !$0.key.contains("ctrl") && $0.key.hasSuffix("+g") }
            #expect(lines.allSatisfy { !$0.title.contains("PDF") }, "⇧⌘G is left to Go to Folder: \(lines.map(\.title))")

            // case-insensitive; a query with no hit says so
            try await Self.focusField(app)
            for _ in 0..<4 { try await app.key("delete") }
            try await app.type("ALPHA")
            try await Self.waitForPDF(app, "one match for ALPHA") { $0.findState == "done" && $0.findLabel == "1 of 1" }
            #expect(Self.pdf(try await app.state()).page == 1)
            for _ in 0..<5 { try await app.key("delete") }
            try await app.type("zzz")
            try await Self.waitForPDF(app, "no matches") { $0.findLabel == "No matches" }
            p = Self.pdf(try await app.state())
            #expect(p.findCount == 0 && p.highlighted == 0)

            // Esc clears the field and the highlights
            for _ in 0..<3 { try await app.key("delete") }
            try await app.type("Beta")
            try await Self.waitForPDF(app, "Beta again") { $0.findCount == 2 }
            try await app.key("escape")
            try await Self.waitForPDF(app, "the search is cleared") { $0.findState == "idle" && $0.highlighted == 0 }

            // Edit ▸ Find in PDF (⌥⌘F) puts the cursor in the field
            try await app.menu(["Edit", "Find in PDF"])
            try await app.type("Gamma")
            try await Self.waitForPDF(app, "Gamma found") { $0.findLabel == "1 of 1" && $0.findPage == 3 }

            // another selection ends the search and the next PDF starts clean
            try await app.click(identifier: Self.entry(fx, "notes.txt"))
            try await app.waitUntil("another file") { Self.preview($0)["renderer"].string != "preview.pdf" }
            try await Self.select(app, fx, "report.pdf")
            #expect(Self.pdf(try await app.state()).findState == "idle", "a new selection starts without the old search")
        }
    }

    // MARK: zoom

    @Test("zoom: Fit, − / + and View ▸ Zoom In / Out / to Fit / Actual Size, the same keys as the image preview")
    func zoom() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.select(app, fx, "report.pdf")
            var p = Self.pdf(try await app.state())
            #expect(p.fit)
            let fitPercent = p.zoomPercent
            #expect(try await app.menu(["View", "Zoom In"], perform: false).enabled)
            #expect(try await app.menu(["View", "Zoom to Fit"], perform: false).enabled == false, "already fitted")
            #expect(try await Self.button(app, "Zoom to Fit") == nil, "Fit has nothing to go back to")

            try await app.key("cmd++")
            try await Self.waitForPDF(app, "zoomed in") { !$0.fit && $0.zoomPercent > fitPercent }
            p = Self.pdf(try await app.state())
            #expect(p.zoomPercent.truncatingRemainder(dividingBy: 25) == 0, "the next step above Fit is a multiple of 25 %: \(p.zoomPercent)")
            #expect(try await Self.button(app, "Zoom to Fit") != nil, "the Fit button appears while zoomed")
            let first = p.zoomPercent
            try await app.key("cmd++")
            try await Self.waitForPDF(app, "one step more") { $0.zoomPercent == first + 25 }
            try await app.key("cmd+-")
            try await Self.waitForPDF(app, "one step back") { $0.zoomPercent == first }
            try await app.key("cmd+0")
            try await Self.waitForPDF(app, "actual size") { $0.zoomPercent == 100 && !$0.fit }
            try await Self.pressButton(app, "Zoom Out")
            try await Self.waitForPDF(app, "the Zoom Out button") { $0.zoomPercent == 75 }
            try await Self.pressButton(app, "Zoom In")
            try await Self.waitForPDF(app, "the Zoom In button") { $0.zoomPercent == 100 }
            try await app.key("cmd+9")
            try await Self.waitForPDF(app, "Fit") { $0.fit && $0.zoomPercent == fitPercent }
            #expect(try await Self.button(app, "Zoom to Fit") == nil)

            // the zoom survives a page change
            try await app.key("cmd++")
            try await Self.pressButton(app, "Next Page")
            try await Self.waitForPDF(app, "page 2, still zoomed") { $0.page == 2 && !$0.fit }
        }
    }

    // MARK: hard cases

    static let secret = "se-secret-7391"

    @Test("a locked PDF shows a lock and an Unlock field; a wrong password says so; the right one opens it; the password is never kept")
    func locked() async throws {
        let fx = try Fixture.make(["locked.pdf": .data(PDFFixtures.threePages(password: Self.secret)), "report.pdf": .data(PDFFixtures.threePages())])
        defer { fx.delete() }
        let ud = try Self.userData()
        defer { try? FileManager.default.removeItem(atPath: ud) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: ud) { app in
            try await Self.select(app, fx, "locked.pdf", state: "locked")
            var pane = try await Self.paneElements(app)
            #expect(pane.contains { $0.role == "AXStaticText" && $0.text == "This PDF is locked" })
            let unlock = try #require(pane.first { $0.role == "AXButton" && $0.label == "Unlock" })
            #expect(!unlock.enabled, "Unlock waits for a password")
            #expect(!pane.contains { $0.text == "Page 1 of 3" }, "nothing of the document shows while it is locked")
            #expect(Self.pdf(try await app.state()).pageCount == 0)

            // a wrong password
            try await Self.focusField(app)
            try await app.type("not-the-password")
            try await app.key("return")
            try await Self.waitForPDF(app, "the wrong password is refused") { $0.lockError }
            #expect(Self.pdf(try await app.state()).locked)
            pane = try await Self.paneElements(app)
            #expect(pane.contains { $0.role == "AXStaticText" && $0.text == "That password isn’t right." })

            // the right one, with the Unlock button (the field was emptied after the wrong try: nothing is left of it)
            try await Self.focusField(app)
            try await app.type(Self.secret)
            try await Self.pressButton(app, "Unlock")
            try await Self.waitForPDF(app, "the PDF is open") { $0.state == "loaded" }
            let p = Self.pdf(try await app.state())
            #expect(p.pageCount == 3 && p.pageLabel == "Page 1 of 3")
            #expect(try await Self.paneElements(app).contains { $0.role == "AXStaticText" && $0.text == "Alpha" })

            // the password is nowhere: not in the app's state, its log, or anything it wrote
            #expect(!"\(try await app.state().json)".contains(Self.secret))
            #expect(!app.logTail(lines: 100_000).contains(Self.secret))
            let enumerator = FileManager.default.enumerator(atPath: ud)
            while let relative = enumerator?.nextObject() as? String {
                let data = FileManager.default.contents(atPath: (ud as NSString).appendingPathComponent(relative)) ?? Data()
                #expect(data.range(of: Data(Self.secret.utf8)) == nil, "\(relative) keeps the password")
            }

            // leave and come back: the PDF is locked again (nothing was remembered)
            try await Self.select(app, fx, "report.pdf")
            try await Self.select(app, fx, "locked.pdf", state: "locked")
        }
    }

    @Test("a broken, an empty and a cut-off PDF say they cannot be shown; the next good one still opens")
    func broken() async throws {
        let good = PDFFixtures.threePages()
        let fx = try Fixture.make([
            "broken.pdf": "this is not a pdf at all", "empty.pdf": "", "cut.pdf": .data(Data(good.prefix(good.count / 3))),
            "ok.pdf": .data(good),
        ])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            for name in ["broken.pdf", "empty.pdf"] {
                try await Self.select(app, fx, name, state: "failed")
                let p = Self.pdf(try await app.state())
                #expect(p.message.hasPrefix("This PDF can’t be shown"), "\(name): \(p.message)")
                let pane = try await Self.paneElements(app)
                #expect(pane.contains { $0.role == "AXStaticText" && $0.text.hasPrefix("This PDF can’t be shown") })
                #expect(try await Self.button(app, "Next Page") == nil, "no page controls for a file that has no pages")
                #expect(Self.preview(try await app.state())["title"].string == name, "the title still names the file")
            }
            // a PDF cut off in the middle is whatever PDFKit can rebuild of it: pages or a message, never a hang or a crash
            try await app.click(identifier: Self.entry(fx, "cut.pdf"))
            try await app.waitUntil("the cut-off PDF settles") {
                Self.preview($0)["title"].string == "cut.pdf" && ["loaded", "failed"].contains(Self.pdf($0).state)
            }
            try await Self.select(app, fx, "ok.pdf")
            #expect(Self.pdf(try await app.state()).pageCount == 3, "a good PDF next to the broken ones is fine")
        }
    }

    @Test("a 2,000-page PDF opens fast, its thumbnails load lazily, Find reads every page without freezing the app")
    func longPDF() async throws {
        let fx = try Fixture.make(["long.pdf": .data(PDFFixtures.long(2000)), "report.pdf": .data(PDFFixtures.threePages())])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let started = Date()
            try await Self.select(app, fx, "long.pdf", timeout: 20)
            let wall = Date().timeIntervalSince(started)
            let p = Self.pdf(try await app.state())
            // (numbers are written the way the Mac's region writes them: "Page 1 of 2,000", "2.000", "2 000")
            #expect(p.pageCount == 2000 && Self.digits(p.pageLabel) == "12000" && p.pageLabel.hasPrefix("Page 1 of 2"), "\(p.pageLabel)")
            #expect((p.openMilliseconds ?? .max) < 2500, "the document opened in \(p.openMilliseconds ?? -1) ms")
            #expect(wall < 8, "select to drawn took \(wall) s")
            // lazy thumbnails: the strip has few images (a screenful), not 2,000
            let thumbs = try await Self.thumbnails(app)
            #expect(thumbs.count < 40, "\(thumbs.count) thumbnails were made")

            // Find walks all 2,000 pages on PDFKit's own thread: the app keeps answering while it does, and the hit is far away
            try await app.menu(["Edit", "Find in PDF"])  // (a 2,000-page tree is longer than the driver walks: the menu finds the field)
            try await app.type("unique-1877")
            var slowest = 0.0, answers = 0
            let deadline = Date().addingTimeInterval(60)
            while Date() < deadline {
                let asked = Date()
                let now = Self.pdf(try await app.state(light: true))
                slowest = max(slowest, Date().timeIntervalSince(asked))
                answers += 1
                if now.findState == "done" && now.findCount == 1 { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            let found = Self.pdf(try await app.state())
            #expect(found.findState == "done" && found.findCount == 1, "the search ended: \(found.findLabel)")
            #expect(found.findPage == 1877 && found.page == 1877 && Self.digits(found.pageLabel) == "18772000", "\(found.pageLabel)")
            #expect(slowest < 1.5, "the app answered within \(slowest) s every time (\(answers) questions) while 2,000 pages were searched")

            // a search that is still running stops when the file changes
            for _ in 0..<10 { try await app.key("delete") }
            try await app.type("Section")
            try await Self.select(app, fx, "report.pdf")
            #expect(Self.pdf(try await app.state()).findState == "idle")
            try await Self.select(app, fx, "long.pdf", timeout: 20)
            #expect(Self.pdf(try await app.state()).findState == "idle", "the old search does not come back")
        }
    }

    @Test("a search with more than 2,000 hits stops at 2,000 and says so")
    func cap() async throws {
        let pages = (1...450).map { ["Section \($0)"] + Array(repeating: "needle", count: 6) }
        let fx = try Fixture.make(["many.pdf": .data(PDFFixtures.make(pages: pages))])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.select(app, fx, "many.pdf", timeout: 20)
            try await app.menu(["Edit", "Find in PDF"])
            try await app.type("needle")
            try await Self.waitForPDF(app, "the search stops at the cap", timeout: 60) { $0.findState == "done" && $0.findCapped }
            let p = Self.pdf(try await app.state())
            #expect(p.findCount == 2000 && p.findLabel == "1 of 2000+")
            #expect(p.highlighted == 2000)
        }
    }

    @Test("a PDF over 48 MB is read by PDFKit page by page, never whole, and opens fast; cut to nothing while it is shown, the app lives and says so")
    func hugeFile() async throws {
        let big = PDFFixtures.raw(pages: [["Big file"], ["Second"]], padding: 60 * 1024 * 1024)
        let fx = try Fixture.make(["big.pdf": .data(big)])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.select(app, fx, "big.pdf", timeout: 20)
            let p = Self.pdf(try await app.state())
            #expect(p.pageCount == 2 && p.pageLabel == "Page 1 of 2")
            #expect((p.openMilliseconds ?? .max) < 2500, "opened in \(p.openMilliseconds ?? -1) ms")
            #expect(try await Self.paneElements(app).contains { $0.role == "AXStaticText" && $0.text == "Big file" })
            #expect(Self.preview(try await app.state())["subtitle"].string?.contains("MB") == true)

            // the file is cut to nothing under the document PDFKit reads on demand (a copy that was interrupted, a build that starts
            // over): the page not read yet is asked for at once, and the app neither crashes nor hangs — it reads the file again and
            // says what it found
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: fx.path("big.pdf")))
            try handle.truncate(atOffset: 0)
            try handle.close()
            if let next = try await Self.button(app, "Next Page") { try await app.click(x: next.frame.midX, y: next.frame.midY) }  // (gone already if the pane was quick)
            try await Self.waitForPDF(app, "the emptied file is said to be unreadable", timeout: 15) { $0.state == "failed" }
            #expect(Self.pdf(try await app.state()).message.contains("can’t be shown"))

            // and a good file written in its place is shown again
            try PDFFixtures.threePages().write(to: URL(fileURLWithPath: fx.path("big.pdf")))
            try await Self.waitForPDF(app, "the rewritten file is shown", timeout: 15) { $0.state == "loaded" && $0.pageCount == 3 }
        }
    }

    @Test("a PDF that is rewritten on disk is read again: new pages, the same zoom, the same search")
    func reload() async throws {
        let fx = try Fixture.make(["live.pdf": .data(PDFFixtures.make(pages: [["Alpha"], ["Beta"], ["Gamma"]]))])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.select(app, fx, "live.pdf")
            try await Self.pressButton(app, "Next Page")
            try await Self.waitForPDF(app, "page 2") { $0.page == 2 }
            try await app.key("cmd++")
            try await Self.waitForPDF(app, "zoomed") { !$0.fit }
            try await Self.focusField(app)
            try await app.type("Beta")
            try await Self.waitForPDF(app, "one Beta") { $0.findCount == 1 }

            // rewritten in place (truncate + write, as LaTeX does): five pages now, "Beta" on two of them
            let rewritten = PDFFixtures.make(pages: [["One"], ["Beta"], ["Three"], ["Four"], ["Beta again"]])
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: fx.path("live.pdf")))
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: rewritten)
            try handle.close()

            try await Self.waitForPDF(app, "the five-page version is shown", timeout: 15) { $0.pageCount == 5 && $0.findCount == 2 }
            let p = Self.pdf(try await app.state())
            #expect(p.pageLabel.hasSuffix("of 5"))
            #expect(!p.fit, "the zoom stays")
            #expect(Self.preview(try await app.state())["rows"].array.contains { $0["label"].string == "Pages" && $0["value"].string == "5" })

            // replaced by another file of the same name (written beside it and renamed over it, as most apps save): two pages now
            let replacement = URL(fileURLWithPath: fx.path(".live.pdf.tmp"))
            try PDFFixtures.make(pages: [["Replaced"], ["Beta"]]).write(to: replacement)
            _ = try FileManager.default.replaceItemAt(URL(fileURLWithPath: fx.path("live.pdf")), withItemAt: replacement)
            try await Self.waitForPDF(app, "the replaced file is shown", timeout: 15) { $0.pageCount == 2 && $0.findCount == 1 }
            let replaced = Self.pdf(try await app.state())
            #expect(replaced.state == "loaded" && replaced.page <= 2 && !replaced.fit, "still loaded, a page that exists, the zoom kept")
        }
    }

    @Test("a click on a web link opens it in the browser, once; opening, hovering, dragging and right-clicking open nothing")
    func webLink() async throws {
        let fx = try Fixture.make([
            // a link to a web address — and the document asks for another address the moment it is opened
            "web.pdf": .data(
                PDFFixtures.linked(
                    "/A << /S /URI /URI (https://se-test.invalid/click) >>", openAction: "<< /S /URI /URI (https://se-test.invalid/on-open) >>")),
            // the link annotation Core Graphics (every "Print to PDF") writes, plain http
            "printed.pdf": .data(PDFFixtures.make(pages: [["Printed"]], linkOnEveryPage: URL(string: "http://se-test.invalid/printed?a=1#b"))),
        ])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.select(app, fx, "web.pdf")
            let windowsBefore = try await app.state().windows.count
            let area = try await Self.pageArea(app)
            let (x, y) = (area.frame.midX, area.frame.midY)
            try await Task.sleep(for: .milliseconds(600))  // anything the document started on its own has started by now
            #expect(Self.pdf(try await app.state()).openedLinks.isEmpty, "opening the PDF opens nothing")

            // a drag across the link, and the secondary button on it, are not clicks
            try await app.drag(fromX: x, fromY: y, toX: x + 40, toY: y + 60)
            try await app.click(x: x, y: y, button: .right)
            try await Task.sleep(for: .milliseconds(400))
            #expect(Self.pdf(try await app.state()).openedLinks.isEmpty, "a drag and a right-click open nothing")

            // the click: the address goes to the browser (recorded under e2e), exactly once
            try await app.click(x: x, y: y)
            try await Self.waitForPDF(app, "the link was handed to the browser") { !$0.openedLinks.isEmpty }
            try await Task.sleep(for: .milliseconds(400))
            var state = try await app.state()
            #expect(Self.pdf(state).openedLinks == ["https://se-test.invalid/click"])
            #expect(Self.pdf(state).state == "loaded" && Self.pdf(state).page == 1, "the pane stayed where it was")
            #expect(state.opened.isEmpty && state.windows.count == windowsBefore, "nothing else was opened: \(state.opened)")

            try await Self.select(app, fx, "printed.pdf")
            let printed = try await Self.pageArea(app)
            try await app.click(x: printed.frame.midX, y: printed.frame.midY)
            try await Self.waitForPDF(app, "the http link was handed to the browser") { $0.openedLinks.count == 2 }
            state = try await app.state()
            #expect(Self.pdf(state).openedLinks.last == "http://se-test.invalid/printed?a=1#b")
        }
    }

    @Test("every other link does nothing, clicked or asked for by the file as it opens: script, file, app scheme, disguised or 10,000-byte address, launch, jump, named action, another PDF")
    func hostile() async throws {
        var tree: [String: Fixture.Node] = [:]
        for (name, link) in PDFFixtures.hostileLinks {
            tree["\(name).pdf"] = .data(PDFFixtures.linked(link, openAction: PDFFixtures.openAction(of: link), title: "Hostile"))
        }
        let fx = try Fixture.make(tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            for (kind, _) in PDFFixtures.hostileLinks {
                let name = "\(kind).pdf"
                try await Self.select(app, fx, name)
                let windowsBefore = try await app.state().windows.count
                try await Task.sleep(for: .milliseconds(400))  // whatever the file asks for as it opens has been asked for by now
                #expect(Self.pdf(try await app.state()).blockedActions == 0, "\(name): nothing was asked for before the click")
                let area = try await Self.pageArea(app)
                try await app.click(x: area.frame.midX, y: area.frame.midY)
                try await Self.waitForPDF(app, "\(name): the click was refused") { $0.blockedActions >= 1 }
                try await Task.sleep(for: .milliseconds(400))  // anything it would have started has started by now
                let state = try await app.state()
                #expect(Self.pdf(state).openedLinks.isEmpty, "\(name): nothing went to the browser: \(Self.pdf(state).openedLinks)")
                #expect(state.opened.isEmpty, "\(name): nothing was opened: \(state.opened)")
                #expect(state.windows.count == windowsBefore, "\(name): no window appeared")
                #expect(Self.pdf(state).state == "loaded" && Self.pdf(state).page == 1, "\(name): the pane stayed where it was")
            }
        }
    }

    @Test("VoiceOver's press on a link follows the rule of the click: a web link goes to the browser, every other link does nothing")
    func assistivePress() async throws {
        var tree: [String: Fixture.Node] = [
            "web.pdf": .data(
                PDFFixtures.linked(
                    "/A << /S /URI /URI (https://se-test.invalid/voiceover) >>", openAction: "<< /S /URI /URI (https://se-test.invalid/on-open) >>"))
        ]
        for (name, link) in PDFFixtures.hostileLinks {
            tree["\(name).pdf"] = .data(PDFFixtures.linked(link, openAction: PDFFixtures.openAction(of: link), title: "Hostile"))
        }
        let fx = try Fixture.make(tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // every other kind of link first: the press is refused, and nothing has gone to the browser by the end of them
            for (kind, _) in PDFFixtures.hostileLinks {
                let name = "\(kind).pdf"
                try await Self.select(app, fx, name)
                try await Self.waitForLinkElement(app, name)
                let before = Self.pdf(try await app.state()).blockedActions
                try await app.press(role: "AXLink")  // PDFKit's own element for the link: what VoiceOver activates
                try await Task.sleep(for: .milliseconds(300))  // anything it would have started has started by now
                let state = try await app.state()
                #expect(Self.pdf(state).openedLinks.isEmpty, "\(name): nothing went to the browser: \(Self.pdf(state).openedLinks)")
                #expect(state.opened.isEmpty, "\(name): nothing was opened: \(state.opened)")
                #expect(Self.pdf(state).state == "loaded" && Self.pdf(state).page == 1, "\(name): the pane stayed where it was")
                // a link with no action at all (the script one: PDFKit keeps no action for it) has nothing to press; the others are refused
                #expect(Self.pdf(state).blockedActions >= before, "\(name)")
                if kind != "javascript" { #expect(Self.pdf(state).blockedActions == before + 1, "\(name): the press was refused and counted") }
            }

            try await Self.select(app, fx, "web.pdf")
            try await Self.waitForLinkElement(app, "web.pdf")
            try await Task.sleep(for: .milliseconds(400))
            #expect(Self.pdf(try await app.state()).openedLinks.isEmpty, "opening the PDF opens nothing")
            try await app.press(role: "AXLink")
            try await Self.waitForPDF(app, "the pressed link was handed to the browser") { !$0.openedLinks.isEmpty }
            try await Task.sleep(for: .milliseconds(300))
            let state = try await app.state()
            #expect(Self.pdf(state).openedLinks == ["https://se-test.invalid/voiceover"], "once, and only the link's own address")
            #expect(state.opened.isEmpty && Self.pdf(state).blockedActions == 0)
        }
    }

    @Test("text that only reads like an address is not a link: a click opens nothing, and its context menu offers no Open Link, Quick Look or Compose")
    func textThatReadsLikeAnAddress() async throws {
        let fx = try Fixture.make([
            "text.pdf": .data(PDFFixtures.make(pages: [["Web", "www.se-test.invalid"], ["File", "file:///private/tmp/se-p3-no-such-target"], ["Mail", "me@se-test.invalid"]]))
        ])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.select(app, fx, "text.pdf")
            for (page, words) in ["www.se-test.invalid", "file:///private/tmp/se-p3-no-such-target", "me@se-test.invalid"].enumerated() {
                if page > 0 {
                    try await Self.pressButton(app, "Next Page")
                    try await Self.waitForPDF(app, "page \(page + 1)") { $0.page == page + 1 }
                }
                // PDFKit finds addresses in a page's text a moment after the page is drawn
                try await Task.sleep(for: .milliseconds(700))
                let area = try await Self.pageArea(app)
                let line = try #require(
                    try await Self.paneElements(app).first {
                        $0.role == "AXStaticText" && $0.text == words && area.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY))
                    }, "the line “\(words)” is on screen")
                // a click on the words (PDFKit takes them for a link and asks to follow it: refused), then a drag along the line selects them
                try await app.click(x: line.frame.midX, y: line.frame.midY)
                try await Task.sleep(for: .milliseconds(300))
                try await app.drag(fromX: line.frame.minX - 8, fromY: line.frame.midY, toX: line.frame.maxX + 8, toY: line.frame.midY)
                do {
                    try await Self.waitForPDF(app, "“\(words)” is selected") { $0.selection.contains(words) && !$0.selectionMenu.isEmpty }
                } catch {
                    let p = Self.pdf(try await app.state())
                    Issue.record("\(words): selection “\(p.selection)”, menu \(p.selectionMenu), line \(line.frame), blocked \(p.blockedActions)")
                    throw error
                }
                let state = try await app.state()
                let p = Self.pdf(state)
                #expect(p.openedLinks.isEmpty && state.opened.isEmpty, "\(words): a click on text opens nothing: \(p.openedLinks) \(state.opened)")
                #expect(p.selectionMenu.contains("copy:"), "\(words): the menu still copies: \(p.selectionMenu)")
                for opens in ["openRepresentedLink:", "_openPreview", "runActionForDictionary:", "submenuAction:", ""] {
                    #expect(!p.selectionMenu.contains(opens), "\(words): the menu has no line that opens something (\(opens)): \(p.selectionMenu)")
                }
                #expect(p.selectionMenu.allSatisfy { ["copy:", "copyLink:", "_rvMenuItemAction", "_searchInGoogle:", "zoomIn:", "zoomOut:", "_setActualSize:", "_setAutoSize:", "goToNextPage:", "goToPreviousPage:"].contains($0) }, "\(p.selectionMenu)")
            }
        }
    }

    @Test("holding ↓ through a folder of PDFs: the ones stepped past are let go, only the last is shown, a search dies with its PDF")
    func fastArrowing() async throws {
        var tree: [String: Fixture.Node] = ["zz-notes.txt": "plain notes"]
        let pdf = PDFFixtures.threePages()
        for index in 0..<30 { tree[String(format: "doc-%02d.pdf", index)] = .data(pdf) }
        let fx = try Fixture.make(tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.select(app, fx, "doc-00.pdf")
            try await Self.focusField(app)
            try await app.type("Beta")
            try await Self.waitForPDF(app, "a search in the first PDF") { $0.findCount == 2 }
            try await app.click(identifier: Self.entry(fx, "doc-00.pdf"))  // the keyboard back in the list
            for _ in 1..<30 { try await app.key("down") }
            try await app.waitUntil("the last PDF is shown") {
                Self.preview($0)["title"].string == "doc-29.pdf" && Self.pdf($0).state == "loaded"
            }
            try await app.waitUntil("the renderers stepped past are gone") { $0.feature("preview-pdf")["liveRenderers"].int == 1 }
            let stats = try await app.state().feature("preview-pdf")
            #expect((stats["peakInFlight"].int ?? 99) <= 2, "never more than two PDFs opened at once: \(stats)")
            #expect(stats["inFlight"].int == 0)
            #expect((stats["opened"].int ?? 0) + (stats["cancelled"].int ?? 0) == (stats["requests"].int ?? -1), "every request ended: \(stats)")
            #expect(Self.pdf(try await app.state()).findState == "idle", "the new PDF starts without the old search")

            // another kind of file: no PDF renderer is left at all
            try await app.key("down")
            try await app.waitUntil("the PDF renderer is released") {
                Self.preview($0)["title"].string == "zz-notes.txt" && $0.feature("preview-pdf")["liveRenderers"].int == 0
            }
        }
    }

    // MARK: split view and the keyboard

    @Test("split view: the pane previews the active pane's PDF; reading it leaves that pane active; ⌥⌘← and ⇧⌘P give the keyboard back to a list")
    func splitView() async throws {
        let fx = try Fixture.make(["a.pdf": .data(PDFFixtures.threePages()), "b.pdf": .data(PDFFixtures.threePages()), "c.txt": "c"])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.key("ctrl+cmd+2")
            try await SplitViewTests.waitForLayout(app, "right", panes: 2)
            func shows(_ name: String) async throws {
                try await app.waitUntil("the pane shows \(name)") {
                    Self.preview($0)["title"].string == name && Self.pdf($0).state == "loaded" && $0.feature("preview-pdf")["liveRenderers"].int == 1
                }
            }
            try await SplitViewTests.click(app, fx.path("a.pdf"), inPane: 1)
            try await shows("a.pdf")
            try await SplitViewTests.click(app, fx.path("b.pdf"), inPane: 2)
            try await shows("b.pdf")

            // a click into the preview belongs to no pane: the active one stays the active one
            try await Self.focusPDF(app)
            #expect(try await SplitViewTests.activeNumber(app) == 2)

            try await app.key("cmd+opt+left")
            try await SplitViewTests.waitForActive(app, 1)
            try await shows("a.pdf")
            try await Self.waitForPDF(app, "the keyboard left the PDF") { !$0.keyboardInPDF }

            // hiding the pane while the PDF has the keyboard: the active pane's list gets it, not nobody
            try await Self.focusPDF(app)
            try await app.key("cmd+shift+p")
            try await app.waitUntil("the pane is hidden") { Self.preview($0)["shown"].bool == false }
            try await app.key("down")
            try await app.waitUntil("↓ moves the selection of pane 1") {
                $0.focusedWindow?.activeTab?.panes.first?.selection.map { URL(fileURLWithPath: $0).lastPathComponent } == ["b.pdf"]
            }
        }
    }

    // MARK: the strip of thumbnails in a narrow and a wide pane

    @Test("in the narrowest pane the strip steps aside, View ▸ Show Page Thumbnails brings it back and is remembered; the pane never changes width")
    func narrowPane() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        let ud = try Self.userData(previewWidth: 240)
        defer { try? FileManager.default.removeItem(atPath: ud) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: ud) { app in
            try await Self.select(app, fx, "report.pdf")
            var state = try await app.state()
            #expect(Self.preview(state)["width"].double == 240)
            #expect(Self.pdf(state).thumbnailsHidden, "208 points are too few for a strip and a readable page")
            #expect(try await Self.thumbnails(app).isEmpty)
            let area = try await Self.pageArea(app)
            #expect(area.frame.width > 190, "the page takes the whole width: \(area.frame.width)")

            #expect(try await app.menu(["View", "Show Page Thumbnails"], perform: false).found)
            try await app.menu(["View", "Show Page Thumbnails"])
            try await Self.waitForPDF(app, "the strip is back") { !$0.thumbnailsHidden }
            state = try await app.state()
            #expect(Self.preview(state)["width"].double == 240, "the strip comes out of the page's room, not the pane's")
            #expect(try await app.menu(["View", "Hide Page Thumbnails"], perform: false).found)
            let saved = try Data(contentsOf: URL(fileURLWithPath: ud).appendingPathComponent("settings/preview-pdf.json"))
            #expect(try JSONSerialization.jsonObject(with: saved) as? [String: Bool] == ["thumbnails": true])

            // the choice holds for the next PDF and the next launch
            try await app.click(identifier: Self.entry(fx, "notes.txt"))
            try await Self.select(app, fx, "report.pdf")
            #expect(!Self.pdf(try await app.state()).thumbnailsHidden)
        }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: ud) { app in
            try await Self.select(app, fx, "report.pdf")
            #expect(!Self.pdf(try await app.state()).thumbnailsHidden, "remembered after a relaunch")
        }
    }

    @Test("a wide pane has the strip too, and the page grows with the pane")
    func widePane() async throws {
        let fx = try Fixture.make(Self.tree())
        defer { fx.delete() }
        let ud = try Self.userData(previewWidth: 600)
        defer { try? FileManager.default.removeItem(atPath: ud) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: ud) { app in
            try await Self.select(app, fx, "report.pdf")
            let p = Self.pdf(try await app.state())
            #expect(!p.thumbnailsHidden)
            #expect(Self.preview(try await app.state())["width"].double == 600)
            let area = try await Self.pageArea(app)
            #expect(area.frame.width > 450, "the page uses the room: \(area.frame.width)")
        }
    }

    // MARK: the look

    @Test("light mode: a PDF with a search in the pane")
    func lightScreenshot() async throws { try await screenshotRun(.light, name: "P3-preview-pdf") }

    @Test("dark mode: the same pane, dark")
    func darkScreenshot() async throws { try await screenshotRun(.dark, name: "P3-preview-pdf-dark") }

    private func screenshotRun(_ appearance: Appearance, name: String) async throws {
        let fx = try Fixture.make([
            "invoice-2026-11.pdf": .data(
                PDFFixtures.make(pages: [
                    ["INVOICE", "No. 2026-11", "Web app development", "Hosting, November", "Total"], ["Terms", "Payment within 30 days"], ["Thank you"],
                ])),
            "locked.pdf": .data(PDFFixtures.threePages(password: Self.secret)), "notes.txt": "plain notes",
        ])
        let home = try Fixture.makeHome(["Projects": .folder])
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, appearance: appearance) { app in
            try await Self.select(app, fx, "invoice-2026-11.pdf")
            try await Self.focusField(app)
            try await app.type("invoice")
            try await Self.waitForPDF(app, "the match") { $0.findState == "done" && $0.findCount == 1 }
            try await Task.sleep(for: .milliseconds(600))
            let file = try await Self.shoot(app, name)
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
            #expect(size > 20_000, "the screenshot at \(file.path) looks empty (\(size) bytes)")

            try await Self.select(app, fx, "locked.pdf", state: "locked")
            try await Task.sleep(for: .milliseconds(300))
            _ = try await Self.shoot(app, name.replacingOccurrences(of: "preview-pdf", with: "preview-pdf-locked"))
        }
    }

    @Test("a narrow pane in the screenshot")
    func narrowScreenshot() async throws {
        let fx = try Fixture.make(["invoice-2026-11.pdf": .data(PDFFixtures.make(pages: [["INVOICE", "No. 2026-11", "Web app development"], ["Terms"]]))])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        let ud = try Self.userData(previewWidth: 240)
        defer { try? FileManager.default.removeItem(atPath: ud) }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: ud) { app in
            try await Self.select(app, fx, "invoice-2026-11.pdf")
            try await Task.sleep(for: .milliseconds(500))
            _ = try await Self.shoot(app, "P3-preview-pdf-narrow")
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
