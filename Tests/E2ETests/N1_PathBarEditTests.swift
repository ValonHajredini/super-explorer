import E2EKit
import Foundation
import Testing

/// N1 — typing a path in the path bar itself (the design's "Editable address bar", Hap's ⌘L): ⌘L, or a click on the bar's empty
/// space, turns the crumbs into a text field in place. Type or paste a path, matching subfolders are suggested above it (Tab / ↓
/// complete), Enter goes exactly where you typed (Q2.12), Esc gives the crumbs back. ⇧⌘G stays Finder's Go to Folder sheet.
@Suite("N1 · Typing a path in the path bar")
struct N1_PathBarEditTests {
    static let tree: [String: Fixture.Node] = [
        "Alpha/Inner/deep.txt": "d", "Alphabet": .folder, "Beta": .folder, "notes.md": "n",
        "reports": .folder, "resumes": .folder, "résumé.pdf": "r", ".hidden": .folder,
    ]

    static func isEditing(_ app: SuperExplorerApp) async throws -> Bool {
        try await app.state().feature("pathbar")["editing"].bool == true
    }

    /// ⌘L, and wait for the field.
    static func open(_ app: SuperExplorerApp) async throws {
        try await app.waitUntil("the folder is listed") { $0.pane.loadState == "loaded" }
        try await app.key("cmd+l")
        try await app.waitUntil("the path bar is a field") { $0.feature("pathbar")["editing"].bool == true }
        try await app.waitForElement("the path field") { $0.identifier == "pathbar.field" }
    }

    static func closed(_ app: SuperExplorerApp) async throws {
        try await app.waitUntil("the crumbs are back") { $0.feature("pathbar")["editing"].bool == false }
    }

    static func field(_ app: SuperExplorerApp) async throws -> String {
        try await app.elements().with(identifier: "pathbar.field")?.value ?? ""
    }

    static func suggestions(_ app: SuperExplorerApp) async throws -> [String] {
        try await app.elements().identifiers(withPrefix: "pathbar.suggestion:").map { String($0.dropFirst("pathbar.suggestion:".count)) }
    }

    static func isHighlighted(_ els: [UIElement], _ path: String) -> Bool {
        guard let cell = els.with(identifier: "pathbar.suggestion:\(path)") else { return false }
        return els.contains { $0.role == "AXRow" && $0.selected && abs($0.frame.minY - cell.frame.minY) < 1 && $0.frame.minX <= cell.frame.minX }
    }

