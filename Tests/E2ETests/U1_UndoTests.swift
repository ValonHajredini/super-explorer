import AppKit
import E2EKit
import Foundation
import Testing

/// U1 — Undo and redo every file operation, and follow moved folders. Every test launches the real `dist/Super Explorer.app` on a
/// fixture and drives it with real key events and the real Edit menu; the Trash is a fixture folder (`SE_TRASH_DIR`) — the
/// developer's own Trash is never touched.
@Suite("U1 · Undo, redo, follow moved folders", .serialized)
struct U1_UndoTests {
    static let tree: [String: Fixture.Node] = [
        "Alpha": .folder, "Alpha/inside.txt": "inside", "Beta": .folder, "old.txt": "one", "report.pdf": "pdf", "notes.md": "notes",
    ]

    struct Env: Sendable {
        let trash: Fixture
        let pasteboardName: String
        var env: [String: String] { ["SE_TRASH_DIR": trash.path, "SE_PASTEBOARD": pasteboardName] }
        var pasteboard: NSPasteboard { NSPasteboard(name: NSPasteboard.Name(pasteboardName)) }
    }

    static func makeEnv() throws -> Env {
        Env(trash: try Fixture.make([:], prefix: "se-fixture-trash"), pasteboardName: "se.test.\(UUID().uuidString.prefix(8))")
    }

