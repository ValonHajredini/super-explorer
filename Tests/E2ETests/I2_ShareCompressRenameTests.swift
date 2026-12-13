import E2EKit
import Foundation
import Testing

/// I2 — Share, Compress and Rename many. **Nothing is ever sent**: under e2e the app never shows a share picker from the menu or
/// the preview (it notes what the picker is offered), and the right-click menu's Share… item is never chosen. The one test that opens
/// the real picker closes it again without choosing anything.
@Suite("I2 · Share, compress and rename many", .serialized)
struct I2_ShareCompressRenameTests {
    // MARK: helpers

    static let tree: [String: Fixture.Node] = [
        "Folder": .folder, "Folder/inner.txt": "inside", "a.txt": "A", "b.txt": "B", "c.txt": "C",
    ]

    static func row(_ fx: Fixture, _ rel: String) -> String { "entry:\(fx.path(rel))" }

    static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    static func names(_ path: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted() }

    static func text(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "<unreadable>" }

    /// What `unzip` lists, without the `__MACOSX` entries Finder's archives carry too.
    static func zipList(_ path: String) throws -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
        process.arguments = ["-1", path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).filter { !$0.hasPrefix("__MACOSX") }.sorted()
    }

    static func trashFixture() throws -> Fixture { try Fixture.make([:], prefix: "se-fixture-trash") }

    static func select(_ app: SuperExplorerApp, _ fx: Fixture, _ names: [String]) async throws {
        for (i, name) in names.enumerated() {
            try await app.click(identifier: row(fx, name), modifiers: i == 0 ? [] : [.cmd])
        }
        let expected = Set(names)
        try await app.waitUntil("\(names) selected") { Set($0.pane.selectedNames) == expected }
    }

    /// Right-click a row and answer the menu that was built, top to bottom.
    @discardableResult
    static func rightClick(_ app: SuperExplorerApp, _ identifier: String) async throws -> [String] {
        let before = try await app.state().feature("contextmenu")["popups"].int ?? 0
        try await app.rightClick(identifier: identifier)
        try await app.waitUntil("a context menu was built for the click") { ($0.feature("contextmenu")["popups"].int ?? 0) > before }
        return try await app.state().feature("contextmenu")["lastOutline"].strings
    }

    static func share(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("share") }

    static func sheet(_ state: AppState) -> JSONValue { state.feature("batchrename")["sheet"] }

    /// "old→new" (+ "!problem") for every row of the rename sheet.
    static func previewRows(_ state: AppState) -> [String] {
        sheet(state)["rows"].array.map { row in
            "\(row["old"].string ?? "")→\(row["new"].string ?? "")" + (row["problem"].string.map { "!\($0)" } ?? "")
        }
    }

    static func waitForSheet(_ app: SuperExplorerApp, title: String) async throws {
        try await app.waitUntil("the sheet “\(title)”") { sheet($0)["title"].string == title && sheet($0)["ready"].bool == true }
        _ = try await app.waitForSheetElement("the Rename button") { $0.identifier == "rename.apply" }
    }

    /// Put `text` into a field of the sheet in place of what it holds.
    static func fill(_ app: SuperExplorerApp, _ identifier: String, _ text: String) async throws {
        try await app.sheetClick(identifier: identifier)
        try await app.sheetKey("cmd+a")
        if text.isEmpty { try await app.sheetKey("delete") } else { try await app.sheetType(text) }
    }

    /// Choose a line of one of the sheet's pop-ups the way a user does: open it, press the line.
    static func choose(_ app: SuperExplorerApp, _ identifier: String, _ item: String) async throws {
        try await app.sheetClick(identifier: identifier)
        _ = try await app.waitForSheetElement("the line “\(item)”") { $0.role == "AXMenuItem" && $0.label == item }
        try await app.sheetPress(label: item, role: "AXMenuItem")
        try await Task.sleep(for: .milliseconds(400))  // the pop-up's fade-out swallows a click on the next control
    }

    // MARK: share

    @Test("File ▸ Share… and the right-click menu offer the selected files to the share sheet; with nothing selected there is nothing to share")
    func shareFromTheMenus() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            var item = try await app.menu(["File", "Share…"], perform: false)
            #expect(item.found && !item.enabled, "nothing selected: dimmed")

            try await Self.select(app, fx, ["b.txt"])
            item = try await app.menu(["File", "Share…"])
            #expect(item.performed)
            try await app.waitUntil("the picker was offered b.txt") { $0.feature("share")["offers"].array.count == 1 }
            var offer = try #require(try await Self.share(app)["offers"].array.last)
            #expect(offer["source"].string == "menu" && offer["paths"].strings == [fx.path("b.txt")], "\(offer)")
            // anchored at the selected row (there is no click to follow)
            let row = try #require(try await app.elements().first { $0.identifier == Self.row(fx, "b.txt") })
            let anchor = offer["anchor"]
            #expect(row.frame.insetBy(dx: -4, dy: -4).contains(CGPoint(x: anchor["x"].double ?? 0, y: anchor["y"].double ?? 0)), "\(anchor) not in \(row.frame)")

            // several: all of them, in one picker
            try await Self.select(app, fx, ["a.txt", "c.txt", "Folder"])
            #expect(try await app.menu(["File", "Share…"]).performed)
            try await app.waitUntil("offered three") { $0.feature("share")["offers"].array.count == 2 }
            offer = try #require(try await Self.share(app)["offers"].array.last)
            #expect(Set(offer["paths"].strings) == Set(["a.txt", "c.txt", "Folder"].map { fx.path($0) }), "\(offer)")

            // the right-click menu carries the system's own Share item for the same files (never chosen here: that would open it)
            let menu = try await Self.rightClick(app, Self.row(fx, "a.txt"))
            #expect(menu.contains("Share…"), "\(menu)")
            #expect(Set(try await Self.share(app)["contextOffer"].strings) == Set(["a.txt", "c.txt", "Folder"].map { fx.path($0) }))
            #expect(try await Self.share(app)["offers"].array.count == 2, "a right-click opens nothing")
        }
    }

    @Test("The preview pane's Share button offers what is selected, anchored under the button")
    func shareFromThePreview() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.waitUntil("the preview shows the folder") { $0.feature("preview")["shown"].bool == true }
            #expect(try await app.elements().allSatisfy { !($0.role == "AXButton" && $0.label == "Share") }, "nothing selected: no button")

            try await Self.select(app, fx, ["a.txt"])
            // the header icons are found by their names, as VoiceOver says them; read them once the text preview has taken its place
            // (the title row moves down when it does)
            _ = try await app.waitForElement("the text preview") { $0.identifier == "preview.text.view" }
            try await Task.sleep(for: .milliseconds(300))
            let elements = try await app.elements()
            let button = try #require(elements.first { $0.role == "AXButton" && $0.label == "Share" })
            let fullSize = try #require(elements.first { $0.role == "AXButton" && $0.label == "Open Full Size" })
            #expect(button.frame.midX < fullSize.frame.midX && abs(button.frame.midY - fullSize.frame.midY) < 2, "left of Open Full Size, same row: \(button.frame) \(fullSize.frame)")
            try await app.screenshot("I2-share-preview")

            try await app.click(label: "Share", role: "AXButton")
            try await app.waitUntil("offered from the preview") { $0.feature("share")["offers"].array.count == 1 }
            var offer = try #require(try await Self.share(app)["offers"].array.last)
            #expect(offer["source"].string == "preview" && offer["paths"].strings == [fx.path("a.txt")], "\(offer)")
            let anchor = offer["anchor"]
            #expect(button.frame.insetBy(dx: -2, dy: -2).contains(CGPoint(x: anchor["x"].double ?? 0, y: anchor["y"].double ?? 0)), "\(anchor) not in \(button.frame)")

            try await Self.select(app, fx, ["a.txt", "b.txt"])
            try await app.waitUntil("two items") { $0.feature("preview")["title"].string == "2 items" }
            try await app.click(label: "Share", role: "AXButton")
            try await app.waitUntil("offered again") { $0.feature("share")["offers"].array.count == 2 }
            offer = try #require(try await Self.share(app)["offers"].array.last)
            #expect(Set(offer["paths"].strings) == [fx.path("a.txt"), fx.path("b.txt")], "\(offer)")
        }
    }

    @Test("The real share picker opens over the selection and the system proposes services for it (nothing is chosen)", .needsAwakeDisplay)
    func theRealPickerIsOfferedServices() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.select(app, fx, ["a.txt"])
            #expect(try await app.command("share.probe"))
            try await app.waitUntil(timeout: 15, "the picker was opened and closed") { $0.feature("share")["probe"]["done"].bool == true }
            let probe = try await Self.share(app)["probe"]
            #expect(probe["paths"].strings == [fx.path("a.txt")])
            #expect(!probe["services"].strings.isEmpty, "the system proposed services (AirDrop, Mail, Messages…)")
        }
    }

    // MARK: compress

    @Test("Compress “name” / Compress 3 Items make a ZIP beside the items, selected, never overwriting; ⌘Z removes it, ⇧⌘Z brings it back")
    func compress() async throws {
        let fx = try Fixture.make(Self.tree)
        let trash = try Self.trashFixture()
        defer { fx.delete(); trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_TRASH_DIR": trash.path]) { app in
            // a folder, from the right-click menu
            let menu = try await Self.rightClick(app, Self.row(fx, "Folder"))
            #expect(menu.contains("Compress “Folder”"), "\(menu)")
            #expect(try await app.menu(["Context Menu", "Compress “Folder”"]).performed)
            try await app.waitUntil("Folder.zip is there and selected") { $0.pane.selectedNames == ["Folder.zip"] }
            #expect(try Self.zipList(fx.path("Folder.zip")) == ["Folder/", "Folder/inner.txt"])

            // three files, from the File menu
            try await Self.select(app, fx, ["a.txt", "b.txt", "c.txt"])
            #expect(try await app.menu(["File", "Compress 3 Items"]).performed)
            try await app.waitUntil("Archive.zip is there and selected") { $0.pane.selectedNames == ["Archive.zip"] }
            #expect(try Self.zipList(fx.path("Archive.zip")) == ["a.txt", "b.txt", "c.txt"])
            try await app.screenshot("I2-compress")

            // again: Archive 2.zip, the first untouched
            let first = try Data(contentsOf: URL(fileURLWithPath: fx.path("Archive.zip")))
            try await Self.select(app, fx, ["a.txt", "b.txt", "c.txt"])
            #expect(try await app.menu(["File", "Compress 3 Items"]).performed)
            try await app.waitUntil("Archive 2.zip") { $0.pane.selectedNames == ["Archive 2.zip"] }
            #expect(try Data(contentsOf: URL(fileURLWithPath: fx.path("Archive.zip"))) == first)
            #expect(Self.names(fx.path) == ["Archive 2.zip", "Archive.zip", "Folder", "Folder.zip", "a.txt", "b.txt", "c.txt"], "no working folder is left")

            // undo takes away the newest archive only
            try await app.waitUntil("undo names it") { $0.feature("undo")["undoTitle"].string == "Undo Compress of “Archive 2.zip”" }
            try await app.key("cmd+z")
            try await app.waitUntil("Archive 2.zip is gone") { _ in !Self.exists(fx.path("Archive 2.zip")) }
            #expect(Self.exists(fx.path("Archive.zip")) && Self.exists(fx.path("a.txt")))
            #expect(Self.names(trash.path) == ["Archive 2.zip"], "it went to the Trash, nothing was deleted")
            try await app.waitUntil("redo is offered") { $0.feature("undo")["canRedo"].bool == true }
            try await app.key("cmd+shift+z")
            try await app.waitUntil("it is back") { _ in Self.exists(fx.path("Archive 2.zip")) }
            #expect(try Self.zipList(fx.path("Archive 2.zip")) == ["a.txt", "b.txt", "c.txt"])
        }
    }

    // MARK: rename many

    static let photos: [String: Fixture.Node] = [
        "IMG_0001.jpg": "one", "IMG_0002.jpg": "two", "IMG_0003.jpg": "three", "IMG_0004.jpg": "four", "notes.txt": "n",
    ]

    @Test("Return on several items: Format numbers them with a live preview; Rename applies; one ⌘Z puts all of them back")
    func renameManyByFormat() async throws {
        let fx = try Fixture.make(Self.photos)
        defer { fx.delete() }
        let originals = Self.names(fx.path)
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.click(identifier: Self.row(fx, "IMG_0001.jpg"))
            try await app.click(identifier: Self.row(fx, "IMG_0004.jpg"), modifiers: [.shift])
            try await app.waitUntil("four selected") { $0.pane.selection.count == 4 }
            try await app.key("return")
            try await Self.waitForSheet(app, title: "Rename 4 Items")
            var state = try await app.state()
            #expect(Self.sheet(state)["note"].string == "Nothing would change" && Self.sheet(state)["canRename"].bool == false)

            try await Self.choose(app, "rename.mode", "Format")
            try await app.waitUntil("format mode") { Self.sheet($0)["mode"].string == "format" }
            try await Self.fill(app, "rename.custom-name", "Photo")
            try await app.waitUntil("the preview follows") {
                Self.previewRows($0) == (1...4).map { "IMG_000\($0).jpg→Photo \($0).jpg" }
            }
            state = try await app.state()
            #expect(Self.sheet(state)["note"].string == "4 of 4 will be renamed")
            try await Self.fill(app, "rename.start", "10")
            try await app.waitUntil("from ten") { Self.previewRows($0).first == "IMG_0001.jpg→Photo 10.jpg" }
            try await Self.fill(app, "rename.start", "1")
            try await app.waitUntil("from one") { Self.previewRows($0).first == "IMG_0001.jpg→Photo 1.jpg" }
            #expect(Self.names(fx.path) == originals, "a preview changes nothing")
            try await app.sheetScreenshot("I2-rename-many-sheet")

            try await app.sheetClick(identifier: "rename.apply")
            try await app.waitForNoSheet()
            let renamed = ["Photo 1.jpg", "Photo 2.jpg", "Photo 3.jpg", "Photo 4.jpg"]
            try await app.waitUntil("renamed and still selected") { Set($0.pane.selectedNames) == Set(renamed) && $0.pane.visibleNames.contains("Photo 4.jpg") }
            #expect(Self.names(fx.path) == renamed + ["notes.txt"])
            #expect(Self.text(fx.path("Photo 3.jpg")) == "three")

            // one step
            try await app.waitUntil("undo names the batch") { $0.feature("undo")["undoTitle"].string == "Undo Rename of 4 Items" }
            try await app.key("cmd+z")
            try await app.waitUntil("all four are back") { _ in Self.names(fx.path) == originals }
            #expect(Self.text(fx.path("IMG_0002.jpg")) == "two")
            try await app.waitUntil("redo is offered") { $0.feature("undo")["canRedo"].bool == true }
            try await app.key("cmd+shift+z")
            try await app.waitUntil("renamed again") { _ in Self.names(fx.path) == renamed + ["notes.txt"] }
        }
    }

    @Test("A name that is taken or used twice marks its row and dims Rename; Add Text works from File ▸ Rename…")
    func conflictsDimRename() async throws {
        let fx = try Fixture.make(["a-1.txt": "one", "a-2.txt": "two", "a.txt": "taken", "b-1.txt": "three"])
        defer { fx.delete() }
        // the conflict is shown in dark, the numbering sheet in light (above)
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_APPEARANCE": "dark"]) { app in
            try await Self.select(app, fx, ["a-1.txt", "a-2.txt", "b-1.txt"])
            #expect(try await app.menu(["File", "Rename…"]).performed)
            try await Self.waitForSheet(app, title: "Rename 3 Items")

            // "-1" → "" would make a-1.txt into a.txt, which an item outside the selection has
            try await Self.fill(app, "rename.find", "-1")
            try await app.waitUntil("taken") { Self.previewRows($0) == ["a-1.txt→a.txt!taken", "a-2.txt→a-2.txt", "b-1.txt→b.txt"] }
            var state = try await app.state()
            #expect(Self.sheet(state)["canRename"].bool == false && Self.sheet(state)["note"].string == "1 conflict — fix it to rename")
            try await app.sheetKey("return")  // Return does nothing while a conflict stands
            try await Task.sleep(for: .milliseconds(300))
            #expect(Self.names(fx.path) == ["a-1.txt", "a-2.txt", "a.txt", "b-1.txt"])
            #expect(try await app.state().feature("batchrename")["sheet"]["title"].string == "Rename 3 Items", "the sheet stays")

            // two items that would get one name: both rows
            try await Self.fill(app, "rename.find", "1")
            try await Self.fill(app, "rename.replace-with", "2")
            try await app.waitUntil("twice") { Self.previewRows($0) == ["a-1.txt→a-2.txt!duplicate", "a-2.txt→a-2.txt!duplicate", "b-1.txt→b-2.txt"] }
            try await app.sheetScreenshot("I2-rename-conflicts-dark")
            // an unusable name
            try await Self.fill(app, "rename.replace-with", "x/y")
            try await app.waitUntil("invalid") { Self.previewRows($0).first == "a-1.txt→a-x/y.txt!invalid" }
            state = try await app.state()
            #expect(Self.sheet(state)["canRename"].bool == false)

            try await Self.choose(app, "rename.mode", "Add Text")
            try await app.waitUntil("add mode") { Self.sheet($0)["mode"].string == "add" }
            try await Self.fill(app, "rename.add-text", "_old")
            try await app.waitUntil("after the name") { Self.previewRows($0).first == "a-1.txt→a-1_old.txt" }
            try await Self.choose(app, "rename.where", "Before name")
            try await app.waitUntil("before the name") { Self.previewRows($0).first == "a-1.txt→_olda-1.txt" }
            try await Self.choose(app, "rename.where", "After name")
            try await app.waitUntil("after again") { Self.sheet($0)["canRename"].bool == true && Self.previewRows($0).first == "a-1.txt→a-1_old.txt" }

            try await app.sheetKey("return")
            try await app.waitForNoSheet()
            try await app.waitUntil("renamed") { _ in Self.names(fx.path) == ["a-1_old.txt", "a-2_old.txt", "a.txt", "b-1_old.txt"] }
            #expect(Self.text(fx.path("a.txt")) == "taken", "the item outside the selection was never touched")
        }
    }

    @Test("A shifted series (Photo 1–3 → 2–4) renames safely and ⌘Z shifts it back; Esc changes nothing; one item still renames in place")
    func shiftedSeries() async throws {
        let fx = try Fixture.make(["Photo 1.jpg": "p1", "Photo 2.jpg": "p2", "Photo 3.jpg": "p3"])
        defer { fx.delete() }
        let originals = Self.names(fx.path)
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // one item: Rename is the field in place, not a sheet
            try await Self.select(app, fx, ["Photo 1.jpg"])
            try await app.key("return")
            try await app.waitUntil("editing in place") { !$0.feature("fileops")["rename"].isNull }
            #expect(Self.sheet(try await app.state()).isNull)
            try await app.key("escape")

            try await app.click(identifier: Self.row(fx, "Photo 3.jpg"), modifiers: [.shift])
            try await app.waitUntil("three selected") { $0.pane.selection.count == 3 }
            let menu = try await Self.rightClick(app, Self.row(fx, "Photo 2.jpg"))
            #expect(menu.contains("Rename…"), "\(menu)")
            #expect(try await app.menu(["Context Menu", "Rename…"]).performed)
            try await Self.waitForSheet(app, title: "Rename 3 Items")
            try await app.sheetKey("escape")
            try await app.waitForNoSheet()
            #expect(Self.names(fx.path) == originals)

            try await app.key("return")
            try await Self.waitForSheet(app, title: "Rename 3 Items")
            try await Self.choose(app, "rename.mode", "Format")
            try await Self.fill(app, "rename.custom-name", "Photo")
            try await Self.fill(app, "rename.start", "2")
            // the batch frees the names it needs: no conflict
            try await app.waitUntil("shifted, no conflict") {
                Self.previewRows($0) == ["Photo 1.jpg→Photo 2.jpg", "Photo 2.jpg→Photo 3.jpg", "Photo 3.jpg→Photo 4.jpg"] && Self.sheet($0)["canRename"].bool == true
            }
            try await app.sheetClick(identifier: "rename.apply")
            try await app.waitForNoSheet()
            try await app.waitUntil("shifted") { _ in Self.names(fx.path) == ["Photo 2.jpg", "Photo 3.jpg", "Photo 4.jpg"] }
            #expect([2, 3, 4].map { Self.text(fx.path("Photo \($0).jpg")) } == ["p1", "p2", "p3"])

            try await app.waitUntil("undo names the batch") { $0.feature("undo")["undoTitle"].string == "Undo Rename of 3 Items" }
            try await app.key("cmd+z")
            try await app.waitUntil("shifted back") { _ in Self.names(fx.path) == originals }
            #expect([1, 2, 3].map { Self.text(fx.path("Photo \($0).jpg")) } == ["p1", "p2", "p3"])
        }
    }

    @Test("A batch that cannot be done changes nothing and says why in the sheet")
    func failureRollsBack() async throws {
        let fx = try Fixture.make(["a.txt": "A", "b.txt": "B"])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.select(app, fx, ["a.txt", "b.txt"])
            try await app.key("return")
            try await Self.waitForSheet(app, title: "Rename 2 Items")
            try await Self.choose(app, "rename.mode", "Add Text")
            try await Self.fill(app, "rename.add-text", "-x")
            try await app.waitUntil("ready") { Self.sheet($0)["canRename"].bool == true }
            // somebody takes the second name after the sheet has read the folder
            try fx.write("b-x.txt", "theirs")
            try await app.sheetClick(identifier: "rename.apply")
            try await app.waitUntil("the sheet says why") { Self.sheet($0)["failure"].string?.contains("Nothing was changed.") == true }
            #expect(Self.names(fx.path) == ["a.txt", "b-x.txt", "b.txt"], "the first rename was taken back")
            #expect(Self.text(fx.path("b-x.txt")) == "theirs")
            // and the preview now shows the conflict
            try await app.waitUntil("taken now") { Self.previewRows($0).last == "b.txt→b-x.txt!taken" }
            try await app.sheetKey("escape")
            try await app.waitForNoSheet()
        }
    }
}
