import AppKit
import E2EKit
import Foundation
import Testing

/// P4 — ZIP archives: the preview pane lists what is inside without extracting anything, and Extract Here / Extract To… unpack an
/// archive into a NEW folder as a transfer that ⌘Z undoes. Every test launches the real `dist/Super Explorer.app` on a fixture;
/// the archives are written byte by byte (`ZipWriter`), so the hostile ones are exactly what no archiver would make.
@Suite("P4 · Look inside ZIP archives and extract them")
struct P4_ArchivesTests {
    // MARK: fixtures

    /// `site.zip`: one top-level folder, as most archives are.
    static func siteArchive() -> Data {
        var zip = ZipWriter()
        zip.folder("site")
        zip.file("site/index.html", "<h1>Hello</h1>\n")
        zip.folder("site/css")
        zip.file("site/css/style.css", String(repeating: "body { margin: 0 }\n", count: 200), deflate: true)
        zip.folder("site/img")
        zip.file("site/img/logo.png", bytes: Array(P1_PreviewPaneTests.png(32, 32)))
        zip.file("site/README.md", "# Site\n")
        return zip.data()
    }

    /// `bundle.zip`: several things at the top (and what macOS adds, which is never shown).
    static func bundleArchive() -> Data {
        var zip = ZipWriter()
        zip.file("notes.txt", "notes\n")
        zip.file("report.csv", "a,b\n1,2\n")
        zip.file("docs/guide.md", "# Guide\n")  // a folder the archive never lists by itself
        zip.file("__MACOSX/._notes.txt", "resource fork")
        zip.file("docs/._guide.md", "resource fork")
        return zip.data()
    }

    static func manyFiles(_ count: Int, folder: String) -> Data {
        var zip = ZipWriter()
        for i in 1...count { zip.file("\(folder)/file-\(String(format: "%05d", i)).txt", "file \(i)\n") }
        return zip.data()
    }

    struct Env {
        let fx: Fixture
        let trash: Fixture
        let userData: Fixture
        var env: [String: String] { ["SE_TRASH_DIR": trash.path] }
        func delete() { fx.delete(); trash.delete(); userData.delete() }
    }

    static func makeEnv(_ tree: [String: Fixture.Node]) throws -> Env {
        Env(fx: try Fixture.make(tree), trash: try Fixture.make([:], prefix: "se-fixture-trash"), userData: try Fixture.make([:], prefix: "se-ud"))
    }

    static func withApp(_ env: Env, start: String? = nil, extra: [String: String] = [:], appearance: Appearance = .light, _ body: @Sendable (SuperExplorerApp) async throws -> Void) async throws {
        try await SuperExplorerApp.withApp(
            startPath: start ?? env.fx.path, userData: env.userData.path, appearance: appearance, env: env.env.merging(extra) { $1 }, body)
    }

    // MARK: helpers

    static func select(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String, expecting state: String = "loaded") async throws {
        try await app.click(identifier: P4.entry(fx, name))
        let title = (name as NSString).lastPathComponent
        try await app.waitUntil(timeout: 15, "\(name) is \(state) in the preview") {
            P4.preview($0)["title"].string == title && P4.preview($0)["renderer"].string == "preview.archive" && P4.renderer($0)["state"].string == state
        }
    }

    /// The rows of the list as "depth name" lines, top to bottom ("0 site", "1 css", …).
    static func rows(_ state: AppState) -> [String] {
        P4.renderer(state)["rows"].array.map { "\($0["depth"].int ?? 0) \($0["name"].string ?? "")" }
    }

    static func archives(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("archives") }

    /// Wait until `count` extractions have come to their end (landed, refused or cancelled).
    static func waitForExtractions(_ app: SuperExplorerApp, _ count: Int, timeout: TimeInterval = 30) async throws {
        try await app.waitUntil(timeout: timeout, "\(count) extraction(s) finished") {
            $0.feature("archives")["extractionsFinished"].int == count && $0.feature("transfers")["transfers"].array.isEmpty
        }
    }

    static func journal(_ app: SuperExplorerApp) async throws -> [String] {
        try await app.state().feature("fileops")["journal"].array.map { "\($0["op"].string ?? "")\($0["replay"].bool == true ? " (replay)" : "")" }
    }

    /// The digits of a count as the app wrote it ("12 000 items", "12,000 items" → "12000"): how thousands are grouped is the Mac's choice.
    static func digits(_ text: String?) -> String { String((text ?? "").filter(\.isNumber)) }

    /// The hidden working folders an operation may leave in `folder` if it does not clean up.
    static func leftovers(_ folder: String) -> [String] { P4.names(folder).filter { $0.hasPrefix(".se-") } }