    static func waitForHighlight(_ app: SuperExplorerApp, _ path: String) async throws {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if isHighlighted(try await app.elements(), path) { return }
            try await Task.sleep(for: .milliseconds(60))
        }
        throw E2EError.timeout("the suggestion \(path) to be highlighted")
    }

    // MARK: opening

    @Test("⌘L turns the path bar into a field holding the whole path; typing a path and Enter goes there")
    func commandLTypeAndEnter() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let item = try await app.menu(["Go", "Edit Path"], perform: false)
            #expect(item.found && item.enabled, "Go ▸ Edit Path (⌘L) is in the menu")
            try await Self.open(app)
            #expect(try await Self.field(app) == fx.path + "/", "the field opens on the folder you are in")
            #expect(try await app.state().feature("navigation")["goToFolderOpen"].bool != true, "⌘L is not the sheet")

            // the whole text is selected: typing replaces it
            try await app.type(fx.path("Beta"))
            try await app.key("return")
            try await app.waitUntil("Enter goes to what was typed") { $0.pane.path == fx.path("Beta") }
            try await Self.closed(app)
            #expect(try await app.state().feature("pathbar")["url"].string == fx.path("Beta"), "the crumbs show the new folder")
        }
    }

    @Test("A click on the empty part of the bar does the same")
    func clickOnEmptySpace() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Beta")) { app in
            try await app.waitUntil("listed") { $0.pane.loadState == "loaded" }
            let last = try await N1_PathBarTests.crumb(app, "Beta")
            let state = try await app.state()
            let width = try #require(state.focusedWindow?.width)
            // the far right of the bar, past the last crumb — left of the preview pane (P1) when that is shown
            let right = width - (state.feature("preview")["width"].double ?? 0)
            #expect(right - 40 > last.frame.maxX, "room right of the last crumb")
            try await app.click(x: right - 40, y: last.frame.midY)
            try await app.waitUntil("the bar became a field") { $0.feature("pathbar")["editing"].bool == true }
            #expect(try await Self.field(app) == fx.path("Beta") + "/")
            try await app.type("..")
            try await app.key("return")
            try await app.waitUntil("went up where typed") { $0.pane.path == fx.path }
        }
    }

    @Test("A click on a crumb still goes there (it does not start typing)")
    func crumbClickIsNotEditing() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Alpha/Inner")) { app in
            let alpha = try await N1_PathBarTests.crumb(app, "Alpha")
            try await app.click(x: alpha.frame.midX, y: alpha.frame.midY)
            try await app.waitUntil("went to the crumb") { $0.pane.path == fx.path("Alpha") }
            #expect(try await Self.isEditing(app) == false)
        }
    }

    // MARK: leaving

    @Test("Esc gives the crumbs back and the keyboard returns to the list; nothing moved")
    func escape() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.open(app)
            try await app.type(fx.path("Beta"))
            try await app.key("escape")
            try await Self.closed(app)
            #expect(try await app.state().pane.path == fx.path, "Esc cancels: nothing moved")
            _ = try await N1_PathBarTests.crumb(app, fx.name)  // the crumbs are on screen again
            try await app.key("down")  // the arrow keys are the list's again
            try await app.waitUntil("the list has the keyboard") { !$0.pane.selectedNames.isEmpty }
        }
    }

    @Test("Clicking elsewhere puts the crumbs back too, and the click is not lost")
    func clickElsewhere() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.open(app)
            try await app.waitForElement("the list") { $0.identifier == "entry:\(fx.path("notes.md"))" }
            try await app.click(identifier: "entry:\(fx.path("notes.md"))")
            try await Self.closed(app)
            try await app.waitUntil("the click selected the row") { $0.pane.selectedNames == ["notes.md"] }
            #expect(try await app.state().pane.path == fx.path)
        }
    }

    @Test("A path that does not exist says so in plain words and keeps the field to fix it")
    func missingPath() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.open(app)
            let bogus = fx.path("no/such/folder")
            try await app.type(bogus)
            try await app.key("return")
            try await app.waitForElement("the message") { $0.identifier == "pathbar.error" }
            let message = try await app.elements().text(identifier: "pathbar.error")
            #expect(message == "“\(bogus)” doesn’t exist.", "\(String(describing: message))")
            #expect(try await Self.isEditing(app), "the field stays")
            #expect(try await Self.field(app) == bogus, "what you typed is still there to fix")
            #expect(try await app.state().pane.path == fx.path, "nothing moved")

            try await app.type("x")  // typing on clears the message
            try await app.waitUntil("the message is gone") { _ in true }
            #expect(try await app.elements().with(identifier: "pathbar.error") == nil)
            try await app.key("escape")
            try await Self.closed(app)
        }
    }

    // MARK: suggestions

    @Test("Typing suggests matching subfolders above the field; Tab completes, ↓ moves, Enter on a highlighted row goes there")
    func suggestionsTabAndArrow() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.open(app)
            try await app.type(fx.path("al"))  // lower case: the match ignores case
            try await app.waitForElement("Alpha is suggested") { $0.identifier == "pathbar.suggestion:\(fx.path("Alpha"))" }
            #expect(try await Self.suggestions(app) == [fx.path("Alpha"), fx.path("Alphabet")], "folders only, sorted")

            // the dropdown floats above the field, not over the list's rows or below the window
            let els = try await app.elements()
            let field = try #require(els.with(identifier: "pathbar.field"))
            let row = try #require(els.with(identifier: "pathbar.suggestion:\(fx.path("Alpha"))"))
            #expect(row.frame.maxY <= field.frame.minY + 1, "the suggestions sit above the field")

            try await app.key("tab")  // completes the first row and keeps drilling
            try await app.waitForElement("Inner is suggested") { $0.identifier == "pathbar.suggestion:\(fx.path("Alpha/Inner"))" }
            #expect(try await Self.field(app) == fx.path("Alpha") + "/")
            #expect(try await Self.suggestions(app) == [fx.path("Alpha/Inner")])

            try await app.key("down")
            try await Self.waitForHighlight(app, fx.path("Alpha/Inner"))
            try await app.key("return")
            try await app.waitUntil("Enter on a highlighted row goes there") { $0.pane.path == fx.path("Alpha/Inner") }
            try await Self.closed(app)
        }
    }

    @Test("Clicking a suggestion goes there; dot-folders are offered only when you type a dot")
    func clickingASuggestion() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.open(app)
            try await app.type(fx.path("") + "/")
            try await app.waitForElement("suggestions") { $0.identifier == "pathbar.suggestion:\(fx.path("Beta"))" }
            #expect(try await Self.suggestions(app).contains(fx.path(".hidden")) == false)
            try await app.type("Be")
            try await app.waitUntil("the list narrowed") { _ in true }
            try await app.waitForElement("Beta") { $0.identifier == "pathbar.suggestion:\(fx.path("Beta"))" && $0.frame.height > 0 }
            try await app.click(identifier: "pathbar.suggestion:\(fx.path("Beta"))")
            try await app.waitUntil("a click on a row picks it") { $0.pane.path == fx.path("Beta") }
            try await Self.closed(app)
        }
    }

    // MARK: Q2.12 — Enter goes exactly where you typed

    @Test("Enter goes to what was typed, though the list for an earlier, shorter text is still on its way")
    func lateListNeverOverridesEnter() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_SUGGEST_DELAY_MS": "700"]) { app in
            try await Self.open(app)
            try await app.type(fx.path("r"))  // "…/r" is asked; the answer ("reports", "resumes") is 700 ms late
            try await Task.sleep(for: .milliseconds(250))
            try await app.type("ésumé.pdf")  // typed while that answer is in flight
            try await app.key("return")
            try await app.waitUntil("Enter went to the typed file, not to a suggestion") { $0.pane.path == fx.path && $0.pane.selectedNames == ["résumé.pdf"] }
            try await Self.closed(app)
            try await Task.sleep(for: .milliseconds(1_000))  // the late answer finds nobody to change
            let state = try await app.state()
            #expect(state.pane.path == fx.path && state.pane.selectedNames == ["résumé.pdf"], "\(state.pane.path) \(state.pane.selectedNames)")
            #expect(try await Self.suggestions(app).isEmpty, "and no dropdown comes back")
        }
    }

    @Test("Enter goes to what was typed, never to a row of the list for an earlier, shorter text that is still showing")
    func staleListNeverOverridesEnter() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.open(app)
            try await app.type(fx.path("r"))
            try await app.waitForElement("the list for “…/r”") { $0.identifier == "pathbar.suggestion:\(fx.path("reports"))" }
            try await app.type("ésumé.pdf")  // typed and Enter at once: the list on screen is still the one for “…/r”
            try await app.key("return")
            try await app.waitUntil("Enter went to the typed file, not to “reports”") { $0.pane.path == fx.path && $0.pane.selectedNames == ["résumé.pdf"] }
            try await Self.closed(app)
        }
    }

    // MARK: ⌘L and the sheet

    @Test("With the path bar hidden ⌘L has nowhere to type, so it opens Go to Folder's sheet; ⇧⌘G is always the sheet")
    func hiddenBarFallsBackToTheSheet() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.waitUntil("listed") { $0.pane.loadState == "loaded" }
            try await app.key("cmd+shift+g")
            try await app.waitUntil("⇧⌘G opens the sheet, the bar stays crumbs") {
                $0.feature("navigation")["goToFolderOpen"].bool == true && $0.feature("pathbar")["editing"].bool == false
            }
            try await app.key("escape")
            try await N1_GoToFolderTests.closed(app)

            try await app.key("cmd+opt+p")  // hide the path bar
            try await app.waitUntil("hidden") { $0.feature("pathbar")["visible"].bool == false }
            try await app.key("cmd+l")
            try await app.waitUntil("⌘L opens the sheet instead") { $0.feature("navigation")["goToFolderOpen"].bool == true }
            #expect(try await Self.isEditing(app) == false)
        }
    }

    @Test("The bar as a field with its suggestions looks native (screenshot)")
    func screenshot() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.open(app)
            try await app.type(fx.path("al"))
            try await app.waitForElement("the suggestions") { $0.identifier == "pathbar.suggestion:\(fx.path("Alphabet"))" }
            try await app.key("down")
            try await Self.waitForHighlight(app, fx.path("Alpha"))
            try await app.screenshot("N1-path-bar-edit")
        }
    }
}