    static func row(_ fx: Fixture, _ rel: String) -> String { "entry:\(fx.path(rel))" }
    static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
    static func names(_ path: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted() }
    static func text(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
    static func undo(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("undo") }
    static func fileops(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("fileops") }

    static func select(_ app: SuperExplorerApp, _ fx: Fixture, _ names: [String]) async throws {
        for (i, name) in names.enumerated() { try await app.click(identifier: row(fx, name), modifiers: i == 0 ? [] : [.cmd]) }
        let expected = Set(names)
        try await app.waitUntil("\(names) selected") { Set($0.pane.selectedNames) == expected }
    }

    /// Rename the selected item to `base` + its extension, the way a user does: Return, type, Return.
    static func rename(_ app: SuperExplorerApp, to base: String, expecting name: String) async throws {
        try await app.key("return")
        try await app.waitUntil("the rename field is up") { $0.feature("fileops")["rename"]["path"].string != nil }
        try await app.type(base)
        try await app.key("return")
        try await app.waitUntil("renamed to \(name)") { $0.pane.visibleNames.contains(name) && $0.feature("fileops")["rename"].isNull }
    }

    /// The Edit menu's Undo and Redo lines as the user sees them, found by the wording they are expected to have ("Undo Rename"):
    /// the real `NSMenuItem`s, validated by the responder chain, so a wrong title or a missing dim fails the lookup or the check.
    static func editMenu(_ app: SuperExplorerApp, undo: String, redo: String) async throws -> (undo: MenuResult, redo: MenuResult) {
        (try await app.menu(["Edit", undo], perform: false), try await app.menu(["Edit", redo], perform: false))
    }

    @Test("⌘Z and ⇧⌘Z undo and redo a rename; Edit ▸ Undo says what and is dimmed when there is nothing")
    func renameUndoRedo() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            var menu = try await Self.editMenu(app, undo: "Undo", redo: "Redo")
            #expect(menu.undo.title == "Undo" && !menu.undo.enabled, "nothing to undo yet: dimmed")
            #expect(menu.redo.title == "Redo" && !menu.redo.enabled)

            try await Self.select(app, fx, ["old.txt"])
            try await Self.rename(app, to: "new", expecting: "new.txt")
            try await app.waitUntil("Undo names the rename") { $0.feature("undo")["undoTitle"].string == "Undo Rename" }
            menu = try await Self.editMenu(app, undo: "Undo Rename", redo: "Redo")
            #expect(menu.undo.title == "Undo Rename" && menu.undo.enabled, "the real menu item: \(menu.undo)")
            #expect(menu.redo.title == "Redo" && !menu.redo.enabled)

            let via = try await app.key("cmd+z")
            #expect(via == "menu", "⌘Z comes from the standard Edit menu, not a private key handler (was \(via))")
            try await app.waitUntil("the old name is back and selected") { $0.pane.visibleNames.contains("old.txt") && $0.pane.selectedNames == ["old.txt"] }
            #expect(!Self.exists(fx.path("new.txt")) && Self.text(fx.path("old.txt")) == "one")
            try await app.waitUntil("Redo names it") { $0.feature("undo")["redoTitle"].string == "Redo Rename" }
            menu = try await Self.editMenu(app, undo: "Undo", redo: "Redo Rename")
            #expect(menu.redo.title == "Redo Rename" && menu.redo.enabled && !menu.undo.enabled)

            try await app.key("cmd+shift+z")
            try await app.waitUntil("renamed again") { $0.pane.visibleNames.contains("new.txt") && !$0.pane.visibleNames.contains("old.txt") }
            try await app.waitUntil("Undo is back") { $0.feature("undo")["undoTitle"].string == "Undo Rename" }
            let journal = try await app.state().feature("fileops")["journal"].array
            #expect(journal.map { $0["op"].string } == ["rename", "rename", "rename"])
            #expect(journal.map { $0["replay"].bool } == [false, true, true], "an undo and a redo are replays: never undoable themselves")
        }
    }

    // MARK: every kind of operation

    @Test("⌘⌫ then ⌘Z puts items back from the Trash (a folder too, with what is in it); ⇧⌘Z trashes them again")
    func trashPutBack() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await Self.select(app, fx, ["report.pdf", "Alpha"])
            try await app.key("cmd+delete")
            try await app.waitUntil("trashed") { !$0.pane.visibleNames.contains("report.pdf") && !$0.pane.visibleNames.contains("Alpha") }
            try await app.waitUntil("Undo names it") { $0.feature("undo")["undoTitle"].string == "Undo Move of 2 Items" }
            let menu = try await Self.editMenu(app, undo: "Undo Move of 2 Items", redo: "Redo")
            #expect(menu.undo.enabled && !menu.redo.enabled)

            try await app.key("cmd+z")
            try await app.waitUntil("both are back, selected") {
                $0.pane.visibleNames.contains("report.pdf") && $0.pane.visibleNames.contains("Alpha") && Set($0.pane.selectedNames) == ["report.pdf", "Alpha"]
            }
            #expect(Self.text(fx.path("Alpha/inside.txt")) == "inside" && Self.text(fx.path("report.pdf")) == "pdf")
            #expect(Self.names(t.trash.path).isEmpty, "the Trash is empty again")
            try await app.waitUntil("Redo names it") { $0.feature("undo")["redoTitle"].string == "Redo Move of 2 Items" }

            try await app.key("cmd+shift+z")
            try await app.waitUntil("trashed again") { !$0.pane.visibleNames.contains("report.pdf") && !$0.pane.visibleNames.contains("Alpha") }
            #expect(Set(Self.names(t.trash.path)) == ["report.pdf", "Alpha"])
            try await app.key("cmd+z")
            try await app.waitUntil("and back once more") { $0.pane.visibleNames.contains("report.pdf") && $0.pane.visibleNames.contains("Alpha") }
        }
    }

    @Test("a cut and paste is undone as “Move of N Items”, back to where each item came from; redo moves them again")
    func moveUndoRedo() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await Self.select(app, fx, ["report.pdf", "notes.md"])
            try await app.key("cmd+x")
            try await app.doubleClick(identifier: Self.row(fx, "Beta"))
            try await app.waitUntil("in Beta") { $0.pane.path == fx.path("Beta") }
            try await app.key("cmd+v")
            try await app.waitUntil("moved here") { Set($0.pane.visibleNames) == ["report.pdf", "notes.md"] }
            try await app.waitUntil("Undo names it") { $0.feature("undo")["undoTitle"].string == "Undo Move of 2 Items" }

            try await app.key("cmd+z")
            try await app.waitUntil("Beta is empty again") { $0.pane.visibleNames.isEmpty }
            #expect(Self.text(fx.path("report.pdf")) == "pdf" && Self.text(fx.path("notes.md")) == "notes", "both are where they came from")
            try await app.waitUntil("Redo names it") { $0.feature("undo")["redoTitle"].string == "Redo Move of 2 Items" }
            try await app.key("cmd+shift+z")
            try await app.waitUntil("moved again") { Set($0.pane.visibleNames) == ["report.pdf", "notes.md"] }
            #expect(!Self.exists(fx.path("report.pdf")))
        }
    }

    @Test("⌘D and ⇧⌘N are undone: the copy and the new folder go to the Trash; the original is never touched")
    func duplicateAndNewFolder() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await Self.select(app, fx, ["report.pdf"])
            try await app.key("cmd+d")
            try await app.waitUntil("the copy") { $0.pane.visibleNames.contains("report copy.pdf") }
            try await app.waitUntil("Undo Duplicate") { $0.feature("undo")["undoTitle"].string == "Undo Duplicate of “report.pdf”" }
            try await app.key("cmd+z")
            try await app.waitUntil("the copy is gone") { !$0.pane.visibleNames.contains("report copy.pdf") }
            #expect(Self.text(fx.path("report.pdf")) == "pdf", "the original stays")
            #expect(Self.names(t.trash.path) == ["report copy.pdf"], "the copy is in the Trash, not deleted")
            try await app.key("cmd+shift+z")
            try await app.waitUntil("the copy is back") { $0.pane.visibleNames.contains("report copy.pdf") }
            #expect(Self.names(t.trash.path).isEmpty)

            try await app.key("cmd+shift+n")
            try await app.waitUntil("naming it") { $0.feature("fileops")["rename"]["path"].string == fx.path("untitled folder") }
            try await app.type("Projects")
            try await app.key("return")
            try await app.waitUntil("named") { $0.pane.visibleNames.contains("Projects") && $0.feature("fileops")["rename"].isNull }
            try await app.waitUntil("Undo Rename is first") { $0.feature("undo")["undoTitle"].string == "Undo Rename" }
            try await app.key("cmd+z")
            try await app.waitUntil("untitled folder again") { $0.pane.visibleNames.contains("untitled folder") && !$0.pane.visibleNames.contains("Projects") }
            try await app.waitUntil("then Undo New Folder") { $0.feature("undo")["undoTitle"].string == "Undo New Folder" }
            try await app.key("cmd+z")
            try await app.waitUntil("the folder is gone") { !$0.pane.visibleNames.contains("untitled folder") }
            #expect(Self.names(t.trash.path) == ["untitled folder"])
        }
    }

    // MARK: refusals

    @Test("never overwrites: a taken name refuses the undo with a plain sentence, and it works once the name is free")
    func takenNameIsRefused() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await Self.select(app, fx, ["old.txt"])
            try await Self.rename(app, to: "new", expecting: "new.txt")
            try fx.write("old.txt", "someone else made this")
            try await app.waitUntil("the other old.txt is listed") { $0.pane.visibleNames.contains("old.txt") }

            try await app.key("cmd+z")
            try await app.waitUntil("the sheet says why") { $0.feature("fileops")["alert"]["title"].string != nil }
            let alert = try await Self.fileops(app)["alert"]
            #expect(alert["title"].string == "Couldn’t undo the rename.")
            #expect(alert["detail"].string == "An item named “old.txt” already exists in “\(fx.name)”.")
            #expect(Self.text(fx.path("old.txt")) == "someone else made this" && Self.text(fx.path("new.txt")) == "one", "nothing was overwritten or moved")
            try await app.command("fileops.alert.button-1")
            try await app.waitUntil("the sheet is gone") { $0.feature("fileops")["alert"].isNull }
            // the refused undo is still the next one, and Redo did not appear
            try await app.waitUntil("Undo is still offered") { $0.feature("undo")["undoTitle"].string == "Undo Rename" && $0.feature("undo")["canRedo"].bool == false }

            try fx.remove("old.txt")
            try await app.waitUntil("the name is free") { !$0.pane.visibleNames.contains("old.txt") }
            try await app.key("cmd+z")
            try await app.waitUntil("renamed back") { $0.pane.visibleNames.contains("old.txt") && !$0.pane.visibleNames.contains("new.txt") }
            #expect(Self.text(fx.path("old.txt")) == "one")
            try await app.waitUntil("and Redo is offered") { $0.feature("undo")["redoTitle"].string == "Redo Rename" }
        }
    }

    @Test("an item that is gone makes its entry stale: it is dropped, with a short message, and the next ⌘Z undoes the one before")
    func staleEntryIsDropped() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await Self.select(app, fx, ["old.txt"])
            try await Self.rename(app, to: "first", expecting: "first.txt")
            try await Self.rename(app, to: "second", expecting: "second.txt")
            try fx.remove("second.txt")  // gone behind the app's back
            try await app.waitUntil("it is gone from the list") { !$0.pane.visibleNames.contains("second.txt") }

            try await app.key("cmd+z")
            try await app.waitUntil("the sheet says it is not there") { $0.feature("fileops")["alert"]["title"].string != nil }
            let alert = try await Self.fileops(app)["alert"]
            #expect(alert["title"].string == "Couldn’t undo the rename.")
            #expect(alert["detail"].string == "“second.txt” is not there any more.")
            try await app.command("fileops.alert.button-1")
            try await app.waitUntil("dropped: nothing to redo, and the older rename is next") {
                $0.feature("undo")["canRedo"].bool == false && $0.feature("undo")["undoTitle"].string == "Undo Rename"
            }
            #expect(try await Self.undo(app)["levels"].int == 50)
        }
    }

    @Test("a duplicated folder the user worked in is refused, in plain words, and stays in place")
    func changedFolderIsKept() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await Self.select(app, fx, ["Alpha"])
            try await app.key("cmd+d")
            try await app.waitUntil("the copy") { $0.pane.visibleNames.contains("Alpha copy") }
            try await app.waitUntil("its identity is captured") { $0.feature("undo")["undoTitle"].string == "Undo Duplicate of “Alpha”" }
            try await app.waitUntil("what the duplicate held is stamped") { $0.feature("undo")["captured"].int == 1 }
            try fx.write("Alpha copy/my-work.txt", "hours of work")

            try await app.key("cmd+z")
            try await app.waitUntil("the sheet says why") { $0.feature("fileops")["alert"]["title"].string != nil }
            let alert = try await Self.fileops(app)["alert"]
            #expect(alert["title"].string == "Couldn’t undo the duplicate.")
            #expect(alert["detail"].string == "“Alpha copy” has changed since, so it was left alone.")
            #expect(Self.text(fx.path("Alpha copy/my-work.txt")) == "hours of work" && Self.names(t.trash.path).isEmpty)
            try await app.command("fileops.alert.button-1")
        }
    }

    // MARK: text fields keep their own undo

    @Test("⌘Z in the rename field undoes typing, never a file operation")
    func textFieldKeepsItsOwnUndo() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await Self.select(app, fx, ["report.pdf"])
            try await app.key("cmd+d")
            try await app.waitUntil("the copy") { $0.pane.visibleNames.contains("report copy.pdf") }
            try await app.waitUntil("Undo Duplicate") { $0.feature("undo")["undoTitle"].string == "Undo Duplicate of “report.pdf”" }

            try await Self.select(app, fx, ["notes.md"])
            try await app.key("return")
            try await app.waitUntil("renaming") { !$0.feature("fileops")["rename"].isNull }
            try await app.type("abc")
            try await app.waitUntil("typed") { $0.feature("fileops")["rename"]["text"].string == "abc.md" }
            try await app.key("cmd+z")
            try await app.waitUntil("the typing was undone") { $0.feature("fileops")["rename"]["text"].string != "abc.md" }
            #expect(Self.exists(fx.path("report copy.pdf")), "the duplicate was NOT undone")
            #expect(try await Self.undo(app)["undoTitle"].string == "Undo Duplicate of “report.pdf”")
            try await app.key("escape")
            try await app.waitUntil("renaming ended") { $0.feature("fileops")["rename"].isNull }
        }
    }

    // MARK: follow moved folders

    @Test("a pane inside a folder that undo renames follows it; Back and Forward are rebased; redo follows too")
    func paneFollowsRename() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await Self.select(app, fx, ["Alpha"])
            try await Self.rename(app, to: "Alpha2", expecting: "Alpha2")
            try await app.doubleClick(identifier: Self.row(fx, "Alpha2"))
            try await app.waitUntil("inside Alpha2") { $0.pane.path == fx.path("Alpha2") && $0.pane.visibleNames == ["inside.txt"] }

            try await app.key("cmd+z")  // renames Alpha2 back to Alpha — under the pane
            try await app.waitUntil("the pane followed to Alpha") { $0.pane.path == fx.path("Alpha") && $0.pane.visibleNames == ["inside.txt"] }
            try await app.key("cmd+[")
            try await app.waitUntil("Back goes to the folder we came from") { $0.pane.path == fx.path }
            try await app.key("cmd+]")
            try await app.waitUntil("Forward goes to Alpha, not to the old name") { $0.pane.path == fx.path("Alpha") }

            try await app.key("cmd+shift+z")
            try await app.waitUntil("redo carries the pane along again") { $0.pane.path == fx.path("Alpha2") && $0.pane.visibleNames == ["inside.txt"] }
            #expect(try await app.state().feature("followMoves")["followers"].strings.contains("panes"))
        }
    }

    @Test("a renamed folder keeps the view it was shown in (icons), also when the rename is undone")
    func folderKeepsItsViewWhenRenamed() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await app.doubleClick(identifier: Self.row(fx, "Alpha"))
            try await app.waitUntil("inside Alpha") { $0.pane.path == fx.path("Alpha") }
            try await app.key("cmd+1")
            try await app.waitUntil("Alpha is shown as icons") { $0.pane.viewMode == "icon" }
            try await app.key("cmd+up")
            try await app.waitUntil("up again") { $0.pane.path == fx.path }
            try await app.click(label: "List", role: "AXRadioButton")
            try await app.waitUntil("the list") { $0.pane.viewMode == "list" }

            try await Self.select(app, fx, ["Alpha"])
            try await Self.rename(app, to: "Alpha2", expecting: "Alpha2")
            try await app.doubleClick(identifier: Self.row(fx, "Alpha2"))
            try await app.waitUntil("Alpha2 opens as icons, as Alpha did") { $0.pane.path == fx.path("Alpha2") && $0.pane.viewMode == "icon" }

            try await app.key("cmd+z")  // back to Alpha, under the pane
            try await app.waitUntil("the pane followed, still icons") { $0.pane.path == fx.path("Alpha") && $0.pane.viewMode == "icon" }
        }
    }

    @Test("a renamed folder keeps the sort it was given (L1's per-folder memory), also when the rename is undone")
    func folderKeepsItsSortWhenRenamed() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await app.doubleClick(identifier: Self.row(fx, "Alpha"))
            try await app.waitUntil("inside Alpha") { $0.pane.path == fx.path("Alpha") }
            try await app.click(identifier: "column:kind")
            try await app.waitUntil("Alpha sorted by kind") { $0.pane.sortKey == "kind" }
            try await app.key("cmd+up")
            try await app.waitUntil("up again") { $0.pane.path == fx.path }
            try await app.click(identifier: "column:name")  // the last sort used anywhere is now Name
            try await app.waitUntil("the parent sorted by name") { $0.pane.sortKey == "name" }

            try await Self.select(app, fx, ["Alpha"])
            try await Self.rename(app, to: "Alpha2", expecting: "Alpha2")
            try await app.doubleClick(identifier: Self.row(fx, "Alpha2"))
            try await app.waitUntil("Alpha2 is sorted by kind, as Alpha was") { $0.pane.path == fx.path("Alpha2") && $0.pane.sortKey == "kind" }

            try await app.key("cmd+z")  // back to Alpha, under the pane
            try await app.waitUntil("the pane followed, still by kind") { $0.pane.path == fx.path("Alpha") && $0.pane.sortKey == "kind" }
            #expect(try await app.state().feature("followMoves")["followers"].strings.contains("list-view"))
        }
    }

    @Test("a drop that moved items is undone like any move: Edit ▸ Undo names it, ⌘Z puts them back")
    func dropIsUndoable() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        let userData = try Fixture.make([:], prefix: "se-fixture-userdata")
        defer { fx.delete(); t.trash.delete(); userData.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path, env: t.env) { app in
            // D1's seam: the real drop destination gets what AppKit hands it for a drag of our own onto the folder "Beta"
            let job: [String: Any] = [
                "urls": [fx.path("report.pdf"), fx.path("notes.md")], "source": "own", "modifiers": [String](), "phase": "drop",
                "target": ["entry": fx.path("Beta")],
            ]
            try JSONSerialization.data(withJSONObject: job).write(to: URL(fileURLWithPath: userData.path("e2e-drop.json")))
            #expect(try await app.command("dragdrop.e2e-drop"))
            try await app.waitUntil("moved into Beta") { !$0.pane.visibleNames.contains("report.pdf") && !$0.pane.visibleNames.contains("notes.md") }
            #expect(Self.names(fx.path("Beta")) == ["notes.md", "report.pdf"])
            try await app.waitUntil("Undo names the drop") { $0.feature("undo")["undoTitle"].string == "Undo Move of 2 Items" }

            try await app.key("cmd+z")
            try await app.waitUntil("both are back") { $0.pane.visibleNames.contains("report.pdf") && $0.pane.visibleNames.contains("notes.md") }
            #expect(Self.names(fx.path("Beta")).isEmpty && Self.text(fx.path("report.pdf")) == "pdf")
        }
    }

    @Test("one history for every tab and window: a rename in one tab moves the other tab's pane, and ⌘Z in the other tab undoes it")
    func followAndUndoAcrossTabs() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await app.key("cmd+t")
            try await app.waitUntil("a second tab") { $0.focusedWindow?.tabs.count == 2 && $0.focusedWindow?.activeTab?.index == 1 }
            try await app.doubleClick(identifier: Self.row(fx, "Alpha"))
            try await app.waitUntil("tab 1 is inside Alpha") { $0.pane.path == fx.path("Alpha") }
            try await app.key("cmd+shift+[")
            try await app.waitUntil("tab 0 shows") { $0.focusedWindow?.activeTab?.index == 0 }

            try await Self.select(app, fx, ["Alpha"])
            try await Self.rename(app, to: "Alpha2", expecting: "Alpha2")
            try await app.waitUntil("tab 1, which nobody is looking at, followed the folder") {
                $0.focusedWindow?.tabs[1].activePane?.path == fx.path("Alpha2")
            }
            #expect(try await app.state().focusedWindow?.tabs[0].activePane?.path == fx.path, "tab 0 stays where it was")

            // the other tab undoes it: the history is the app's, not the tab's
            try await app.key("cmd+shift+]")
            try await app.waitUntil("tab 1 shows") { $0.focusedWindow?.activeTab?.index == 1 }
            let menu = try await Self.editMenu(app, undo: "Undo Rename", redo: "Redo")
            #expect(menu.undo.enabled, "tab 1 offers the rename tab 0 did")
            try await app.key("cmd+z")
            try await app.waitUntil("tab 1 followed it back to Alpha") { $0.pane.path == fx.path("Alpha") && $0.pane.visibleNames == ["inside.txt"] }
            #expect(Self.exists(fx.path("Alpha/inside.txt")) && !Self.exists(fx.path("Alpha2")))
        }
    }

    @Test("the history is the app's: with the window closed Edit ▸ Undo still undoes, and a new window redoes it")
    func historyOutlivesItsWindow() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await Self.select(app, fx, ["old.txt"])
            try await Self.rename(app, to: "new", expecting: "new.txt")
            try await app.key("cmd+w")  // the only tab: the window closes, the app stays (like Finder)
            try await app.waitUntil("no window is left") { $0.windows.isEmpty }

            // no window: the real Edit menu still names and offers the rename (the app delegate answers `undo:`)
            var menu = try await Self.editMenu(app, undo: "Undo Rename", redo: "Redo")
            #expect(menu.undo.enabled && !menu.redo.enabled, "the history did not go with the window: \(menu.undo)")
            try await app.command("edit.undo")
            try await app.waitUntil("undone with no window open") { $0.feature("undo")["redoTitle"].string == "Redo Rename" && $0.feature("undo")["busy"].bool == false }
            #expect(Self.text(fx.path("old.txt")) == "one" && !Self.exists(fx.path("new.txt")))
            menu = try await Self.editMenu(app, undo: "Undo", redo: "Redo Rename")
            #expect(!menu.undo.enabled && menu.redo.enabled)

            // a new window offers what the closed one did
            #expect(try await app.menu(["File", "New Window"]).performed)
            try await app.waitUntil("a window again") { $0.windows.count == 1 && $0.pane.visibleNames.contains("old.txt") }
            menu = try await Self.editMenu(app, undo: "Undo", redo: "Redo Rename")
            #expect(menu.redo.enabled, "the new window offers the redo")
            try await app.key("cmd+shift+z")
            try await app.waitUntil("renamed again") { $0.pane.visibleNames.contains("new.txt") && !$0.pane.visibleNames.contains("old.txt") }
            #expect(Self.text(fx.path("new.txt")) == "one" && !Self.exists(fx.path("old.txt")))
        }
    }

    @Test("a pane inside a folder that is trashed goes to its parent")
    func paneLeavesTrashedFolder() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await app.key("cmd+shift+n")
            try await app.waitUntil("naming it") { $0.feature("fileops")["rename"]["path"].string == fx.path("untitled folder") }
            try await app.key("return")
            try await app.waitUntil("created") { $0.pane.visibleNames.contains("untitled folder") && $0.feature("fileops")["rename"].isNull }
            try await app.doubleClick(identifier: Self.row(fx, "untitled folder"))
            try await app.waitUntil("inside it") { $0.pane.path == fx.path("untitled folder") }
            try await app.waitUntil("Undo New Folder") { $0.feature("undo")["undoTitle"].string == "Undo New Folder" }

            try await app.key("cmd+z")  // the folder goes to the Trash with the pane inside
            try await app.waitUntil("the pane left for the parent") { $0.pane.path == fx.path && !$0.pane.visibleNames.contains("untitled folder") }
            #expect(Self.names(t.trash.path) == ["untitled folder"])
            let state = try await app.state()
            #expect(state.pane.canGoBack == false || !state.pane.path.hasSuffix("untitled folder"))
        }
    }

    @Test("a new operation after an undo clears Redo; an undo is never itself undoable")
    func newOperationClearsRedo() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await Self.select(app, fx, ["old.txt"])
            try await Self.rename(app, to: "new", expecting: "new.txt")
            try await app.waitUntil("Undo Rename") { $0.feature("undo")["undoTitle"].string == "Undo Rename" }
            try await app.key("cmd+z")
            try await app.waitUntil("undone, Redo offered") { $0.pane.visibleNames.contains("old.txt") && $0.feature("undo")["redoTitle"].string == "Redo Rename" }
            try await app.waitUntil("the undo finished") { $0.feature("undo")["busy"].bool == false }

            try await Self.rename(app, to: "other", expecting: "other.txt")
            try await app.waitUntil("a new operation clears Redo") { $0.feature("undo")["canRedo"].bool == false && $0.feature("undo")["undoTitle"].string == "Undo Rename" }
            let menu = try await Self.editMenu(app, undo: "Undo Rename", redo: "Redo")
            #expect(menu.undo.enabled && !menu.redo.enabled)
            try await app.key("cmd+z")
            try await app.waitUntil("only the new rename was undone") { $0.pane.visibleNames.contains("old.txt") && !$0.pane.visibleNames.contains("other.txt") }
            try await app.waitUntil("nothing older to undo") { $0.feature("undo")["canUndo"].bool == false }
            #expect(!Self.exists(fx.path("new.txt")))
        }
    }

    @Test("the history keeps the last 50 operations (the older ones can no longer be undone)")
    func historyIsFifty() async throws {
        let fx = try Fixture.make(["a.txt": "a"])
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await Self.select(app, fx, ["a.txt"])
            for i in 1...53 {
                try await app.key("cmd+d")  // the copy is selected afterwards, so the next ⌘D duplicates that one
                try await app.waitUntil("duplicate \(i)") { $0.pane.visibleNames.count == i + 1 && $0.pane.selection.count == 1 }
            }
            #expect(try await Self.undo(app)["levels"].int == 50)
            var undone = 0
            while try await Self.undo(app)["canUndo"].bool == true, undone < 60 {
                try await app.key("cmd+z")
                undone += 1
                let expected = 54 - undone
                try await app.waitUntil("undo \(undone) finished") { $0.feature("undo")["busy"].bool == false && $0.pane.visibleNames.count == expected }
            }
            #expect(undone == 50, "53 operations were done, only the last 50 can be undone (undid \(undone))")
            #expect(try await app.state().pane.visibleNames.count == 4, "the three oldest duplicates stay")
        }
    }

    // MARK: the screenshot

    @Test("screenshot: an undo refused because the name is taken — light and dark", arguments: [Appearance.light, Appearance.dark])
    func screenshot(appearance: Appearance) async throws {
        let fx = try Fixture.make([
            "Invoices": .folder, "Photos": .folder, "Archive": .folder, "budget.xlsx": .sized(42_000), "invoice-2026-11.pdf": .sized(184_000),
            "notes.md": .sized(6_000), "readme.txt": .sized(900),
        ])
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, appearance: appearance, env: t.env) { app in
            try await Self.select(app, fx, ["readme.txt"])
            try await Self.rename(app, to: "about", expecting: "about.txt")
            try await app.waitUntil("Undo Rename") { $0.feature("undo")["undoTitle"].string == "Undo Rename" }
            try fx.write("readme.txt", "someone else made this")
            try await app.waitUntil("the other readme.txt is listed") { $0.pane.visibleNames.contains("readme.txt") }
            try await app.key("cmd+z")
            try await app.waitUntil("the sheet says why") { $0.feature("fileops")["alert"]["title"].string == "Couldn’t undo the rename." }
            try await app.screenshot(appearance == .dark ? "U1-undo-dark" : "U1-undo")
            try await app.command("fileops.alert.button-1")
        }
    }
}