    // MARK: looking inside

    @Test("a ZIP lists its contents — folders, files, sizes — without extracting anything; a row shows its packed size and date")
    func listing() async throws {
        let env = try Self.makeEnv(["site.zip": .data(Self.siteArchive()), "bundle.zip": .data(Self.bundleArchive()), "notes.txt": "x"])
        defer { env.delete() }
        let fx = env.fx
        try await Self.withApp(env) { app in
            try await Self.select(app, fx, "site.zip")
            var state = try await app.state()
            var r = P4.renderer(state)
            #expect(r["header"].string == "Inside the archive (not extracted)")
            #expect(r["count"].string == "7 items", "three folders and four files — \(r["count"])")
            // the lone top folder is open; folders first, then names the way Finder sorts
            #expect(Self.rows(state) == ["0 site", "1 css", "1 img", "1 index.html", "1 README.md"], "\(Self.rows(state))")
            #expect(r["detail"].string?.contains(" unpacked · ") == true && r["detail"].string?.hasSuffix(" packed") == true, "the archive's totals: \(r["detail"])")
            #expect(r["buttons"].strings == ["Extract Here", "Extract To…"])
            #expect(r["more"].string == "" && r["truncated"].bool == false)
            // the card under the list is still the file's
            #expect(P4.preview(state)["subtitle"].string?.hasPrefix("ZIP") == true, "\(P4.preview(state)["subtitle"])")
            #expect(P4.preview(state)["width"].double == 300, "the renderer never resizes the pane")

            // on screen
            var els = try await app.elements()
            #expect(els.text(identifier: "preview.archive.header") == "Inside the archive (not extracted)")
            #expect(els.text(identifier: "preview.archive.count") == "7 items")
            #expect(els.first { $0.role == "AXButton" && $0.label == "Extract Here" } != nil && els.first { $0.role == "AXButton" && $0.label == "Extract To…" } != nil)
            let pane = try #require(els.with(identifier: "preview.pane")).frame
            let list = try #require(els.with(identifier: "preview.archive.outline")).frame
            #expect(list.minX >= pane.minX && list.maxX <= pane.maxX, "the list stays inside the pane: \(list) in \(pane)")

            // open a folder (a real double-click on its row), select a file in it: its facts are under the list
            try await app.doubleClick(identifier: "archive.row:site/css")
            try await app.waitUntil("css is open") { Self.rows($0) == ["0 site", "1 css", "2 style.css", "1 img", "1 index.html", "1 README.md"] }
            try await app.click(identifier: "archive.row:site/css/style.css")
            try await app.waitUntil("style.css is selected in the list") { P4.renderer($0)["selected"].string == "site/css/style.css" }
            r = P4.renderer(try await app.state())
            let detail = r["detail"].string ?? ""
            #expect(detail.hasPrefix("4 KB · packed ") && detail.contains("2026"), "size · packed size · modified — \(detail)")
            els = try await app.elements()
            #expect(els.text(identifier: "archive.size:site/css/style.css") == "4 KB", "the Size column — \(els.text(identifier: "archive.size:site/css/style.css") ?? "nil")")
            // a folder's row: what it holds
            try await app.click(identifier: "archive.row:site/img")
            try await app.waitUntil("img is selected") { P4.renderer($0)["selected"].string == "site/img" }
            #expect(P4.renderer(try await app.state())["detail"].string?.hasPrefix("1 item · ") == true)
            try await app.doubleClick(identifier: "archive.row:site/css")
            try await app.waitUntil("css is closed again") { !Self.rows($0).contains("2 style.css") }

            // several things at the top, a folder the archive never names, and nothing of what macOS adds
            try await Self.select(app, fx, "bundle.zip")
            state = try await app.state()
            #expect(Self.rows(state) == ["0 docs", "0 notes.txt", "0 report.csv"], "\(Self.rows(state))")
            #expect(P4.renderer(state)["count"].string == "4 items", "docs, its guide.md and the two files: __MACOSX and ._ files are neither shown nor counted — \(P4.renderer(state)["count"])")

            // nothing was extracted by looking
            #expect(P4.names(fx.path) == ["bundle.zip", "notes.txt", "site.zip"], "\(P4.names(fx.path))")
            #expect(try await Self.archives(app)["extractionsStarted"].int == 0)
            // a text file is not an archive; the archive renderer goes when the selection does
            try await app.click(identifier: P4.entry(fx, "notes.txt"))
            try await app.waitUntil("no archive renderer is left") { P4.preview($0)["title"].string == "notes.txt" && $0.feature("archives")["liveRenderers"].int == 0 }
        }
    }

