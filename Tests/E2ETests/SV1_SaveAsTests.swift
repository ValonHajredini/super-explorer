import AppKit
import E2EKit
import Foundation
import Testing

/// SV1 — Save As…. Every test launches the real `dist/Super Explorer.app` on a fixture. The panel is the real `NSSavePanel`, but it
/// runs in a process of its own, which the driver cannot click or type into: the test writes what the user would choose into
/// `<userData>/save-as-choice.json` and `save-as.test.confirm` presses Save with it (the panel's check and its "Replace?" question
/// included). Trashed items go to a fixture (`SE_TRASH_DIR`), never the developer's Trash.
@Suite("SV1 · Save As…", .serialized)
struct SV1_SaveAsTests {
    // MARK: helpers

    static let tagsAttribute = "com.apple.metadata:_kMDItemUserTags"

    static func setTags(_ path: String, _ raws: [String]) {
        let data = try! PropertyListSerialization.data(fromPropertyList: raws, format: .binary, options: 0)
        _ = data.withUnsafeBytes { setxattr(path, tagsAttribute, $0.baseAddress, data.count, 0, 0) }
    }

    static func tags(_ path: String) -> [String] {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let size = getxattr(path, tagsAttribute, &buffer, buffer.count, 0, 0)
        guard size > 0 else { return [] }
        return (try? PropertyListSerialization.propertyList(from: Data(buffer.prefix(size)), format: nil)) as? [String] ?? []
    }

    /// What the installed app's own preferences domain holds about the system's panels (the app under test shares it). Read only.
    static func panelPreferences() -> [String] {
        let domain = "app.superexplorer.SuperExplorer" as CFString
        CFPreferencesAppSynchronize(domain)
        let all = UserDefaults.standard.persistentDomain(forName: domain as String) ?? [:]
        return all.filter { $0.key.hasPrefix("NSNav") || $0.key.hasPrefix("NSOSP") || $0.key.hasPrefix("NSWindow Frame NSNav") }
            .map { "\($0.key)=\($0.value)" }.sorted()
    }

