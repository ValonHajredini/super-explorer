import E2EKit
import Foundation
import Testing

/// N1 — Go to Folder (⇧⌘G, Finder's): a sheet to type or paste a path, with completion. Enter goes exactly where you typed.
/// (⌘L types the path in the path bar itself: `N1_PathBarEditTests`.)
@Suite("N1 · Go to Folder")
struct N1_GoToFolderTests {
    static let tree: [String: Fixture.Node] = [
        "Alpha/Inner/deep.txt": "d", "Alphabet": .folder, "Beta": .folder, "notes.md": "n",
        "reports": .folder, "resumes": .folder, "résumé.pdf": "r", ".hidden": .folder,
    ]

    static func open(_ app: SuperExplorerApp) async throws {
        try await app.waitUntil("the folder is listed") { $0.pane.loadState == "loaded" }
        try await app.key("cmd+shift+g")
        try await app.waitUntil("the sheet is open") { $0.feature("navigation")["goToFolderOpen"].bool == true }
        try await app.waitForElement("the path field") { $0.identifier == "gotofolder.field" }
    }

    static func closed(_ app: SuperExplorerApp) async throws {
        try await app.waitUntil("the sheet is closed") { $0.feature("navigation")["goToFolderOpen"].bool == false }
    }

    /// Is the suggestion for this folder the highlighted row? (a table row carries the selected flag, its cell the identifier)
    static func isHighlighted(_ els: [UIElement], _ path: String) -> Bool {
        guard let cell = els.with(identifier: "gotofolder.suggestion:\(path)") else { return false }
        return els.contains { $0.role == "AXRow" && $0.selected && abs($0.frame.minY - cell.frame.minY) < 1 && $0.frame.minX <= cell.frame.minX }
    }

    static func field(_ app: SuperExplorerApp) async throws -> String {
        try await app.elements().with(identifier: "gotofolder.field")?.value ?? ""
    }

    // MARK: opening, typing, Enter

    @Test("⇧⌘G opens the sheet with the current folder selected; typing a path and Enter goes there")
    func typeAPathAndEnter() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let go = try await app.menu(["Go", "Go to Folder…"], perform: false)
            #expect(go.found && go.enabled, "Go ▸ Go to Folder… (⇧⌘G) is in the menu")
            try await Self.open(app)
            #expect(try await Self.field(app) == fx.path + "/", "opens on the folder you are in, ready to be replaced")