    @Test("1,000 entries are all listed and all extracted; 12,000 are cut at 10,000 with “and 2,000 more”; a 3 GB file with an archive at its end is listed at once")
    func bigArchives() async throws {
        let env = try Self.makeEnv(["thousand.zip": .data(Self.manyFiles(1000, folder: "data")), "many.zip": .data(Self.manyFiles(12_000, folder: "logs")), "small.txt": "x"])
        defer { env.delete() }
        let fx = env.fx
        // 3 GB that take no room on disk (a hole), then a real archive: only the table of contents at the end is read
        let huge = fx.path("huge.zip")
        FileManager.default.createFile(atPath: huge, contents: nil)
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: huge))
        try handle.truncate(atOffset: 3 * 1024 * 1024 * 1024)
        try handle.seekToEnd()
        try handle.write(contentsOf: Self.siteArchive())
        try handle.close()

        try await Self.withApp(env) { app in
            try await Self.select(app, fx, "thousand.zip")
            var r = P4.renderer(try await app.state())
            #expect(r["total"].int == 1000 && r["shown"].int == 1000 && r["truncated"].bool == false, "every entry was read — \(r["total"]) / \(r["shown"])")
            #expect(r["items"].int == 1001 && Self.digits(r["count"].string) == "1001" && r["count"].string?.hasSuffix(" items") == true, "1,000 files and their folder — \(r["count"])")
            #expect(r["rowCount"].int == 1001, "the folder is open: every file has a row — \(r["rowCount"])")
            #expect(r["more"].string == "")
            let rows = P4.renderer(try await app.state())["rows"].array
            #expect(rows.first?["name"].string == "data" && rows.dropFirst().first?["name"].string == "file-00001.txt")

            try await Self.select(app, fx, "many.zip")
            r = P4.renderer(try await app.state())
            #expect(r["total"].int == 12_000 && r["shown"].int == 10_000 && r["truncated"].bool == true, "\(r["total"]) / \(r["shown"])")
            let more = r["more"].string ?? ""
            #expect(more.hasPrefix("and ") && more.hasSuffix(" more") && Self.digits(more) == "2000", "“and 2,000 more” — \(more)")
            #expect(try await app.elements().text(identifier: "preview.archive.more") == more, "the line is on screen, under the list")
            #expect(r["rowCount"].int == 10_001, "10,000 files and their folder have a row — \(r["rowCount"])")
            #expect(r["items"].int == 12_001 && Self.digits(r["count"].string) == "12001", "the count is the whole archive's — \(r["count"])")

            let start = Date()
            try await Self.select(app, fx, "huge.zip")
            #expect(Date().timeIntervalSince(start) < 5, "3 GB cost nothing: only the end of the file is read")
            #expect(P4.renderer(try await app.state())["count"].string == "7 items")
            #expect(P4.preview(try await app.state())["subtitle"].string?.contains("3") == true)

            // 1,000 entries come out, every one
            try await Self.select(app, fx, "thousand.zip")
            try await app.click(label: "Extract Here", role: "AXButton")
            try await Self.waitForExtractions(app, 1, timeout: 60)
            let files = P4.names(fx.path("data"))
            #expect(files.count == 1000 && files.first == "file-00001.txt" && files.last == "file-01000.txt", "\(files.count) files")
            #expect(P4.text(fx.path("data/file-00500.txt")) == "file 500\n")
        }
    }

    @Test("a corrupt archive, a file that is no archive and an empty archive get a plain message, in the pane and when extracting")
    func corrupt() async throws {
        let whole = Self.siteArchive()
        let empty = ZipWriter()
        let env = try Self.makeEnv([
            "cut.zip": .data(whole.prefix(whole.count / 2)), "text.zip": "this is not an archive at all, only text\n", "nothing.zip": .data(Data()),
            "empty.zip": .data(empty.data()), "good.zip": .data(whole),
        ])
        defer { env.delete() }
        let fx = env.fx
        try await Self.withApp(env) { app in
            for name in ["cut.zip", "text.zip", "nothing.zip"] {
                try await Self.select(app, fx, name, expecting: "failed")
                let r = P4.renderer(try await app.state())
                #expect(r["message"].string == "This isn’t a ZIP archive, or it is damaged.", "\(name): \(r["message"])")
                #expect(r["buttons"].strings.isEmpty && r["rowCount"].int == 0, "\(name): nothing to list, nothing to extract from the pane")
            }
            #expect(try await app.elements().text(identifier: "preview.message") == "This isn’t a ZIP archive, or it is damaged.")

            // File ▸ Extract Here still says why, in a sheet, and leaves nothing behind
            try await Self.select(app, fx, "cut.zip", expecting: "failed")
            #expect(try await app.menu(["File", "Extract Here"]).performed)
            try await app.waitUntil("the sheet says why") { $0.feature("fileops")["alert"]["title"].string != nil }
            let alert = try await app.state().feature("fileops")["alert"]
            #expect(alert["title"].string == "“cut.zip” couldn’t be extracted.")
            #expect(alert["detail"].string == "It isn’t a ZIP archive, or it is damaged.", "\(alert["detail"])")
            try await app.command("fileops.alert.button-1")
            try await app.waitUntil("the sheet is gone") { $0.feature("fileops")["alert"].isNull }
            try await Self.waitForExtractions(app, 1)
            #expect(P4.names(fx.path) == ["cut.zip", "empty.zip", "good.zip", "nothing.zip", "text.zip"], "nothing was made: \(P4.names(fx.path))")
            #expect(try await Self.journal(app).isEmpty, "nothing to undo")

            // an archive with nothing in it is not damaged
            try await Self.select(app, fx, "empty.zip", expecting: "empty")
            #expect(P4.renderer(try await app.state())["message"].string == "This archive is empty.")
            // and a good one after all that still lists
            try await Self.select(app, fx, "good.zip")
        }
    }

    // MARK: extracting

    @Test("Extract Here makes a new folder next to the archive and selects it; doing it again makes “site 2”; ⌘Z removes the folder, ⇧⌘Z brings it back")
    func extractHereTwiceAndUndo() async throws {
        let env = try Self.makeEnv(["site.zip": .data(Self.siteArchive()), "bundle.zip": .data(Self.bundleArchive())])
        defer { env.delete() }
        let fx = env.fx
        try await Self.withApp(env) { app in
            try await Self.select(app, fx, "site.zip")
            // the button under the list (a real click)
            try await app.click(label: "Extract Here", role: "AXButton")
            try await app.waitUntil(timeout: 15, "the new folder is there and selected") { $0.pane.visibleNames.contains("site") && $0.pane.selectedNames == ["site"] }
            try await Self.waitForExtractions(app, 1)
            #expect(P4.tree(fx.path("site")) == ["README.md", "css", "css/style.css", "img", "img/logo.png", "index.html"], "\(P4.tree(fx.path("site")))")
            #expect(P4.text(fx.path("site/index.html")) == "<h1>Hello</h1>\n")
            #expect(P4.text(fx.path("site/css/style.css")) == String(repeating: "body { margin: 0 }\n", count: 200), "a deflated entry, unpacked exactly")
            #expect(FileManager.default.contents(atPath: fx.path("site/img/logo.png")) == P1_PreviewPaneTests.png(32, 32))
            #expect(P4.exists(fx.path("site.zip")), "the archive stays")
            #expect(Self.leftovers(fx.path).isEmpty, "no working folder is left: \(Self.leftovers(fx.path))")
            #expect(try await Self.journal(app) == ["extract"])
            try await app.waitUntil("Undo names it") { $0.feature("undo")["undoTitle"].string == "Undo Extract of “site.zip”" }
            #expect(try await app.menu(["Edit", "Undo Extract of “site.zip”"], perform: false).enabled, "the real Edit menu line")

            // the user works in the folder; extracting again must not touch it
            try fx.write("site/index.html", "MINE")
            try fx.write("site/mine.txt", "mine")
            try await Self.select(app, fx, "site.zip")
            try await app.click(label: "Extract Here", role: "AXButton")
            try await app.waitUntil(timeout: 15, "a second folder with its own name") { $0.pane.visibleNames.contains("site 2") && $0.pane.selectedNames == ["site 2"] }
            try await Self.waitForExtractions(app, 2)
            #expect(P4.text(fx.path("site/index.html")) == "MINE" && P4.text(fx.path("site/mine.txt")) == "mine", "never overwrites: the first folder is as the user left it")
            #expect(P4.text(fx.path("site 2/index.html")) == "<h1>Hello</h1>\n")
            #expect(P4.tree(fx.path("site 2")).count == 6)

            // an archive without a folder of its own gets one named after it
            try await Self.select(app, fx, "bundle.zip")
            #expect(try await app.command("archive.extract-here"))
            try await app.waitUntil(timeout: 15, "bundle/") { $0.pane.selectedNames == ["bundle"] }
            try await Self.waitForExtractions(app, 3)
            #expect(P4.tree(fx.path("bundle")) == ["docs", "docs/guide.md", "notes.txt", "report.csv"], "no __MACOSX, no ._ files: \(P4.tree(fx.path("bundle")))")

            // ⌘Z: the folder the last extraction made goes to the Trash (the test's own), nothing else moves
            try await app.waitUntil("its identity was taken") { $0.feature("undo")["captured"].int == 3 }
            try await app.key("cmd+z")
            try await app.waitUntil("bundle is gone") { !$0.pane.visibleNames.contains("bundle") && $0.feature("undo")["busy"].bool == false }
            #expect(!P4.exists(fx.path("bundle")) && P4.names(env.trash.path) == ["bundle"], "in the Trash: \(P4.names(env.trash.path))")
            #expect(P4.exists(fx.path("bundle.zip")) && P4.exists(fx.path("site")) && P4.exists(fx.path("site 2")))
            try await app.key("cmd+z")
            try await app.waitUntil("site 2 is gone") { !$0.pane.visibleNames.contains("site 2") && $0.feature("undo")["busy"].bool == false }
            #expect(P4.names(env.trash.path) == ["bundle", "site 2"])
            // ⇧⌘Z: back from the Trash
            try await app.key("cmd+shift+z")
            try await app.waitUntil("site 2 is back") { $0.pane.visibleNames.contains("site 2") && $0.feature("undo")["busy"].bool == false }
            #expect(P4.tree(fx.path("site 2")).count == 6 && P4.names(env.trash.path) == ["bundle"])
            try await app.key("cmd+z")
            try await app.waitUntil("and gone again") { !$0.pane.visibleNames.contains("site 2") && $0.feature("undo")["busy"].bool == false }

            // the first folder was changed by the user since: undo leaves it alone and says so
            try await app.waitUntil("the first extraction is next") { $0.feature("undo")["undoTitle"].string == "Undo Extract of “site.zip”" }
            try await app.key("cmd+z")
            try await app.waitUntil("a sheet explains") { $0.feature("fileops")["alert"]["title"].string != nil }
            let alert = try await app.state().feature("fileops")["alert"]
            #expect(alert["detail"].string?.contains("has changed since") == true, "\(alert)")
            try await app.command("fileops.alert.button-1")
            #expect(P4.text(fx.path("site/mine.txt")) == "mine", "the folder the user worked in is still there")
        }
    }

    @Test("zip-slip: an archive that reaches outside — ../, an absolute path, a link that points out — is refused whole and writes nothing anywhere")
    func zipSlip() async throws {
        let id = UUID().uuidString.prefix(8).lowercased()
        let outsideRelative = "se-p4-evil-\(id).txt", outsideAbsolute = "/private/tmp/se-p4-abs-\(id).txt"
        var dotdot = ZipWriter()
        dotdot.file("ok.txt", "fine")
        dotdot.file("../evil.txt", "escaped one level")
        dotdot.file("../../\(outsideRelative)", "escaped the fixture")
        var nested = ZipWriter()
        nested.file("a/b/../../../evil.txt", "escaped through the middle")
        var absolute = ZipWriter()
        absolute.file("ok.txt", "fine")
        absolute.file(outsideAbsolute, "absolute")
        var link = ZipWriter()
        link.link("out", to: "../..")
        link.file("out/evil.txt", "through the link")
        var through = ZipWriter()
        through.folder("sub")
        through.link("inner", to: "sub")  // a link that stays inside — and then an entry that is written through it
        through.file("inner/evil.txt", "through the link")
        var linkOnly = ZipWriter()
        linkOnly.file("ok.txt", "fine")
        linkOnly.link("passwd", to: "/etc/passwd")
        let env = try Self.makeEnv([
            "work/dotdot.zip": .data(dotdot.data()), "work/nested.zip": .data(nested.data()), "work/absolute.zip": .data(absolute.data()),
            "work/link.zip": .data(link.data()), "work/through.zip": .data(through.data()), "work/linkonly.zip": .data(linkOnly.data()), "keep.txt": "keep",
        ])
        defer {
            env.delete()
            try? FileManager.default.removeItem(atPath: "/private/tmp/\(outsideRelative)")
            try? FileManager.default.removeItem(atPath: outsideAbsolute)
        }
        let fx = env.fx
        let archives = ["absolute.zip", "dotdot.zip", "link.zip", "linkonly.zip", "nested.zip", "through.zip"]
        let expected: [String: String] = [
            "dotdot.zip": "“../evil.txt” would be written outside the folder it is extracted into, so nothing was extracted.",
            "nested.zip": "“a/b/../../../evil.txt” would be written outside the folder it is extracted into, so nothing was extracted.",
            "absolute.zip": "“\(outsideAbsolute)” would be written outside the folder it is extracted into, so nothing was extracted.",
            "link.zip": "“out” is a link to “../..”, outside the extracted folder, so nothing was extracted.",
            "through.zip": "“inner/evil.txt” would be written through a link, so nothing was extracted.",
            "linkonly.zip": "“passwd” is a link to “/etc/passwd”, outside the extracted folder, so nothing was extracted.",
        ]
        try await Self.withApp(env, start: fx.path("work")) { app in
            var finished = 0
            for name in archives {
                // the pane shows what is inside as text: looking is harmless
                try await Self.select(app, fx, "work/\(name)")
                // …and the button refuses
                try await app.click(label: "Extract Here", role: "AXButton")
                try await app.waitUntil("\(name): the sheet says why") { $0.feature("fileops")["alert"]["title"].string != nil }
                let alert = try await app.state().feature("fileops")["alert"]
                #expect(alert["title"].string == "“\(name)” couldn’t be extracted.")
                #expect(alert["detail"].string == expected[name], "\(name): \(alert["detail"])")
                try await app.command("fileops.alert.button-1")
                try await app.waitUntil("the sheet is gone") { $0.feature("fileops")["alert"].isNull }
                finished += 1
                try await Self.waitForExtractions(app, finished)
                // nothing at all was written: not inside, not one level up, not in /private/tmp, not at the absolute path
                #expect(P4.names(fx.path("work")) == archives, "\(name) left something in its folder: \(P4.names(fx.path("work")))")
                #expect(P4.names(fx.path) == ["keep.txt", "work"], "\(name) wrote next to its folder: \(P4.names(fx.path))")
                #expect(!P4.exists("/private/tmp/\(outsideRelative)") && !P4.exists(outsideAbsolute), "\(name) wrote outside the fixture")
            }
            #expect(try await Self.journal(app).isEmpty, "nothing happened, so there is nothing to undo")
            #expect(try await app.state().feature("undo")["canUndo"].bool == false)
        }
    }

    @Test("Extract To… asks for a folder and extracts there; cancelling does nothing")
    func extractTo() async throws {
        let env = try Self.makeEnv(["site.zip": .data(Self.siteArchive()), "Elsewhere": .folder, "Elsewhere/site": .folder, "Elsewhere/site/old.txt": "old"])
        defer { env.delete() }
        let fx = env.fx
        let pick = URL(fileURLWithPath: env.userData.path("e2e-extract-pick.json"))
        try await Self.withApp(env) { app in
            try await Self.select(app, fx, "site.zip")
            // the chooser is the system's: the test hands over its answer (first: Cancel)
            try Data(#"{"cancel": true}"#.utf8).write(to: pick)
            try await app.click(label: "Extract To…", role: "AXButton")
            try await app.waitUntil("the chooser was asked") { $0.feature("archives")["pickerAsked"].int == 1 }
            var a = try await Self.archives(app)
            #expect(a["pickerStart"].string == fx.path, "it starts in the archive's folder")
            #expect(a["pickerAnswer"].isNull && a["extractionsStarted"].int == 0, "cancelled: nothing starts")

            // File ▸ Extract To… with a folder chosen — one that already holds a "site"
            try Data(#"{"path": "\#(fx.path("Elsewhere"))"}"#.utf8).write(to: pick)
            #expect(try await app.menu(["File", "Extract To…"]).performed)
            try await Self.waitForExtractions(app, 1)
            a = try await Self.archives(app)
            #expect(a["pickerAsked"].int == 2 && a["pickerAnswer"].string == fx.path("Elsewhere"))
            #expect(P4.names(fx.path("Elsewhere")) == ["site", "site 2"], "a new folder with its own name: \(P4.names(fx.path("Elsewhere")))")
            #expect(P4.names(fx.path("Elsewhere/site")) == ["old.txt"], "the folder that was there is untouched")
            #expect(P4.tree(fx.path("Elsewhere/site 2")).count == 6)
            #expect(P4.names(fx.path) == ["Elsewhere", "site.zip"], "nothing next to the archive")
            let state = try await app.state()
            #expect(state.pane.path == fx.path && state.pane.selectedNames == ["site.zip"], "the pane stays where it was")
            #expect(try await Self.journal(app) == ["extract"])
            // ⌘Z reaches into the other folder
            try await app.waitUntil("its identity was taken") { $0.feature("undo")["captured"].int == 1 }
            try await app.key("cmd+z")
            try await app.waitUntil("undone") { $0.feature("undo")["canRedo"].bool == true && $0.feature("undo")["busy"].bool == false }
            #expect(P4.names(fx.path("Elsewhere")) == ["site"])
        }
    }

    @Test("the right-click menu and the File menu offer Extract Here / Extract To… for archives only; the menu's line extracts")
    func menus() async throws {
        let env = try Self.makeEnv(["site.zip": .data(Self.siteArchive()), "book.epub": .data(Self.bundleArchive()), "notes.txt": "x", "Folder": .folder])
        defer { env.delete() }
        let fx = env.fx
        try await Self.withApp(env) { app in
            let zipMenu = try await C1_ContextMenuTests.rightClick(app, identifier: P4.entry(fx, "site.zip"))
            let here = try #require(zipMenu.firstIndex(of: "Extract Here"), "\(zipMenu)")
            #expect(zipMenu[here + 1] == "Extract To…")
            // Finder's second block: Rename · Extract Here · Extract To… · Duplicate · Make Alias — no divider inside it
            let rename = try #require(zipMenu.firstIndex(of: "Rename")), duplicate = try #require(zipMenu.firstIndex(of: "Duplicate"))
            #expect(rename < here && here < duplicate, "in the file block, where Compress goes: \(zipMenu)")
            #expect(!zipMenu[rename...duplicate].contains("-"), "one block: \(zipMenu)")
            let line = try await app.menu(["File", "Extract Here"], perform: false)
            #expect(line.found && line.enabled && !line.hidden, "File ▸ Extract Here — \(line)")
            #expect(try await app.menu(["File", "Extract To…"], perform: false).enabled)

            // not for a text file, not for a folder, not for an archive together with something else
            let textMenu = try await C1_ContextMenuTests.rightClick(app, identifier: P4.entry(fx, "notes.txt"))
            #expect(!textMenu.contains("Extract Here") && !textMenu.contains("Extract To…"), "\(textMenu)")
            #expect(try await app.menu(["File", "Extract Here"], perform: false).hidden, "the File menu has no such line for a text file")
            #expect(try await app.menu(["File", "Extract To…"], perform: false).hidden)
            #expect(try await app.command("archive.extract-here") == false)
            let folderMenu = try await C1_ContextMenuTests.rightClick(app, identifier: P4.entry(fx, "Folder"))
            #expect(!folderMenu.contains("Extract Here"))
            try await app.click(identifier: P4.entry(fx, "site.zip"))
            try await app.click(identifier: P4.entry(fx, "notes.txt"), modifiers: [.cmd])
            try await app.waitUntil("two selected") { $0.pane.selectedNames.count == 2 }
            #expect(try await app.menu(["File", "Extract Here"], perform: false).hidden, "nor for an archive selected together with something else")

            // two archives (an .epub is a ZIP by another name): both are extracted, each into its own folder
            try await app.click(identifier: P4.entry(fx, "book.epub"))
            try await app.click(identifier: P4.entry(fx, "site.zip"), modifiers: [.cmd])
            try await app.waitUntil("two archives selected") { Set($0.pane.selectedNames) == ["book.epub", "site.zip"] }
            let both = try await C1_ContextMenuTests.rightClick(app, identifier: P4.entry(fx, "site.zip"))
            #expect(both.contains("Extract Here"))
            // the real menu item of the right-click menu
            #expect(try await app.menu(["Context Menu", "Extract Here"]).performed)
            try await Self.waitForExtractions(app, 2)
            #expect(P4.names(fx.path) == ["Folder", "book", "book.epub", "notes.txt", "site", "site.zip"], "\(P4.names(fx.path))")
            #expect(try await Self.journal(app) == ["extract", "extract"])
        }
    }

    @Test("an extraction is a transfer: it shows its progress, and Cancel stops it and leaves nothing; left alone it writes every byte")
    func transferAndCancel() async throws {
        // 3 MiB that do not compress (stored), so the throttle (a pause after every 256 KiB) makes the extraction take seconds
        let bytes: [UInt8] = {
            var bytes = [UInt8](repeating: 0, count: 3 * 1024 * 1024)
            var seed: UInt32 = 12345
            for i in bytes.indices {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                bytes[i] = UInt8(truncatingIfNeeded: seed >> 24)
            }
            return bytes
        }()
        var big = ZipWriter()
        big.file("big/first.txt", "first\n")
        big.file("big/blob.bin", bytes: bytes)
        let env = try Self.makeEnv(["big.zip": .data(big.data())])
        defer { env.delete() }
        let fx = env.fx
        try await Self.withApp(env, extra: ["SE_COPY_THROTTLE_MS": "150"]) { app in
            try await Self.select(app, fx, "big.zip")
            try await app.click(label: "Extract Here", role: "AXButton")
            try await app.waitUntil(timeout: 15, "the extraction is shown as a transfer") { $0.feature("transfers")["visible"].int == 1 }
            var row = try await app.state().feature("transfers")["transfers"][0]
            #expect(row["kind"].string == "extract")
            #expect(row["title"].string == "Extracting 1 item to “\(fx.name)”", "\(row["title"])")
            try await app.waitUntil("bytes are counted against the archive's own total") {
                let t = $0.feature("transfers")["transfers"][0]
                return (t["bytesDone"].double ?? 0) > 600 * 1024 && t["bytesTotal"].double == Double(3 * 1024 * 1024 + 6)
            }
            row = try await app.state().feature("transfers")["transfers"][0]
            #expect(row["current"].string == "blob.bin", "\(row["current"])")
            #expect(!P4.names(fx.path).contains("big"), "nothing shows under its name while it is being written")
            // Cancel
            try await app.command("transfers.test.cancel-1")
            try await Self.waitForExtractions(app, 1)
            #expect(try await Self.archives(app)["extractionsCancelled"].int == 1)
            #expect(P4.names(fx.path) == ["big.zip"], "a cancelled extraction leaves nothing: \(P4.names(fx.path))")
            #expect(Self.leftovers(fx.path).isEmpty)
            let state = try await app.state()
            #expect(state.feature("fileops")["alert"].isNull && state.feature("fileops")["alerts"].array.isEmpty, "a cancel is not a failure: no sheet")
            #expect(try await Self.journal(app).isEmpty)

            // the same archive, left to finish
            try await app.click(label: "Extract Here", role: "AXButton")
            try await Self.waitForExtractions(app, 2, timeout: 60)
            #expect(FileManager.default.contents(atPath: fx.path("big/blob.bin")) == Data(bytes), "every byte")
            #expect(P4.text(fx.path("big/first.txt")) == "first\n")
            #expect(try await Self.journal(app) == ["extract"])
        }
    }

    // MARK: screenshots

    @Test("light mode: an archive in the pane")
    func lightScreenshot() async throws { try await screenshotRun(.light, suffix: "") }

    @Test("dark mode: the same, dark")
    func darkScreenshot() async throws { try await screenshotRun(.dark, suffix: "-dark") }

    private func screenshotRun(_ appearance: Appearance, suffix: String) async throws {
        var zip = ZipWriter()
        zip.folder("website-export")
        for name in ["index.html", "about.html", "contact.html", "LICENSE"] { zip.file("website-export/\(name)", String(repeating: "<p>page</p>\n", count: 300), deflate: true) }
        zip.folder("website-export/css")
        zip.file("website-export/css/site.css", String(repeating: "a{}\n", count: 2000), deflate: true)
        zip.folder("website-export/img")
        for name in ["hero.png", "logo.png", "team.jpg"] { zip.file("website-export/img/\(name)", bytes: Array(P1_PreviewPaneTests.png(120, 90))) }
        zip.folder("website-export/js")
        zip.file("website-export/js/app.js", String(repeating: "console.log(1)\n", count: 900), deflate: true)
        let env = try Self.makeEnv(["website-export.zip": .data(zip.data()), "Projects": .folder, "invoice-2026-11.pdf": .sized(48_000), "notes.md": "# notes"])
        let home = try Fixture.makeHome(["Projects": .folder])
        defer { env.delete(); home.delete() }
        let fx = env.fx
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: env.userData.path, appearance: appearance, env: env.env) { app in
            try await Self.select(app, fx, "website-export.zip")
            try await app.doubleClick(identifier: "archive.row:website-export/img")
            try await app.waitUntil("img is open") { Self.rows($0).contains("2 hero.png") }
            try await app.click(identifier: "archive.row:website-export/img/hero.png")
            try await app.waitUntil("a row is selected") { P4.renderer($0)["selected"].string == "website-export/img/hero.png" }
            try await Task.sleep(for: .milliseconds(400))
            let file = try await P4.shoot(app, "P4-archive\(suffix)")
            let method = await app.lastScreenshotMethod
            #expect(method == .compositor || Display.flatScreenshotsAllowed, "the screenshot has no Liquid Glass in it")
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
            #expect(size > 20_000, "the screenshot at \(file.path) looks empty (\(size) bytes)")

            // after Extract Here: the new folder, selected
            try await app.click(label: "Extract Here", role: "AXButton")
            try await app.waitUntil(timeout: 15, "extracted and selected") { $0.pane.selectedNames == ["website-export"] }
            try await Self.waitForExtractions(app, 1)
            try await Task.sleep(for: .milliseconds(500))
            _ = try await P4.shoot(app, "P4-archive-extracted\(suffix)")
        }
    }
}
