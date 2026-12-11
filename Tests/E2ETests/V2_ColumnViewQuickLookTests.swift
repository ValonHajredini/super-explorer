import E2EKit
import Foundation
import Testing

/// V2 × Q1 — Quick Look in the column view. The panel is the system's and its control is the window's (Q1), so these tests check
/// what only the columns can get wrong: Space reaches Quick Look from inside `NSBrowser` (whose own type-to-select asks its delegate
/// before every key), the zoom starts at the row's icon although the browser draws its rows itself, and the arrow keys the panel
/// hands back move the browser's selection.
@Suite("V2 · Column view · Quick Look", .serialized, .needsAwakeDisplay)
struct V2_ColumnViewQuickLookTests {
    static let tree: [String: Fixture.Node] = [
        "Docs/a.txt": "alpha", "Docs/b.txt": "beta", "Docs/my file.txt": "1", "Docs/my notes.txt": "2", "Docs/myth.txt": "3",
        "zebra.txt": "z",
    ]

    static func quickLook(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("quicklook") }

    static func waitOpen(_ app: SuperExplorerApp, showing path: String, items: [String]? = nil) async throws {
        try await app.waitUntil("the Quick Look panel is open on \(path)") { state in
            let ql = state.feature("quicklook")
            return ql["visible"].bool == true && ql["current"].string == path && (items == nil || ql["items"].strings == items)
        }
    }

    static func waitClosed(_ app: SuperExplorerApp) async throws {
        try await app.waitUntil("the Quick Look panel is closed") { $0.feature("quicklook")["visible"].bool != true }
    }

    @Test("Space opens Quick Look on the file selected in a column, out of the row's icon; ↓ moves the selection and the panel follows")
    func spaceInAColumn() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await V2_ColumnViewTests.withColumns(fx) { app in
            let (a, b) = (fx.path("Docs/a.txt"), fx.path("Docs/b.txt"))
            try await app.click(identifier: V2_ColumnViewTests.entry(fx.path("Docs")))
            try await app.waitUntil("Docs opens a column") { $0.columns.folders == [fx.path, fx.path("Docs")] }
            try await app.click(identifier: V2_ColumnViewTests.entry(a))
            try await app.waitUntil("a.txt is selected and previewed") { $0.pane.selectedNames == ["a.txt"] && $0.columns.preview?.name == "a.txt" }

            _ = try await app.key("space")
            try await Self.waitOpen(app, showing: a, items: [a])
            // opening Quick Look changes nothing in the columns
            var s = try await app.state()
            #expect(s.pane.selectedNames == ["a.txt"] && s.columns.folders == [fx.path, fx.path("Docs")])

            // the zoom starts at the row's icon: a small square at the row's leading edge, inside the row
            let source = try await Self.quickLook(app)["source"]
            let (x, y, w, h) = (source["x"].double ?? -1, source["y"].double ?? -1, source["width"].double ?? 0, source["height"].double ?? 0)
            let row = try #require(try await app.element(identifier: V2_ColumnViewTests.entry(a)))
            #expect((12...40).contains(w) && (12...40).contains(h), "icon size \(w)×\(h)")
            #expect(y >= row.frame.minY && y + h <= row.frame.maxY, "icon \(y)…\(y + h) in row \(row.frame.minY)…\(row.frame.maxY)")
            #expect(x >= row.frame.minX && x < row.frame.minX + 40, "icon x \(x) near the row's leading edge \(row.frame.minX)")

            // ↓ while the panel is the key window: the panel hands it to the browser, the selection moves and the panel follows
            #expect(try await app.command("quicklook.test.down"))
            try await Self.waitOpen(app, showing: b)
            s = try await app.state()
            #expect(s.pane.selectedNames == ["b.txt"] && s.columns.preview?.name == "b.txt")

            // Space closes it again; the columns are where they were
            _ = try await app.key("space")
            try await Self.waitClosed(app)
            #expect(try await app.state().columns.folders == [fx.path, fx.path("Docs")])

            // a folder selected in a column is previewed as itself (Finder), and the zoom starts at its row. (← rather than a click:
            // a second click on the Docs row within the double-click interval of the first is a double-click to its column, even
            // with other clicks in between — it would open Docs.)
            _ = try await app.key("left")
            try await app.waitUntil("Docs is selected") { $0.pane.selectedNames == ["Docs"] && $0.pane.path == fx.path }
            _ = try await app.key("space")
            try await Self.waitOpen(app, showing: fx.path("Docs"), items: [fx.path("Docs")])
            #expect(try await Self.quickLook(app)["source"]["width"].double ?? 0 > 0, "the folder's row is on screen: the panel zooms out of it")
            _ = try await app.key("space")
            try await Self.waitClosed(app)
        }
    }

    @Test("a space typed in the middle of a name belongs to the browser's type-select, not to Quick Look")
    func spaceWhileTypingAName() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await V2_ColumnViewTests.withColumns(fx) { app in
            try await app.click(identifier: V2_ColumnViewTests.entry(fx.path("Docs")))
            try await app.waitUntil("Docs opens a column") { $0.columns.folders == [fx.path, fx.path("Docs")] }
            try await app.click(identifier: V2_ColumnViewTests.entry(fx.path("Docs/b.txt")))
            try await app.waitUntil("b.txt is selected") { $0.pane.selectedNames == ["b.txt"] }
            try await app.type("my")
            try await app.waitUntil("“my” found my file.txt") { $0.pane.selectedNames == ["my file.txt"] }
            // "my" + Space + "n" = "my n": the column jumps to my notes.txt and no panel opens
            _ = try await app.key("space")
            try await app.type("n")
            try await app.waitUntil("“my n” found my notes.txt") { $0.pane.selectedNames == ["my notes.txt"] }
            #expect(try await Self.quickLook(app)["visible"].bool != true)
            // after the system's type-select pause (about a second; nothing to poll for) Space is Quick Look's again
            try await Task.sleep(for: .seconds(2))
            _ = try await app.key("space")
            try await Self.waitOpen(app, showing: fx.path("Docs/my notes.txt"), items: [fx.path("Docs/my notes.txt")])
            _ = try await app.key("space")
            try await Self.waitClosed(app)
        }
    }
}
