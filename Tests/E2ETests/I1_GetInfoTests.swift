import AppKit
import E2EKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

/// I1 — Get Info. Every test launches the real `dist/Super Explorer.app` on a fixture and drives it with real mouse and key events.
/// A Get Info window is a window of its own: the driver reaches it by the window number the app reports in the `get-info` test state
/// (`app.overlay(number)`), reads its accessibility tree and clicks and types into it like a user. What the window SAYS is read from
/// the same lines the view draws (`state.features["get-info"].windows[i].rows`), and the disk is looked at directly.
@Suite("I1 · Get Info", .serialized)
struct I1_GetInfoTests {
    // MARK: fixtures and helpers

    struct Env {
        let fx: Fixture
        let home: Fixture
        let userData: Fixture
        let trash: Fixture
        func cleanup() {
            unlockEverything(at: fx.url)
            fx.delete()
            home.delete()
            userData.delete()
            trash.delete()
        }
        func path(_ name: String) -> String { fx.path(name) }
    }

    /// A 48 × 32 picture with a few coloured blocks, so the preview shows something.
    static func png(width: Int = 48, height: Int = 32) -> Data {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let colours: [(CGFloat, CGFloat, CGFloat)] = [(0.95, 0.35, 0.3), (0.25, 0.6, 0.9), (0.3, 0.75, 0.45), (0.95, 0.8, 0.25)]
        for (i, c) in colours.enumerated() {
            context.setFillColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
            context.fill(CGRect(x: i * width / 4, y: 0, width: width / 4, height: height))
        }
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    /// A PDF with `pages` empty pages.
    static func pdf(pages: Int) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 200, height: 280)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        for _ in 0..<pages {
            context.beginPDFPage(nil)
            context.setFillColor(red: 0.2, green: 0.45, blue: 0.85, alpha: 1)
            context.fill(CGRect(x: 20, y: 200, width: 160, height: 50))
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    static let tree: [String: Fixture.Node] = [
        "notes.md": "# Notes\nfirst\n",
        "Projects/a.bin": .sized(10_000), "Projects/sub/b.bin": .sized(20_000), "Projects/sub/c.txt": "hello",
        "photo.png": .data(png()), "doc.pdf": .data(pdf(pages: 3)),
        "one.txt": "1", "two.txt": "22", "three.txt": "333",
    ]

    static func makeEnv(_ extra: [String: Fixture.Node] = [:]) throws -> Env {
        var all = tree
        for (k, v) in extra { all[k] = v }
        return Env(
            fx: try Fixture.make(all), home: try Fixture.makeHome(), userData: try Fixture.make([:], prefix: "se-ud"),
            trash: try Fixture.make([:], prefix: "se-fixture-trash"))
    }

    static func launch<T: Sendable>(
        _ env: Env, startPath: String? = nil, appearance: Appearance = .light, _ body: (SuperExplorerApp) async throws -> T
    ) async throws -> T {
        try await SuperExplorerApp.withApp(
            startPath: startPath ?? env.fx.path, home: env.home.path, userData: env.userData.path, appearance: appearance,
            env: ["SE_TRASH_DIR": env.trash.path], body)
    }

    /// A test that locked something must not leave it locked: a locked file cannot be deleted.
    static func unlockEverything(at root: URL) {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return }
        for case var url as URL in walker {
            var values = URLResourceValues()
            values.isUserImmutable = false
            try? url.setResourceValues(values)
        }
    }

    static func row(_ env: Env, _ name: String) -> String { "entry:\(env.path(name))" }

    static func select(_ app: SuperExplorerApp, _ env: Env, _ names: [String]) async throws {
        try await select(app, paths: names.map(env.path))
    }

    static func select(_ app: SuperExplorerApp, paths: [String]) async throws {
        for (i, path) in paths.enumerated() { try await app.click(identifier: "entry:\(path)", modifiers: i == 0 ? [] : [.cmd]) }
        let expected = Set(paths.map { ($0 as NSString).lastPathComponent })
        try await app.waitUntil("\(expected) selected") { Set($0.pane.selectedNames) == expected }
    }

    // MARK: reading the app's answers

    static func info(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("get-info") }

    static func windows(_ app: SuperExplorerApp) async throws -> [JSONValue] { try await info(app)["windows"].array }

    static func window(_ app: SuperExplorerApp, _ path: String) async throws -> JSONValue? {
        try await windows(app).first { $0["targets"].strings == [path] }
    }

    /// Wait for the window of `path` to be up and to have read its item; returns it.
    @discardableResult
    static func waitWindow(_ app: SuperExplorerApp, _ path: String) async throws -> SuperExplorerApp.OverlayWindow {
        try await app.waitUntil("an info window for \(path) that has read it") {
            $0.feature("get-info")["windows"].array.contains { $0["targets"].strings == [path] && $0["hasLoaded"].bool == true }
        }
        let number = try #require(try await window(app, path)?["windowNumber"].int)
        return app.overlay(number)
    }

    static func waitCount(_ app: SuperExplorerApp, _ count: Int, _ why: String = "windows") async throws {
        try await app.waitUntil("\(count) info \(why)") { $0.feature("get-info")["count"].int == count }
    }

    static func rows(_ w: JSONValue?) -> [String: String] { (w?["rows"].object ?? [:]).compactMapValues(\.string) }

    static func digits(_ text: String?) -> String { (text ?? "").filter(\.isNumber) }

    static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    static func alert(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("fileops")["alert"] }

    // MARK: the disk

