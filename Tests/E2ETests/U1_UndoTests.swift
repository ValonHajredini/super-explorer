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
}