    static func row(_ fx: Fixture, _ rel: String) -> String { "entry:\(fx.path(rel))" }
    static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
    static func text(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
    static func names(_ folder: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted() }

    /// The fixture, a Trash and a user-data folder of the test's own.
    struct Env {
        let fx: Fixture
        let trash: Fixture
        let userData: Fixture
        var env: [String: String] { ["SE_TRASH_DIR": trash.path] }
        func delete() {
            fx.delete()
            trash.delete()
            userData.delete()
        }
    }

    static func makeEnv(_ files: [String: Fixture.Node]) throws -> Env {
        Env(fx: try Fixture.make(files), trash: try Fixture.make([:], prefix: "se-fixture-trash"), userData: try Fixture.make([:], prefix: "se-fixture-data"))
    }

    static func withApp(_ env: Env, extra: [String: String] = [:], _ body: @Sendable (SuperExplorerApp) async throws -> Void) async throws {
        try await SuperExplorerApp.withApp(
            startPath: env.fx.path, userData: env.userData.path, env: env.env.merging(extra) { _, b in b }, body)
    }

    static func select(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String) async throws {
        try await app.click(identifier: row(fx, name))
        try await app.waitUntil("\(name) selected") { $0.pane.selectedNames == [name] }
    }

    /// Wait until the real panel is up as the window's sheet, grown to its full browser.
    static func waitForPanel(_ app: SuperExplorerApp) async throws {
        try await app.waitUntil(timeout: 20, "the save panel is up, expanded") {
            let panel = $0.feature("save-as")["panel"]
            return panel["visible"].bool == true && panel["isSheet"].bool == true && panel["expanded"].bool == true
        }
    }

    /// What the user chooses in the panel, then Save.
    static func save(
        _ app: SuperExplorerApp, _ env: Env, to path: String, tags: [String]? = nil, replace: Bool = false
    ) async throws {
        var choice: [String: Any] = ["path": path, "replace": replace]
        if let tags { choice["tags"] = tags }
        try JSONSerialization.data(withJSONObject: choice).write(to: URL(fileURLWithPath: env.userData.path("save-as-choice.json")))
        #expect(try await app.command("save-as.test.confirm"))
    }

    /// A picture of the window with its sheet, **with what the system fills the panel with from this Mac painted over** (its sidebar
    /// holds the developer's Finder favorites, its browser lists real folders): a screenshot in the repository may show fixtures
    /// only. Capturing the panel's window gives the whole window with the sheet where it is. The untouched capture goes to the build
    /// folder and is deleted at once.
    static func screenshotPanel(_ app: SuperExplorerApp, name: String) async throws {
        let panel = try await app.state().feature("save-as")["panel"]
        let number = try #require(panel["windowNumber"].int)
        let rect = panel["rect"].array.compactMap(\.double)
        try #require(rect.count == 4)
        let raw = try await app.screenshot("../../.build/\(name)-raw", overlay: number)
        defer { try? FileManager.default.removeItem(at: raw) }
        let picture = try #require(NSBitmapImageRep(data: try Data(contentsOf: raw))?.cgImage)
        let context = try #require(
            CGContext(
                data: nil, width: picture.width, height: picture.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(picture, in: CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
        // in points from the sheet's top-left corner: the sidebar (170 wide), and the browser between the toolbar and the buttons
        let (x, y, width, height) = (rect[0], rect[1], rect[2], rect[3])
        let sidebar = 170.0
        context.setFillColor(CGColor(gray: 0.9, alpha: 1))
        for part in [CGRect(x: x, y: y, width: sidebar, height: height), CGRect(x: x + sidebar, y: y + 140, width: width - sidebar, height: height - 204)] {
            context.fill(CGRect(x: part.minX * 2, y: Double(picture.height) - part.maxY * 2, width: part.width * 2, height: part.height * 2))
        }
        let redacted = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
        let url = raw.deletingLastPathComponent().appendingPathComponent("../docs/screenshots/\(name).png").standardizedFileURL
        try #require(redacted.representation(using: .png, properties: [:])).write(to: url)
    }

    static func waitForClosed(_ app: SuperExplorerApp) async throws {
        try await app.waitUntil("the panel is closed and nothing runs") {
            $0.feature("save-as")["panel"].isNull && $0.feature("transfers")["transfers"].array.isEmpty
        }
    }

    // MARK: where it is

    @Test("Save As… needs exactly one item: File menu (⇧⌘S), right-click and ⌘K — dimmed with none or two")
    func whereItIs() async throws {
        let env = try Self.makeEnv(["a.txt": "a", "b.txt": "b", "Folder": .folder])
        defer { env.delete() }
        try await Self.withApp(env) { app in
            var line = try await app.menu(["File", "Save As…"], perform: false)
            #expect(line.found && !line.enabled, "nothing selected: \(line)")
            #expect(try await app.state().menu("File")?.item("Save As…")?.key == "shift+cmd+s")
            try await Self.select(app, env.fx, "Folder")
            line = try await app.menu(["File", "Save As…"], perform: false)
            #expect(line.enabled, "a folder is one item")
            let menu = try await C1_ContextMenuTests.rightClick(app, identifier: Self.row(env.fx, "Folder"))
            #expect(menu.contains("Save As…"), "\(menu)")

            try await Self.select(app, env.fx, "a.txt")
            try await app.click(identifier: Self.row(env.fx, "b.txt"), modifiers: [.cmd])
            try await app.waitUntil("two selected") { $0.pane.selectedNames.count == 2 }
            line = try await app.menu(["File", "Save As…"], perform: false)
            #expect(!line.enabled, "two items")
            let two = try await C1_ContextMenuTests.rightClick(app, identifier: Self.row(env.fx, "b.txt"))
            #expect(!two.contains("Save As…"), "\(two)")
            #expect(try await app.command("file.save-as") == false)

            // the palette lists it, and only while it can run
            try await Self.select(app, env.fx, "a.txt")
            try await K1_CommandPaletteTests.open(app, "save as")
            try await app.waitForElement("the palette row") { $0.identifier == "palette.row:file.save-as" }
            try await app.key("escape")

            // the right-click line opens the real panel
            _ = try await C1_ContextMenuTests.rightClick(app, identifier: Self.row(env.fx, "a.txt"))
            #expect(try await app.menu(["Context Menu", "Save As…"]).performed)
            do { try await Self.waitForPanel(app) } catch {
                print("DEBUG", try await app.state().feature("save-as"), await app.logTail())
                throw error
            }
            #expect(try await app.command("save-as.test.cancel"))
            try await Self.waitForClosed(app)
            #expect(Self.names(env.fx.path) == ["Folder", "a.txt", "b.txt"], "Cancel writes nothing")
        }
    }

    // MARK: saving

    @Test("⇧⌘S opens the real panel with name, tags and folder; Save writes a tagged copy, ⌘Z removes it")
    func savesACopy() async throws {
        let env = try Self.makeEnv(["report.txt": "quarterly numbers", "Archive": .folder])
        defer { env.delete() }
        Self.setTags(env.fx.path("report.txt"), ["Red\n6"])
        let preferences = Self.panelPreferences()
        try await Self.withApp(env) { app in
            try await Self.select(app, env.fx, "report.txt")
            #expect(try await app.key("cmd+shift+s") == "menu")
            try await Self.waitForPanel(app)
            let panel = try await app.state().feature("save-as")["panel"]
            #expect(panel["class"].string == "NSSavePanel")
            #expect(panel["name"].string == "report.txt")
            #expect(panel["directory"].string.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
                == URL(fileURLWithPath: env.fx.path).resolvingSymlinksInPath().path)
            #expect(panel["showsTagField"].bool == true && panel["tags"].strings == ["Red"], "\(panel)")
            #expect(panel["canCreateDirectories"].bool == true)
            #expect((panel["width"].double ?? 0) > 600, "the full browser, not the small panel: \(panel)")
            // a moment for the other process to draw its contents before the picture
            try await Task.sleep(for: .seconds(2))
            try await Self.screenshotPanel(app, name: "SV1-save-as")

            try await Self.save(app, env, to: env.fx.path("Archive/report 2026.txt"), tags: ["Red", "Work"])
            try await Self.waitForClosed(app)
            try await app.waitUntil("the panel's preferences are as before") { _ in Self.panelPreferences() == preferences }
            let copy = env.fx.path("Archive/report 2026.txt")
            try await app.waitUntil("the copy is there") { _ in Self.exists(copy) }
            #expect(Self.text(copy) == "quarterly numbers")
            #expect(Self.tags(copy) == ["Red\n6", "Work\n0"], "\(Self.tags(copy))")
            #expect(Self.text(env.fx.path("report.txt")) == "quarterly numbers" && Self.tags(env.fx.path("report.txt")) == ["Red\n6"])
            #expect(Self.names(env.fx.path("Archive")) == ["report 2026.txt"], "no working folder left")

            try await app.waitUntil("undo can take it back") {
                $0.feature("undo")["undoTitle"].string == "Undo Save As" && $0.feature("undo")["captured"].int == 1
            }
            try await app.key("cmd+z")
            try await app.waitUntil("the copy is gone") { _ in !Self.exists(copy) }
            #expect(Self.names(env.trash.path) == ["report 2026.txt"])
            #expect(Self.exists(env.fx.path("report.txt")))
        }
    }

    @Test("saved into the shown folder, the copy is selected")
    func revealsTheCopy() async throws {
        let env = try Self.makeEnv(["a.txt": "a", "Folder": .folder, "Folder/x.txt": "x"])
        defer { env.delete() }
        try await Self.withApp(env) { app in
            try await Self.select(app, env.fx, "Folder")
            try await app.command("file.save-as")
            try await Self.waitForPanel(app)
            try await Self.save(app, env, to: env.fx.path("Folder copy"))
            try await Self.waitForClosed(app)
            try await app.waitUntil("the copied folder is selected") { $0.pane.selectedNames == ["Folder copy"] }
            #expect(Self.names(env.fx.path("Folder copy")) == ["x.txt"])
        }
    }

    // MARK: replacing and refusing

    @Test("a taken name is replaced only after Replace; the old item goes to the Trash and ⌘Z brings it back")
    func replaces() async throws {
        let env = try Self.makeEnv(["new.txt": "new", "old.txt": "old"])
        defer { env.delete() }
        let old = env.fx.path("old.txt")
        try await Self.withApp(env) { app in
            try await Self.select(app, env.fx, "new.txt")
            try await app.command("file.save-as")
            try await Self.waitForPanel(app)
            // "Replace?" answered with Cancel: the panel stays, nothing changed
            try await Self.save(app, env, to: old, replace: false)
            let asked = try await app.state().feature("save-as")
            #expect(asked["askedToReplace"].int == 1 && asked["panel"]["visible"].bool == true)
            #expect(Self.text(old) == "old" && Self.names(env.trash.path).isEmpty)

            try await Self.save(app, env, to: old, replace: true)
            try await Self.waitForClosed(app)
            try await app.waitUntil("replaced") { _ in Self.text(old) == "new" }
            #expect(Self.text(env.trash.path("old.txt")) == "old", "the replaced item is in the Trash, not destroyed")
            #expect(Self.text(env.fx.path("new.txt")) == "new")
            try await app.waitUntil("selected") { $0.pane.selectedNames == ["old.txt"] }

            try await app.waitUntil("captured") { $0.feature("undo")["captured"].int == 1 }
            try await app.key("cmd+z")
            try await app.waitUntil("one ⌘Z: the old item is back") { _ in Self.text(old) == "old" }
            #expect(Self.text(env.fx.path("new.txt")) == "new")
            #expect(Self.names(env.fx.path) == ["new.txt", "old.txt"])
            try await app.waitUntil("redo offered") { $0.feature("undo")["canRedo"].bool == true }
            try await app.key("cmd+shift+z")
            try await app.waitUntil("redone") { _ in Self.text(old) == "new" }
        }
    }

    @Test("saving onto itself, or a folder into itself, is refused and nothing changes")
    func refuses() async throws {
        let env = try Self.makeEnv(["a.txt": "a", "Folder": .folder, "Folder/x.txt": "x"])
        defer { env.delete() }
        try await Self.withApp(env) { app in
            try await Self.select(app, env.fx, "a.txt")
            try await app.command("file.save-as")
            try await Self.waitForPanel(app)
            try await Self.save(app, env, to: env.fx.path("a.txt"), replace: true)
            var state = try await app.state().feature("save-as")
            #expect(state["refused"].string == "“a.txt” can’t be saved onto itself. Choose another name or folder.", "\(state)")
            #expect(state["panel"]["visible"].bool == true, "the panel stays for another name")
            try await app.command("save-as.test.cancel")
            try await Self.waitForClosed(app)

            try await Self.select(app, env.fx, "Folder")
            try await app.command("file.save-as")
            try await Self.waitForPanel(app)
            try await Self.save(app, env, to: env.fx.path("Folder/inside"))
            state = try await app.state().feature("save-as")
            #expect(state["refused"].string == "The folder “Folder” can’t be saved inside itself.", "\(state)")
            try await app.command("save-as.test.cancel")
            try await Self.waitForClosed(app)
            #expect(Self.names(env.fx.path) == ["Folder", "a.txt"] && Self.names(env.fx.path("Folder")) == ["x.txt"])
            #expect(Self.text(env.fx.path("a.txt")) == "a" && Self.names(env.trash.path).isEmpty)
        }
    }

    // MARK: big items

    @Test("a big copy shows progress and Cancel leaves the item it would have replaced")
    func cancelsABigCopy() async throws {
        let env = try Self.makeEnv(["big.bin": .sized(8 * 1024 * 1024), "old.bin": "old"])
        defer { env.delete() }
        try await Self.withApp(env, extra: ["SE_COPY_THROTTLE_MS": "120"]) { app in
            try await Self.select(app, env.fx, "big.bin")
            try await app.command("file.save-as")
            try await Self.waitForPanel(app)
            try await Self.save(app, env, to: env.fx.path("old.bin"), replace: true)
            try await app.waitUntil("the transfer shows") {
                $0.feature("transfers")["transfers"].array.first?["visible"].bool == true
            }
            #expect(try await app.command("transfers.test.cancel-1"))
            try await app.waitUntil(timeout: 20, "cancelled") { $0.feature("transfers")["transfers"].array.isEmpty }
            #expect(Self.text(env.fx.path("old.bin")) == "old")
            #expect(Self.names(env.fx.path) == ["big.bin", "old.bin"], "no partial copy, no working folder")
            #expect(Self.names(env.trash.path).isEmpty)
        }
    }
}