    static func xattrString(_ name: String, at path: String) -> String? {
        let size = getxattr(path, name, nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard getxattr(path, name, &buffer, size, 0, 0) == size else { return nil }
        return (try? PropertyListSerialization.propertyList(from: Data(buffer), options: [], format: nil)) as? String
    }

    static func hasXattr(_ name: String, at path: String) -> Bool { getxattr(path, name, nil, 0, 0, 0) >= 0 }

    static func mode(_ path: String) -> Int {
        Int((try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)??.intValue ?? -1)
    }

    // MARK: ⌘I

    @Test("⌘I (File ▸ Get Info) opens a Get Info window for the selected file: icon, name, kind and size, then Finder's sections")
    func opensForAFile() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            let file = env.path("notes.md")
            // no window yet, and the line is in the File menu with Finder's shortcut
            #expect(try await Self.info(app)["count"].int == 0)
            let line = try await app.state().menu("File")?.item("Get Info")
            #expect(line != nil && line?.key == "cmd+i", "the File menu has Get Info on ⌘I: \(String(describing: line))")

            try await Self.select(app, env, ["notes.md"])
            #expect(try await app.key("cmd+i") == "menu")
            let overlay = try await Self.waitWindow(app, file)
            // Last opened comes with the file's metadata, read off the main thread a moment after the window's first facts
            try await app.waitUntil("the metadata is read") {
                $0.feature("get-info")["windows"].array.first { $0["targets"].strings == [file] }?["metadataLoaded"].bool == true
            }
            let w = try #require(try await Self.window(app, file))

            #expect(w["title"].string == "notes.md Info")
            #expect(w["name"].string == "notes.md" && w["kind"].string == "Markdown Document")
            #expect(w["headerLine1"].string == "Markdown Document — 14 bytes")
            #expect(w["headerLine2"].string?.hasPrefix("Modified: Today at ") == true, "\(String(describing: w["headerLine2"]))")
            let rows = Self.rows(w)
            #expect(rows["kind"] == "Markdown Document" && rows["size"] == "14 bytes")
            #expect(w["secondary"]["size"].string?.hasSuffix("on disk") == true, "the size also says what it takes on disk")
            #expect(rows["where"] == env.fx.path, "Where is the folder that holds it")
            for key in ["created", "modified", "last-opened"] { #expect(rows[key] != nil && rows[key] != "--", "\(key) is filled: \(rows[key] ?? "nil")") }

            // Finder's sections in Finder's order; Comments and Open with start closed
            let sections = w["sections"].strings
            #expect(sections.first == "general" && sections.last == "permissions", "\(sections)")
            for needed in ["general", "name-extension", "comments", "open-with", "permissions"] { #expect(sections.contains(needed)) }
            let open = w["open"].strings
            #expect(open.contains("general") && open.contains("name-extension") && !open.contains("comments") && !open.contains("open-with"))
            #expect(w["key"].bool == true && w["visible"].bool == true)

            // the window itself: a header, the sections' triangles (stock disclosure buttons) and the name field
            let elements = try await overlay.elements()
            #expect(elements.first { $0.identifier == "get-info.header.name" }?.text == "notes.md")
            for title in ["General", "Name & Extension", "Comments", "Open with", "Sharing & Permissions"] {
                #expect(elements.contains { $0.role == "AXDisclosureTriangle" && $0.label == title }, "a disclosure triangle for \(title)")
            }
            #expect(elements.first { $0.identifier == "get-info.name-field" }?.text == "notes.md")
            #expect(elements.first { $0.identifier == "get-info.row.where" }?.role == "AXLink")
            // the browser behind it is still there, still the same
            #expect(try await app.state().pane.selectedNames == ["notes.md"])
            #expect(try await app.state().windows.count == 1)
        }
    }

    @Test("With nothing selected, ⌘I opens Get Info for the folder you are in; a second ⌘I on the same item brings its window forward")
    func nothingSelectedMeansTheFolder() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env, startPath: env.path("Projects")) { app in
            try await app.waitUntil("Projects is listed") { $0.pane.visibleNames == ["a.bin", "sub"] }
            #expect(try await app.state().pane.selectedNames.isEmpty)
            #expect(try await app.key("cmd+i") == "menu")
            try await Self.waitWindow(app, env.path("Projects"))
            let w = try #require(try await Self.window(app, env.path("Projects")))
            #expect(w["title"].string == "Projects Info" && w["isDirectory"].bool == true)
            // asking again for the same item does not open a second window
            try await app.key("cmd+i")
            try await Task.sleep(for: .milliseconds(300))
            try await Self.waitCount(app, 1)
        }
    }

    @Test("⌘W closes the Get Info window, not the browser window behind it")
    func commandWClosesTheInfoWindow() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            try await Self.select(app, env, ["notes.md"])
            try await app.key("cmd+i")
            let overlay = try await Self.waitWindow(app, env.path("notes.md"))
            #expect(try await overlay.key("cmd+w") == "window")
            try await Self.waitCount(app, 0)
            #expect(try await app.state().windows.count == 1, "the browser window is still there")
            #expect(try await app.state().pane.path == env.fx.path)

            // the menu line does the same: File ▸ Close Window closes the window in front, which is the info window
            try await app.key("cmd+i")
            try await Self.waitWindow(app, env.path("notes.md"))
            #expect(try await app.menu(["File", "Close Window"]).performed)
            try await Self.waitCount(app, 0)
            #expect(try await app.state().windows.count == 1, "the browser window is still there after the menu line too")

            // the Settings window is such a window too (it used to take the browser tab behind it)
            #expect(try await app.key("cmd+,") == "menu")
            #expect(try await app.menu(["File", "Close Window"]).performed)
            try await Task.sleep(for: .milliseconds(300))
            #expect(try await app.state().windows.count == 1, "⌘W in Settings closes Settings, not the browser window")
        }
    }

    // MARK: Where

    @Test("Where is a link: clicking it shows the item in its folder, selected")
    func whereRevealsTheItem() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env, startPath: env.path("Projects")) { app in
            let file = env.path("Projects/a.bin")
            try await Self.select(app, paths: [file])
            try await app.key("cmd+i")
            let overlay = try await Self.waitWindow(app, file)
            #expect(Self.rows(try await Self.window(app, file))["where"] == env.path("Projects"))
            // go somewhere else, then ask the window where the file is
            try await app.key("cmd+up")
            try await app.waitUntil("the pane is one level up") { $0.pane.path == env.fx.path }
            try await overlay.click(identifier: "get-info.row.where")
            try await app.waitUntil("back in Projects with a.bin selected") {
                $0.pane.path == env.path("Projects") && $0.pane.selectedNames == ["a.bin"]
            }
        }
    }

    // MARK: folders: counted live, in the background

    @Test("A folder says “Calculating…” and then “… on disk (N items)”; it follows the folder as files come and go; closing the window cancels the count")
    func folderSizeIsCountedLive() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            let folder = env.path("Projects")
            _ = try await app.command("get-info.test.hold-walks")
            try await Self.select(app, env, ["Projects"])
            try await app.key("cmd+i")
            var overlay = try await Self.waitWindow(app, folder)
            // the walk has not started: the window already shows what it knows and says so about the rest
            try await app.waitUntil("calculating") {
                $0.feature("get-info")["windows"][0]["sizeState"].string == "calculating"
            }
            var w = try #require(try await Self.window(app, folder))
            #expect(Self.rows(w)["size"] == "Calculating…", "\(Self.rows(w))")
            #expect(w["headerLine1"].string == "Folder", "no size in the header until it is known: \(String(describing: w["headerLine1"]))")
            #expect(try await Self.info(app)["walkStats"]["started"].int == 1)

            // closing the window cancels the count: no walk is left running for a window nobody sees
            try await overlay.key("cmd+w")
            try await Self.waitCount(app, 0)
            try await app.waitUntil("the walk was cancelled") { $0.feature("get-info")["walkStats"]["cancelled"].int == 1 }
            #expect(try await Self.info(app)["walkStats"]["finished"].int == 0)

            // open it again with the count free to run
            _ = try await app.command("get-info.test.release-walks")
            try await app.key("cmd+i")
            overlay = try await Self.waitWindow(app, folder)
            try await app.waitUntil("the count is done") { $0.feature("get-info")["windows"][0]["sizeState"].string == "done" }
            w = try #require(try await Self.window(app, folder))
            let text = try #require(Self.rows(w)["size"])
            // 4 items: a.bin, sub, b.bin, c.txt — 30,005 bytes of data, and "on disk" in whole blocks
            #expect(text.contains("on disk (") && text.hasSuffix("4 items)"), "\(text)")
            #expect(Self.digits(w["secondary"]["size"].string) == "30005", "the exact bytes: \(String(describing: w["secondary"]["size"]))")
            #expect(w["headerLine1"].string?.hasPrefix("Folder — ") == true)
            #expect(w["isDirectory"].bool == true && w["kind"].string == "Folder")
            let element = try await overlay.element(identifier: "get-info.row.size")
            #expect(element?.text.hasSuffix("4 items)") == true)

            // a file arrives in a folder below: the count follows, window still open
            try env.fx.write("Projects/sub/d.bin", String(repeating: "d", count: 5000))
            try await app.waitUntil("the window counts five items now") {
                $0.feature("get-info")["windows"][0]["rows"]["size"].string?.hasSuffix("5 items)") == true
            }
            w = try #require(try await Self.window(app, folder))
            #expect(Self.digits(w["secondary"]["size"].string) == "35005")
            try env.fx.remove("Projects/sub/b.bin")
            try await app.waitUntil("and four again") {
                $0.feature("get-info")["windows"][0]["rows"]["size"].string?.hasSuffix("4 items)") == true
            }
            #expect(Self.digits(try await Self.window(app, folder)?["secondary"]["size"].string) == "15005")
            #expect(try await Self.info(app)["walkStats"]["finished"].int ?? 0 >= 3)
        }
    }

    @Test("A folder renamed while it is being counted: the window follows it and the count still ends (it is not lost with the old name)")
    func renameWhileCounting() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            _ = try await app.command("get-info.test.hold-walks")
            try await Self.select(app, env, ["Projects"])
            try await app.key("cmd+i")
            try await Self.waitWindow(app, env.path("Projects"))
            try await app.waitUntil("calculating") { $0.feature("get-info")["windows"][0]["sizeState"].string == "calculating" }

            // renamed by another program while the count waits
            try env.fx.rename("Projects", to: "Work")
            try await Self.waitWindow(app, env.path("Work"))
            _ = try await app.command("get-info.test.release-walks")
            try await app.waitUntil("the count ends at the new name") {
                $0.feature("get-info")["windows"][0]["sizeState"].string == "done"
                    && $0.feature("get-info")["windows"][0]["rows"]["size"].string?.hasSuffix("4 items)") == true
            }
            #expect(try await Self.info(app)["windows"][0]["title"].string == "Work Info")
        }
    }

    // MARK: more info

    @Test("An image shows its dimensions, a PDF its pages — read off the main thread — and both show a preview")
    func moreInfoForImagesAndPDFs() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            let image = env.path("photo.png")
            try await Self.select(app, env, ["photo.png"])
            try await app.key("cmd+i")
            try await Self.waitWindow(app, image)
            try await app.waitUntil("the image's metadata is read") {
                $0.feature("get-info")["windows"][0]["rows"]["dimensions"].string != nil
            }
            var w = try #require(try await Self.window(app, image))
            #expect(Self.rows(w)["dimensions"] == "48 × 32")
            #expect(w["sections"].strings.contains("more-info") && w["open"].strings.contains("more-info"))
            #expect(w["kind"].string == "PNG image")
            try await app.waitUntil("a preview") { $0.feature("get-info")["windows"][0]["hasPreview"].bool == true }

            let pdf = env.path("doc.pdf")
            try await Self.select(app, env, ["doc.pdf"])
            try await app.key("cmd+i")
            try await Self.waitWindow(app, pdf)
            try await app.waitUntil("the PDF's pages") {
                $0.feature("get-info")["windows"].array.first { $0["targets"].strings == [pdf] }?["rows"]["pages"].string != nil
            }
            w = try #require(try await Self.window(app, pdf))
            #expect(Self.rows(w)["pages"] == "3")
            #expect(w["kind"].string == "PDF document")
            try await Self.waitCount(app, 2, "windows — one per item")
        }
    }

    // MARK: rename

    @Test("Renaming through the window renames the file on disk, journals it, and the window and the browser follow")
    func renameThroughTheWindow() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            let old = env.path("notes.md"), new = env.path("journal.md")
            try await Self.select(app, env, ["notes.md"])
            try await app.key("cmd+i")
            let overlay = try await Self.waitWindow(app, old)
            try await overlay.click(identifier: "get-info.name-field")
            try await overlay.key("cmd+a")
            try await overlay.type("journal.md")
            try await overlay.key("return")

            try await app.waitUntil("renamed on disk, the window follows") {
                $0.feature("get-info")["windows"].array.first?["targets"].strings == [new]
            }
            #expect(Self.exists(new) && !Self.exists(old))
            let w = try #require(try await Self.window(app, new))
            #expect(w["title"].string == "journal.md Info" && w["name"].string == "journal.md" && w["nameDraft"].string == "journal.md")
            #expect(try await Self.windows(app).count == 1, "the same window follows the file, no second one")
            // the app's own file operation: one journal entry, so ⌘Z (U1) can undo it
            let journal = try await app.state().feature("fileops")["journal"].array
            let last = try #require(journal.last)
            #expect(last["op"].string == "rename", "\(journal)")
            // the browser shows the new name
            try await app.waitUntil("the list shows the new name") { $0.pane.visibleNames.contains("journal.md") && !$0.pane.visibleNames.contains("notes.md") }
        }
    }

    @Test("Rename keeps Finder's rules: an empty name puts the old one back, a changed extension asks, a bad or taken name says so")
    func renameRules() async throws {
        let env = try Self.makeEnv(["report.txt": "r", "taken.txt": "t"])
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            let path = env.path("report.txt")
            try await Self.select(app, env, ["report.txt"])
            try await app.key("cmd+i")
            let overlay = try await Self.waitWindow(app, path)

            func typeName(_ text: String) async throws {
                try await overlay.click(identifier: "get-info.name-field")
                try await overlay.key("cmd+a")
                if text.isEmpty { try await overlay.key("delete") } else { try await overlay.type(text) }
                try await overlay.key("return")
            }

            // nothing typed: the old name is back and nothing happens
            try await typeName("")
            try await app.waitUntil("the old name is back") { $0.feature("get-info")["windows"][0]["nameDraft"].string == "report.txt" }
            #expect(Self.exists(path))

            // a name with a colon: the sheet says why, the old name is back
            try await typeName("a:b.txt")
            try await app.waitUntil("the sheet") { $0.feature("fileops")["alert"]["title"].string?.contains("can’t be used") == true }
            try await app.command("fileops.alert.button-1")
            try await app.waitUntil("the old name is back") { $0.feature("get-info")["windows"][0]["nameDraft"].string == "report.txt" }

            // a taken name
            try await typeName("taken.txt")
            try await app.waitUntil("the sheet") { $0.feature("fileops")["alert"]["title"].string == "The name “taken.txt” is already taken." }
            try await app.command("fileops.alert.button-1")
            #expect(Self.exists(path) && Self.exists(env.path("taken.txt")))

            // a changed extension asks first; "Keep .txt" is the default and leaves the name as it was
            try await typeName("report.csv")
            try await app.waitUntil("the extension question") { $0.feature("fileops")["alert"]["buttons"].strings == ["Keep .txt", "Use .csv"] }
            try await app.command("fileops.alert.button-1")
            try await app.waitUntil("nothing changed") { $0.feature("get-info")["windows"][0]["nameDraft"].string == "report.txt" }
            #expect(Self.exists(path) && !Self.exists(env.path("report.csv")))
            // and "Use .csv" does it
            try await typeName("report.csv")
            try await app.waitUntil("the extension question again") { $0.feature("fileops")["alert"]["buttons"].strings == ["Keep .txt", "Use .csv"] }
            try await app.command("fileops.alert.button-2")
            try await app.waitUntil("renamed") { $0.feature("get-info")["windows"].array.first?["targets"].strings == [env.path("report.csv")] }
            #expect(Self.exists(env.path("report.csv")) && !Self.exists(path))
            // one question per Return: the field losing the keyboard to the sheet never asks a second time (nor renames twice)
            let said = try await app.state().feature("fileops")["alerts"].array.compactMap { $0["title"].string }
            #expect(said.filter { $0.contains(".csv") }.count == 2, "\(said)")
            #expect(try await Self.alert(app)["title"].string == nil, "no question is left up")
        }
    }

    // MARK: several items

    @Test("⌘I with three items selected opens three staggered windows; each is its own window, and a second ⌘I opens no more")
    func severalItemsOpenStaggeredWindows() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            let names = ["one.txt", "two.txt", "three.txt"]
            try await Self.select(app, env, names)
            try await app.key("cmd+i")
            try await Self.waitCount(app, 3)
            for name in names { try await Self.waitWindow(app, env.path(name)) }
            let windows = try await Self.windows(app)
            #expect(Set(windows.compactMap { $0["windowNumber"].int }).count == 3, "three different windows")
            #expect(windows.allSatisfy { $0["title"].string?.hasSuffix(" Info") == true })
            // staggered: every window is down and to the right of the one before it (Finder's cascade), none exactly on another
            let frames = windows.map { (x: $0["frame"]["x"].double ?? 0, top: ($0["frame"]["y"].double ?? 0) + ($0["frame"]["height"].double ?? 0)) }
            for pair in zip(frames, frames.dropFirst()) {
                #expect(pair.1.x > pair.0.x && pair.1.top < pair.0.top, "\(frames)")
            }
            #expect(try await Self.info(app)["questionsAsked"].int == 0, "three windows are not worth a question")
            // ⌘I again on the same three: they come forward, no new windows
            try await app.key("cmd+i")
            try await Task.sleep(for: .milliseconds(300))
            try await Self.waitCount(app, 3)
        }
    }

    @Test("More than ten items: ⌘I asks first — all the windows, one summary window, or cancel; ⌃⌘I is the summary at any count")
    func manyItemsAsk() async throws {
        var many: [String: Fixture.Node] = [:]
        for i in 1...12 { many["many/f\(String(format: "%02d", i)).txt"] = .sized(i * 100) }
        let env = try Self.makeEnv(many)
        defer { env.cleanup() }
        try await Self.launch(env, startPath: env.path("many")) { app in
            try await app.waitUntil("12 files") { $0.pane.visibleNames.count == 12 }
            try await app.key("cmd+a")
            try await app.waitUntil("all selected") { $0.pane.selectionCount == 12 }
            // Cancel: nothing opens
            try await app.key("cmd+i")
            try await app.waitUntil("the question") { $0.feature("fileops")["alert"]["title"].string == "Do you want to open 12 info windows?" }
            let alert = try await Self.alert(app)
            #expect(alert["buttons"].strings == ["Open 12 Windows", "Show Summary", "Cancel"], "\(alert)")
            try await app.command("fileops.alert.button-3")
            try await Task.sleep(for: .milliseconds(300))
            try await Self.waitCount(app, 0)
            #expect(try await Self.info(app)["questionsAsked"].int == 1)

            // Show Summary: one window for the twelve
            try await app.key("cmd+i")
            try await app.waitUntil("the question again") { $0.feature("fileops")["alert"]["title"].string == "Do you want to open 12 info windows?" }
            try await app.command("fileops.alert.button-2")
            try await Self.waitCount(app, 1)
            try await app.waitUntil("the summary has read its items") { $0.feature("get-info")["windows"][0]["hasLoaded"].bool == true }
            var w = try #require(try await Self.windows(app).first)
            #expect(w["isSummary"].bool == true && w["targets"].strings.count == 12)
            #expect(w["name"].string == "12 items" && w["title"].string == "12 items Info", "\(String(describing: w["title"]))")
            #expect(w["summary"]["counted"].int == 12 && w["summary"]["folders"].int == 0)
            let rows = Self.rows(w)
            #expect(rows["kind"]?.contains("× 12") == true || rows["kind"]?.contains("12") == true, "the kinds: \(rows)")
            #expect(rows["where"] == env.path("many"), "one folder holds them all")
            // 100 + 200 + … + 1200 = 7,800 bytes of data
            try await app.waitUntil("the total") { Self.digits($0.feature("get-info")["windows"][0]["secondary"]["size"].string) == "7800" }
            #expect(w["sections"].strings == ["general"], "a summary has nothing that is about one file: \(w["sections"])")
            #expect(try await app.overlay(try #require(w["windowNumber"].int)).element(identifier: "get-info.header.name")?.text == "12 items")
            try await app.overlay(try #require(w["windowNumber"].int)).key("cmd+w")
            try await Self.waitCount(app, 0)

            // Open 12 Windows: twelve
            try await app.key("cmd+i")
            try await app.waitUntil("the question a third time") { $0.feature("fileops")["alert"]["title"].string == "Do you want to open 12 info windows?" }
            try await app.command("fileops.alert.button-1")
            try await Self.waitCount(app, 12)

            // ⌃⌘I is the summary with no question, here for three of them
            for window in try await Self.windows(app) { try await app.overlay(try #require(window["windowNumber"].int)).key("cmd+w") }
            try await Self.waitCount(app, 0)
            try await Self.select(app, paths: ["f01.txt", "f02.txt", "f03.txt"].map { env.path("many/\($0)") })
            // ⌃⌘I is in the command's extraKeys: the key router takes it before the menu bar does, as in the app (`sendEvent`)
            #expect(try await app.key("ctrl+cmd+i") == "router")
            try await Self.waitCount(app, 1)
            w = try #require(try await Self.windows(app).first)
            #expect(w["isSummary"].bool == true && w["name"].string == "3 items")
            #expect(try await Self.info(app)["questionsAsked"].int == 3, "no question for the summary")
        }
    }

    // MARK: the item changes under the window

    @Test("The window follows the item: renamed in another app it keeps its window, deleted it closes — and so does moving it to the Trash")
    func windowFollowsTheItem() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            try await Self.select(app, env, ["one.txt", "two.txt", "three.txt"])
            try await app.key("cmd+i")
            try await Self.waitCount(app, 3)
            for name in ["one.txt", "two.txt", "three.txt"] { try await Self.waitWindow(app, env.path(name)) }

            // renamed by another program: the same window, the new name — found by the file's identity, not its path
            try env.fx.rename("one.txt", to: "uno.txt")
            try await app.waitUntil("one.txt's window follows it to uno.txt") {
                $0.feature("get-info")["windows"].array.contains { $0["targets"].strings == [env.path("uno.txt")] && $0["title"].string == "uno.txt Info" }
            }
            try await Self.waitCount(app, 3)

            // changed by another program: size and date are read again
            let before = try #require(try await Self.window(app, env.path("two.txt")))
            #expect(Self.rows(before)["size"] == "2 bytes")
            try env.fx.write("two.txt", String(repeating: "x", count: 2000))
            try await app.waitUntil("two.txt reads 2,000 bytes") {
                // "2 KB (2,000 bytes)": the digits are the short size, then the exact bytes
                Self.digits($0.feature("get-info")["windows"].array.first { $0["targets"].strings == [env.path("two.txt")] }?["rows"]["size"].string) == "22000"
            }

            // deleted by another program: its window closes, the others stay
            try env.fx.remove("three.txt")
            try await app.waitUntil("three.txt's window is gone") {
                !$0.feature("get-info")["windows"].array.contains { $0["targets"].strings == [env.path("three.txt")] }
            }
            try await Self.waitCount(app, 2)

            // moved to the Trash from the browser (⌘⌫): that window closes too
            try await Self.select(app, env, ["two.txt"])
            try await app.key("cmd+delete")
            try await app.waitUntil("two.txt is gone from the folder") { !$0.pane.visibleNames.contains("two.txt") }
            try await Self.waitCount(app, 1)
            #expect(try await Self.window(app, env.path("uno.txt")) != nil)
        }
    }

    /// What every drive of these tests holds: a file, and a folder with something to count.
    static func fill(_ drive: DriveFixture) throws {
        try "on the drive".write(toFile: drive.path("report.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(atPath: drive.path("Folder/inner"), withIntermediateDirectories: true)
        try Data(count: 50_000).write(to: URL(fileURLWithPath: drive.path("Folder/inner/a.bin")))
    }

    @Test("A drive ejected while Get Info windows of its items are open: a count walking it stops (the eject is not refused as “in use”) and the windows close")
    func ejectedDriveClosesItsWindows() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        // a 4 MB disk image of our own stands in for a USB drive (`DriveFixture`: hidden from Finder, and a drive a killed test
        // process left mounted is detached before this one is made)
        let drive = try DriveFixture.attach()
        defer { drive.delete() }
        try Self.fill(drive)
        let mount = drive.mountPoint

        try await Self.launch(env, startPath: mount) { app in
            let file = mount + "/report.txt", folder = mount + "/Folder"
            try await app.waitUntil("the drive is listed") { $0.pane.visibleNames.contains("report.txt") }
            // the folder's count is held, so it is still "running" when the drive goes
            _ = try await app.command("get-info.test.hold-walks")
            try await Self.select(app, paths: [file, folder])
            try await app.key("cmd+i")
            try await Self.waitCount(app, 2)
            try await Self.waitWindow(app, file)
            try await Self.waitWindow(app, folder)

            #expect(drive.eject(), "the drive ejects: nothing of Get Info keeps it busy")
            try await Self.waitCount(app, 0, "windows once the drive is gone")
            try await app.waitUntil("the held count was stopped") { ($0.feature("get-info")["walkStats"]["cancelled"].int ?? 0) >= 1 }
            _ = try await app.command("get-info.test.release-walks")
        }
    }

    /// Two drives that look the same — same volume name, same files made in the same order, so the same file IDs: what a second
    /// copy of a backup stick is, and what a killed test's leftover image was to the next run. A file-ID bookmark of an item on the
    /// ejected one resolves to its twin (measured), so the window used to stay open, re-targeted at the other drive's file.
    @Test("A drive ejected while a look-alike drive is mounted: its Get Info windows close — none follows its item onto the other volume")
    func aWindowNeverFollowsItsItemOntoALookAlikeVolume() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        let drive = try DriveFixture.attach(volumeName: "SEI1Twin")
        defer { drive.delete() }
        let twin = try DriveFixture.attach(volumeName: "SEI1Twin")
        defer { twin.delete() }
        try Self.fill(drive)
        try Self.fill(twin)

        try await Self.launch(env, startPath: drive.mountPoint) { app in
            let file = drive.path("report.txt"), folder = drive.path("Folder")
            try await app.waitUntil("the drive is listed") { $0.pane.visibleNames.contains("report.txt") }
            try await Self.select(app, paths: [file, folder])
            try await app.key("cmd+i")
            try await Self.waitCount(app, 2)
            try await Self.waitWindow(app, file)
            try await Self.waitWindow(app, folder)

            #expect(drive.eject(), "the drive ejects")
            #expect(Self.exists(twin.path("report.txt")) && Self.exists(twin.path("Folder")), "the look-alike is still there, with the same items")
            do {
                try await Self.waitCount(app, 0, "windows once the drive is gone")
            } catch {
                let targets = try await Self.windows(app).map { $0["targets"].strings }
                Issue.record("the windows did not close; they show \(targets) — the twin drive is \(twin.mountPoint)")
                throw error
            }
            let journal = try await app.state().feature("fileops")["journal"].array
            #expect(journal.isEmpty, "nothing was moved or renamed: \(journal)")
        }
    }

    // MARK: comments

    @Test("Comments are Finder's comments: typed into the window they are saved in the file's own metadata, and read back")
    func commentsRoundTrip() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        let attribute = "com.apple.metadata:kMDItemFinderComment"
        try await Self.launch(env) { app in
            let file = env.path("one.txt")
            try await Self.select(app, env, ["one.txt"])
            try await app.key("cmd+i")
            let overlay = try await Self.waitWindow(app, file)
            // the section starts closed: open it with its triangle
            try await overlay.click(label: "Comments", role: "AXDisclosureTriangle")
            try await app.waitUntil("the section is open") { $0.feature("get-info")["windows"][0]["open"].strings.contains("comments") }
            try await overlay.waitForElement(identifier: "get-info.comment")
            // another program's attribute on the same file must survive the comment
            let other = Array("keep me".utf8)
            #expect(setxattr(file, "com.example.se-i1", other, other.count, 0, 0) == 0)
            try await overlay.click(identifier: "get-info.comment")
            try await overlay.type("Check the totals")
            // leaving the field saves it
            try await overlay.click(identifier: "get-info.name-field")
            try await app.waitUntil("the comment is saved") { $0.feature("get-info")["windows"][0]["commentsSaved"].int == 1 }
            #expect(Self.xattrString(attribute, at: file) == "Check the totals", "the same attribute Finder and Spotlight read")
            #expect(try await Self.window(app, file)?["comment"].string == "Check the totals")
            // the form Finder writes: a binary property list
            let size = getxattr(file, attribute, nil, 0, 0, 0)
            var bytes = [UInt8](repeating: 0, count: max(size, 0))
            #expect(size > 8 && getxattr(file, attribute, &bytes, size, 0, 0) == size && String(decoding: bytes.prefix(8), as: UTF8.self) == "bplist00")
            #expect(Self.hasXattr("com.example.se-i1", at: file), "the other attribute is still there")

            // a comment written by another program shows up in the open window
            let plist = try PropertyListSerialization.data(fromPropertyList: "Changed elsewhere", format: .binary, options: 0)
            #expect(setxattr(file, attribute, (plist as NSData).bytes, plist.count, 0, 0) == 0)
            try env.fx.write("one.txt", "1 changed")  // the folder's event makes the window read again
            try await app.waitUntil("the new comment") { $0.feature("get-info")["windows"][0]["comment"].string == "Changed elsewhere" }
        }
    }

    // MARK: open with

    @Test("Open with lists the apps for the file, the default first; choosing one is for this file only; Change All… asks first")
    func openWith() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            let file = env.path("one.txt")
            try await Self.select(app, env, ["one.txt"])
            try await app.key("cmd+i")
            let overlay = try await Self.waitWindow(app, file)
            try await app.waitUntil("the apps are listed") { !($0.feature("get-info")["windows"][0]["apps"].array.isEmpty) }
            var w = try #require(try await Self.window(app, file))
            let apps = w["apps"].array
            #expect(apps.first?["isDefault"].bool == true && apps.filter { $0["isDefault"].bool == true }.count == 1, "the default app comes first, once")
            #expect(w["currentApp"].string == apps.first?["name"].string)
            let defaultPath = try #require(apps.first?["path"].string)
            let attribute = "com.apple.LaunchServices.OpenWith"
            #expect(!Self.hasXattr(attribute, at: file))

            // another app, for this file alone: written the way Finder writes it, and the window says so
            _ = try await app.command("get-info.test.open-with.other")
            try await app.waitUntil("another app is chosen") { !($0.feature("get-info")["windows"][0]["chosenApp"].string ?? "").isEmpty }
            w = try #require(try await Self.window(app, file))
            let chosen = try #require(w["chosenApp"].string)
            #expect(chosen != defaultPath && w["currentApp"].string != apps.first?["name"].string)
            #expect(Self.hasXattr(attribute, at: file), "this file remembers its app")
            // choosing the default again removes it
            _ = try await app.command("get-info.test.open-with.default")
            try await app.waitUntil("back to the default") { ($0.feature("get-info")["windows"][0]["chosenApp"].string ?? "x").isEmpty }
            #expect(!Self.hasXattr(attribute, at: file))

            // Change All…: a question first; Cancel changes nothing, Continue asks LaunchServices (under e2e it only writes it down)
            try await overlay.click(label: "Open with", role: "AXDisclosureTriangle")
            try await overlay.waitForElement(identifier: "get-info.change-all")
            try await overlay.click(identifier: "get-info.change-all")
            try await app.waitUntil("the question") { $0.feature("fileops")["alert"]["title"].string?.hasPrefix("Are you sure you want to change all documents like this one to open with") == true }
            #expect(try await Self.alert(app)["buttons"].strings == ["Continue", "Cancel"])
            try await app.command("fileops.alert.button-2")
            try await Task.sleep(for: .milliseconds(200))
            #expect(try await Self.window(app, file)?["changeAllRequests"].strings.isEmpty == true)
            _ = try await app.command("get-info.test.change-all")
            try await app.waitUntil("the question again") { $0.feature("fileops")["alert"]["title"].string != nil }
            try await app.command("fileops.alert.button-1")
            try await app.waitUntil("the change was asked for") { !($0.feature("get-info")["windows"][0]["changeAllRequests"].strings.isEmpty) }
            #expect(try await Self.window(app, file)?["changeAllRequests"].strings.first?.hasSuffix(defaultPath) == true)
        }
    }

    // MARK: permissions and the lock

    @Test("Sharing & Permissions shows owner, group and everyone; your own file can be changed — a locked one cannot, and says so")
    func permissionsAndLock() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            let file = env.path("one.txt")
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file)
            try await Self.select(app, env, ["one.txt"])
            try await app.key("cmd+i")
            let overlay = try await Self.waitWindow(app, file)
            var w = try #require(try await Self.window(app, file))
            #expect(w["youCan"].string == "You can read and write")
            let rows = w["permissions"].array
            #expect(rows.map { $0["class"].string } == ["owner", "group", "everyone"])
            #expect(rows.map { $0["privilege"].string } == ["Read & Write", "Read only", "Read only"])
            #expect(rows[0]["name"].string?.hasSuffix("(Me)") == true && rows[2]["name"].string == "everyone")
            #expect(w["canChangePermissions"].bool == true && w["mode"].string == "644")
            #expect(try await overlay.element(identifier: "get-info.lock")?.label == "Unlocked")

            // everyone → No Access, group → Read & Write: chmod, on the real file
            _ = try await app.command("get-info.test.set.everyone.none")
            try await app.waitUntil("everyone has no access") { $0.feature("get-info")["windows"][0]["mode"].string == "640" }
            #expect(Self.mode(file) == 0o640)
            _ = try await app.command("get-info.test.set.group.readWrite")
            try await app.waitUntil("the group can write") { $0.feature("get-info")["windows"][0]["mode"].string == "660" }
            #expect(Self.mode(file) == 0o660)
            w = try #require(try await Self.window(app, file))
            #expect(w["permissions"].array.map { $0["privilege"].string } == ["Read & Write", "Read & Write", "No Access"])

            // Locked: the file cannot be changed — not even its privileges — until it is unlocked
            try await overlay.click(identifier: "get-info.locked")
            try await app.waitUntil("locked") { $0.feature("get-info")["windows"][0]["locked"].bool == true }
            try await app.waitUntil("privileges are read-only now") { $0.feature("get-info")["windows"][0]["canChangePermissions"].bool == false }
            #expect(try await overlay.element(identifier: "get-info.lock")?.label == "Locked")
            _ = try await app.command("get-info.test.set.group.none")
            try await Task.sleep(for: .milliseconds(300))
            #expect(Self.mode(file) == 0o660, "a locked file keeps its privileges")
            try await overlay.click(identifier: "get-info.locked")
            try await app.waitUntil("unlocked") { $0.feature("get-info")["windows"][0]["locked"].bool == false }
            _ = try await app.command("get-info.test.set.group.none")
            try await app.waitUntil("and now it changes") { $0.feature("get-info")["windows"][0]["mode"].string == "600" }
        }
    }

    // MARK: name & extension, tags

    @Test("Hide extension is the file's own flag; tags the file carries are listed")
    func hideExtensionAndTags() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        let file = env.path("one.txt")
        var url = URL(fileURLWithPath: file)
        var tags = URLResourceValues()
        tags.tagNames = ["Work", "Urgent"]
        try url.setResourceValues(tags)
        try await Self.launch(env) { app in
            try await Self.select(app, env, ["one.txt"])
            try await app.key("cmd+i")
            let overlay = try await Self.waitWindow(app, file)
            var w = try #require(try await Self.window(app, file))
            // the Tags line: I1's plain names, or T1's coloured chips once T1 sets `GetInfoSeams.tagsRow` — both read "Tags: …" to VoiceOver
            let tagsLine = try await overlay.waitForElement(identifier: "get-info.row.tags").text
            #expect(Set(tagsLine.replacingOccurrences(of: "Tags: ", with: "").components(separatedBy: ", ")) == ["Work", "Urgent"], "the tags are named: \(tagsLine)")
            #expect(w["hideExtension"].bool == false)

            try await overlay.click(identifier: "get-info.hide-extension")
            try await app.waitUntil("the flag is set") { $0.feature("get-info")["windows"][0]["hideExtension"].bool == true }
            let values = try URL(fileURLWithPath: file).resourceValues(forKeys: [.hasHiddenExtensionKey])
            #expect(values.hasHiddenExtension == true, "it is the file's own flag, as Finder keeps it")
            // the name field still shows the whole name: renaming works on the real name
            w = try #require(try await Self.window(app, file))
            #expect(w["nameDraft"].string == "one.txt")
            try await overlay.click(identifier: "get-info.hide-extension")
            try await app.waitUntil("and cleared") { $0.feature("get-info")["windows"][0]["hideExtension"].bool == false }
        }
    }

    // MARK: VoiceOver

    @Test("Everything you can operate in the window has a name VoiceOver can say, and each section's triangle says whether it is open")
    func voiceOverLabels() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            let file = env.path("photo.png")
            try await Self.select(app, env, ["photo.png"])
            try await app.key("cmd+i")
            let overlay = try await Self.waitWindow(app, file)
            // the closed sections open when you click their title, as in Finder
            try await app.waitUntil("a preview and the apps") { $0.feature("get-info")["windows"][0]["hasPreview"].bool == true && !$0.feature("get-info")["windows"][0]["apps"].array.isEmpty }
            // (the whole thing is taller than the screen: close what is not being looked at, so every triangle is on screen)
            for (title, id, wantOpen) in [("General", "general", false), ("Comments", "comments", true), ("Open with", "open-with", true)] {
                try await overlay.click(label: title, role: "AXDisclosureTriangle")
                try await app.waitUntil("\(title) is \(wantOpen ? "open" : "closed")") { $0.feature("get-info")["windows"][0]["open"].strings.contains(id) == wantOpen }
                try await Task.sleep(for: .milliseconds(300))  // the rows below move; the next click is made where they are now
            }
            for (title, id) in [("General", "general")] {
                try await overlay.click(label: title, role: "AXDisclosureTriangle")
                try await app.waitUntil("\(title) is open again") { $0.feature("get-info")["windows"][0]["open"].strings.contains(id) }
            }
            try await app.waitUntil("a preview and the apps") { $0.feature("get-info")["windows"][0]["hasPreview"].bool == true && !$0.feature("get-info")["windows"][0]["apps"].array.isEmpty }
            try await Task.sleep(for: .milliseconds(300))
            let operable: Set<String> = ["AXTextField", "AXTextArea", "AXCheckBox", "AXMenuButton", "AXPopUpButton", "AXLink", "AXDisclosureTriangle"]
            let elements = try await overlay.elements().filter { $0.frame.minY > 30 }  // below the title bar's own buttons
            let found = elements.filter { operable.contains($0.role) }
            #expect(found.count >= 10, "the window offers: \(found.map { "\($0.role) \($0.label)" })")
            for element in found { #expect(!element.text.isEmpty, "\(element.role) \(element.identifier) has no name") }
            for element in found where element.role == "AXMenuButton" || element.role == "AXPopUpButton" {
                #expect(!element.label.isEmpty, "a pop-up says what it chooses: \(element.identifier) value=\(element.value)")
            }
            #expect(elements.first { $0.identifier == "get-info.preview" }?.label == "Preview of photo.png")
            // each section's triangle is named after the section and carries its state (1 = open)
            let triangles = elements.filter { $0.role == "AXDisclosureTriangle" }
            #expect(Set(triangles.map(\.label)).isSuperset(of: ["General", "More Info", "Name & Extension", "Comments", "Open with", "Preview", "Sharing & Permissions"]), "\(triangles.map(\.label))")
            #expect(triangles.allSatisfy { $0.value == "1" }, "every section is open now: \(triangles.map { "\($0.label)=\($0.value)" })")
        }
    }

    // MARK: Inspector

    @Test("⌥⌘I shows the Inspector: one panel that follows the selection, the folder when nothing is selected, a summary for several")
    func inspectorFollowsTheSelection() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            let line = try await app.state().menu("File")?.items.first { $0.title.hasSuffix("Inspector") }
            #expect(line?.key == "opt+cmd+i", "the File menu has Show Inspector on ⌥⌘I: \(String(describing: line))")
            try await Self.select(app, env, ["notes.md"])
            #expect(try await app.key("alt+cmd+i") == "menu")
            try await app.waitUntil("the inspector shows notes.md") {
                $0.feature("get-info")["inspector"]["shown"].bool == true && $0.feature("get-info")["inspector"]["targets"].strings == [env.path("notes.md")]
                    && $0.feature("get-info")["inspector"]["hasLoaded"].bool == true
            }
            #expect(try await Self.info(app)["count"].int == 0, "the Inspector is not a Get Info window")
            #expect(try await Self.info(app)["inspector"]["title"].string == "notes.md Info")

            // it follows the selection
            try await Self.select(app, env, ["one.txt"])
            try await app.waitUntil("now one.txt") { $0.feature("get-info")["inspector"]["targets"].strings == [env.path("one.txt")] }
            // several: the summary
            try await Self.select(app, env, ["one.txt", "two.txt"])
            try await app.waitUntil("a summary of two") {
                $0.feature("get-info")["inspector"]["isSummary"].bool == true && $0.feature("get-info")["inspector"]["hasLoaded"].bool == true
            }
            #expect(try await Self.info(app)["inspector"]["name"].string == "2 items")
            // nothing selected: the folder
            try await app.click(identifier: Self.row(env, "one.txt"), modifiers: [.cmd])
            try await app.click(identifier: Self.row(env, "two.txt"), modifiers: [.cmd])
            try await app.waitUntil("nothing is selected") { $0.pane.selectedNames.isEmpty }
            try await app.waitUntil("the folder") { $0.feature("get-info")["inspector"]["targets"].strings == [env.fx.path] }
            // ⌘I still opens real windows, the Inspector stays
            try await Self.select(app, env, ["two.txt"])
            try await app.key("cmd+i")
            try await Self.waitWindow(app, env.path("two.txt"))
            #expect(try await Self.info(app)["inspector"]["shown"].bool == true)

            // ⌘W while the Inspector has the keyboard (its name field) closes the Inspector — not the browser tab behind it
            let panel = app.overlay(try #require(try await Self.info(app)["inspector"]["windowNumber"].int))
            try await panel.click(identifier: "get-info.name-field")
            #expect(try await panel.key("cmd+w") == "window")
            try await app.waitUntil("the Inspector closed") { $0.feature("get-info")["inspector"]["shown"].bool == false }
            #expect(try await app.state().windows.count == 1, "the browser window is still there")
            #expect(try await app.key("alt+cmd+i") == "menu")
            try await app.waitUntil("shown again, on the selection") {
                $0.feature("get-info")["inspector"]["shown"].bool == true && $0.feature("get-info")["inspector"]["targets"].strings == [env.path("two.txt")]
            }

            // the same line hides it
            #expect(try await app.key("alt+cmd+i") == "menu")
            try await app.waitUntil("hidden") { $0.feature("get-info")["inspector"]["shown"].bool == false }
            #expect(try await Self.info(app)["inspector"]["targets"].strings.isEmpty, "a hidden Inspector reads nothing")
        }
    }

    // MARK: screenshots

    /// The picture of ONE Get Info window as the system compositor draws it (a flat picture only where nothing can be captured).
    static func shoot(_ app: SuperExplorerApp, _ overlay: SuperExplorerApp.OverlayWindow, _ name: String) async throws {
        try await overlay.screenshot(name)
        let method = await app.lastScreenshotMethod
        let note = await app.lastScreenshotNote
        #expect(method == .compositor || Display.flatScreenshotsAllowed, "the picture was drawn in-process, with no glass: \(note ?? "")")
    }

    @Test("Screenshots: the Get Info window of an image and of a folder, light and dark", .needsAwakeDisplay, arguments: [Appearance.light, Appearance.dark])
    func screenshots(appearance: Appearance) async throws {
        let suffix = appearance == .dark ? "-dark" : ""
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        // the account name of whoever runs the tests stays out of the pictures
        try await SuperExplorerApp.withApp(
            startPath: env.fx.path, home: env.home.path, userData: env.userData.path, appearance: appearance,
            env: ["SE_TRASH_DIR": env.trash.path, "SE_GETINFO_MASK_NAMES": "1"]
        ) { app in
            // an image: header, General, More Info, Name & Extension, Preview and Sharing & Permissions
            let image = env.path("photo.png")
            try await Self.select(app, env, ["photo.png"])
            try await app.key("cmd+i")
            let imageWindow = try await Self.waitWindow(app, image)
            try await app.waitUntil("dimensions and a preview") {
                $0.feature("get-info")["windows"][0]["rows"]["dimensions"].string != nil && $0.feature("get-info")["windows"][0]["hasPreview"].bool == true
            }
            try await Task.sleep(for: .milliseconds(500))
            try await Self.shoot(app, imageWindow, "I1-get-info-image\(suffix)")

            // a folder, counted: "1.2 MB on disk (N items)"
            let folder = env.path("Projects")
            try await Self.select(app, env, ["Projects"])
            try await app.key("cmd+i")
            let folderWindow = try await Self.waitWindow(app, folder)
            try await app.waitUntil("the count is done") {
                $0.feature("get-info")["windows"].array.first { $0["targets"].strings == [folder] }?["sizeState"].string == "done"
            }
            try await Task.sleep(for: .milliseconds(400))
            try await Self.shoot(app, folderWindow, "I1-get-info-folder\(suffix)")
        }
    }
}