            try await app.type(fx.path("Beta"))
            try await app.key("return")
            try await app.waitUntil("Enter goes to what was typed") { $0.pane.path == fx.path("Beta") }
            try await Self.closed(app)
        }
    }

    @Test("~ is your home, a relative path starts in the current folder, quotes and file:// are fine")
    func tildeRelativeQuotesAndUrls() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome(["todo.txt": "x"])
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            try await Self.open(app)
            try await app.type("~/Documents")
            try await app.key("return")
            try await app.waitUntil("~ expands") { $0.pane.path == home.path("Documents") }

            try await Self.open(app)
            try await app.type("../Downloads")
            try await app.key("return")
            try await app.waitUntil("a relative path starts in the folder you are in") { $0.pane.path == home.path("Downloads") }

            try await Self.open(app)
            try await app.type("\"\(fx.path("Alpha/Inner"))\"")
            try await app.key("return")
            try await app.waitUntil("quotes (as pasted from a terminal) are dropped") { $0.pane.path == fx.path("Alpha/Inner") }

            try await Self.open(app)
            try await app.type("file://\(fx.path("Beta"))")
            try await app.key("return")
            try await app.waitUntil("a file:// URL works") { $0.pane.path == fx.path("Beta") }
        }
    }

    @Test("A file path opens its folder and selects the file, as the folder spells it")
    func aFilePathSelectsTheFile() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path, home: home.path) { app in
            try await Self.open(app)
            try await app.type(fx.path("notes.md"))
            try await app.key("return")
            try await app.waitUntil("the folder opens with the file selected") { $0.pane.path == fx.path && $0.pane.selectedNames == ["notes.md"] }
            // the other Unicode spelling of a name still selects the row the list shows
            let decomposed = "re\u{301}sume\u{301}.pdf"
            try await Self.open(app)
            try await app.type(fx.path(decomposed))
            try await app.key("return")
            try await app.waitUntil("accents typed another way still select the file") { $0.pane.selectedNames == ["résumé.pdf"] }
        }
    }

    @Test("A folder typed in another case opens under its real name, so Up selects it")
    func aFolderTypedInAnotherCaseOpensUnderItsRealName() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        // a case-sensitive volume has no folder under the other spelling: nothing to prove there
        guard FileManager.default.fileExists(atPath: fx.path("ALPHA")) else { return }
        try await SuperExplorerApp.withApp(startPath: home.path, home: home.path) { app in
            try await Self.open(app)
            try await app.type(fx.path("ALPHA") + "/")
            try await app.key("return")
            try await app.waitUntil("the pane names the folder as the disk does") { $0.pane.path == fx.path("Alpha") }
            #expect(try await app.state().windows.first?.title == "Alpha", "the window is titled as the folder is spelled")
            try await app.key("cmd+up")
            try await app.waitUntil("Up selects the folder we came from") { $0.pane.path == fx.path && $0.pane.selectedNames == ["Alpha"] }
        }
    }

    @Test("A path that does not exist says so in plain words and keeps the sheet open")
    func missingPath() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.open(app)
            let bogus = fx.path("no/such/folder")
            try await app.type(bogus)
            try await app.key("return")
            try await app.waitForElement("the message") { $0.identifier == "gotofolder.error" }
            let message = try await app.elements().text(identifier: "gotofolder.error")
            #expect(message == "“\(bogus)” doesn’t exist.", "\(String(describing: message))")
            #expect(try await app.state().feature("navigation")["goToFolderOpen"].bool == true, "the sheet stays open")
            #expect(try await app.state().pane.path == fx.path, "nothing moved")
            #expect(try await Self.field(app) == bogus, "what you typed is still there to fix")

            // typing again clears the message
            try await app.type("x")
            try await app.waitUntil("the message is gone") { _ in true }
            #expect(try await app.elements().with(identifier: "gotofolder.error") == nil)
            try await app.key("escape")
            try await Self.closed(app)
        }
    }

    @Test("A sheet is modal: ⌘↑ and Go ▸ Back do nothing behind it")
    func commandsWaitBehindTheSheet() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Alpha")) { app in
            try await Self.open(app)
            let up = try await app.menu(["Go", "Enclosing Folder"], perform: false)
            #expect(up.found && !up.enabled, "the Go menu is dimmed while the sheet is up")
            try await app.key("cmd+up")
            try await app.key("cmd+shift+g")  // and a second sheet is not stacked on the first
            #expect(try await app.state().pane.path == fx.path("Alpha"), "nothing moved behind the sheet")
            try await app.key("escape")
            try await Self.closed(app)
            #expect(try await app.menu(["Go", "Enclosing Folder"], perform: false).enabled, "the menu is back once it is closed")
        }
    }

    // MARK: suggestions

    @Test("Typing suggests matching subfolders; ↓ moves, Tab completes, Enter on a highlighted row goes there")
    func suggestions() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.open(app)
            try await app.type(fx.path("al"))  // lower case: the match ignores case
            try await app.waitForElement("Alpha is suggested") { $0.identifier == "gotofolder.suggestion:\(fx.path("Alpha"))" }
            var rows = try await app.elements().identifiers(withPrefix: "gotofolder.suggestion:")
            #expect(rows == ["gotofolder.suggestion:\(fx.path("Alpha"))", "gotofolder.suggestion:\(fx.path("Alphabet"))"], "folders only, sorted: \(rows)")

            // Tab completes the first row and keeps drilling: Alpha's subfolders are offered next
            try await app.key("tab")
            try await app.waitForElement("Inner is suggested") { $0.identifier == "gotofolder.suggestion:\(fx.path("Alpha/Inner"))" }
            #expect(try await Self.field(app) == fx.path("Alpha") + "/")
            rows = try await app.elements().identifiers(withPrefix: "gotofolder.suggestion:")
            #expect(rows == ["gotofolder.suggestion:\(fx.path("Alpha/Inner"))"])

            // ↓ highlights, Enter goes to the highlighted row
            try await app.key("down")
            try await app.waitForHighlight(fx.path("Alpha/Inner"))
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
            try await app.waitForElement("suggestions") { $0.identifier == "gotofolder.suggestion:\(fx.path("Beta"))" }
            #expect(try await app.elements().identifiers(withPrefix: "gotofolder.suggestion:").contains("gotofolder.suggestion:\(fx.path(".hidden"))") == false)
            try await app.type(".h")
            try await app.waitForElement("the hidden folder, asked for with a dot") { $0.identifier == "gotofolder.suggestion:\(fx.path(".hidden"))" }
            try await app.key("delete"); try await app.key("delete")  // back to "<fx>/"
            try await app.type("Be")
            try await app.waitForElement("Beta") { $0.identifier == "gotofolder.suggestion:\(fx.path("Beta"))" && $0.frame.height > 0 }
            try await app.click(identifier: "gotofolder.suggestion:\(fx.path("Beta"))")
            try await app.waitUntil("a click on a row picks it") { $0.pane.path == fx.path("Beta") }
            try await Self.closed(app)
        }
    }

    // MARK: Q2.12 — Enter goes exactly where you typed

    @Test("Enter goes to what was typed, though the list for an earlier, shorter text is still on its way")
    func lateListNeverOverridesEnter() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        // every suggestion answer arrives 700 ms late, the way it does on a busy machine
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_SUGGEST_DELAY_MS": "700"]) { app in
            try await Self.open(app)
            try await app.type(fx.path("r"))  // "…/r": asked (after its 100 ms debounce); the answer is "reports", "resumes"
            try await Task.sleep(for: .milliseconds(250))
            try await app.type("ésumé.pdf")  // the rest, typed while that answer is still in flight
            try await app.key("return")
            try await app.waitUntil("Enter went to the typed file, not to a suggestion") { $0.pane.path == fx.path && $0.pane.selectedNames == ["résumé.pdf"] }
            try await Self.closed(app)
            // the late answer arrives now: it finds nobody to change
            try await Task.sleep(for: .milliseconds(1_000))
            let state = try await app.state()
            #expect(state.pane.path == fx.path && state.pane.selectedNames == ["résumé.pdf"], "\(state.pane.path) \(state.pane.selectedNames)")
        }
    }

    @Test("Enter goes to what was typed, never to a row of the list for an earlier, shorter text that is still showing")
    func staleListNeverOverridesEnter() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.open(app)
            try await app.type(fx.path("r"))
            try await app.waitForElement("the list for “…/r”") { $0.identifier == "gotofolder.suggestion:\(fx.path("reports"))" }
            // the rest is typed and Enter pressed at once: the list on screen is still the one for “…/r”
            try await app.type("ésumé.pdf")
            try await app.key("return")
            try await app.waitUntil("Enter went to the typed file, not to “reports”") { $0.pane.path == fx.path && $0.pane.selectedNames == ["résumé.pdf"] }
            try await Self.closed(app)
        }
    }

    @Test("↓ then Enter before the list arrives goes to the row ↓ lands on")
    func arrowThenEnterWaitsForTheList() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_SUGGEST_DELAY_MS": "600"]) { app in
            try await Self.open(app)
            try await app.type(fx.path("re"))
            try await app.key("down")  // the list for "…/re" is on its way: ↓ is remembered
            try await app.key("return")  // …and Enter follows it, once it lands
            try await app.waitUntil("Enter followed the arrow to the first suggestion") { $0.pane.path == fx.path("reports") }
        }
        // without ↓ the same fast Enter goes to the typed text — which is no folder here
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_SUGGEST_DELAY_MS": "600"]) { app in
            try await Self.open(app)
            try await app.type(fx.path("re"))
            try await app.key("return")
            try await app.waitForElement("the typed text is no folder") { $0.identifier == "gotofolder.error" }
            #expect(try await app.state().pane.path == fx.path)
        }
    }

    @Test("The sheet looks like a Mac sheet (screenshot)")
    func screenshot() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            try await Self.open(app)
            try await app.type(fx.path("Al"))
            try await app.waitForElement("suggestions") { $0.identifier == "gotofolder.suggestion:\(fx.path("Alphabet"))" }
            try await app.key("down")
            try await app.waitForHighlight(fx.path("Alpha"))
            try await app.screenshot("N1-go-to-folder")
        }
    }
}

extension SuperExplorerApp {
    /// Wait until the suggestion for `path` is the highlighted row of Go to Folder's list.
    func waitForHighlight(_ path: String, timeout: TimeInterval = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if N1_GoToFolderTests.isHighlighted(try await elements(), path) { return }
            try await Task.sleep(for: .milliseconds(60))
        }
        throw E2EError.timeout("the suggestion \(path) to be highlighted")
    }
}
