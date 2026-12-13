import E2EKit
import Foundation
import Testing

/// K1 — the command palette (⌘K; Hap's E17.1): type to find every command that can run now, the Favorites, the folders recently
/// visited and the open tabs (fuzzy, matched letters highlighted); ↑ / ↓ move, ↩ runs or goes, ⌘↩ opens a folder in a new tab,
/// Esc, ⌘K, ⌘W or a click on the window behind close it.
@Suite("K1 · The command palette")
struct K1_CommandPaletteTests {
    static let tree: [String: Fixture.Node] = ["Alpha": .folder, "Beta": .folder, "budget.csv": "a,b\n1,2\n", "notes.md": "# Notes\n"]

    // MARK: helpers

    static func open(_ app: SuperExplorerApp, _ query: String = "") async throws {
        try await app.waitUntil("the folder is listed") { $0.pane.loadState == "loaded" }
        try await app.key("cmd+k")
        try await app.waitUntil("the palette is open") { $0.feature("palette")["open"].bool == true }
        try await app.waitForElement("the palette's field") { $0.identifier == "palette.field" }
        if !query.isEmpty {
            try await app.type(query)
            try await app.waitUntil("the query is in") { $0.feature("palette")["query"].string == query }
        }
    }

    static func closed(_ app: SuperExplorerApp) async throws {
        try await app.waitUntil("the palette is closed") { $0.feature("palette")["open"].bool == false }
    }

    /// Empty the field (the Edit menu's Select All acts on it) and type `query`.
    static func retype(_ app: SuperExplorerApp, _ query: String) async throws {
        try await app.key("cmd+a")
        try await app.type(query)
        try await app.waitUntil("the query is \(query)") { $0.feature("palette")["query"].string == query }
    }

    static func sections(_ state: AppState) -> [String] { state.feature("palette")["sections"].array.compactMap { $0["kind"].string } }

    static func rows(_ state: AppState, _ section: String? = nil) -> [JSONValue] {
        state.feature("palette")["sections"].array.filter { section == nil || $0["kind"].string == section }.flatMap { $0["rows"].array }
    }

    static func ids(_ state: AppState, _ section: String? = nil) -> [String] { rows(state, section).compactMap { $0["id"].string } }

    static func row(_ state: AppState, _ id: String) -> JSONValue { rows(state).first { $0["id"].string == id } ?? .null }

    static func selected(_ state: AppState) -> String { state.feature("palette")["selected"].string ?? "" }

    /// Press ↓ until the row with this id is the selected one.
    static func arrow(_ app: SuperExplorerApp, to id: String) async throws {
        let all = ids(try await app.state())
        let target = try #require(all.firstIndex(of: id), "\(id) is listed (\(all))")
        let current = all.firstIndex(of: selected(try await app.state())) ?? 0
        for _ in current..<max(current, target) { try await app.key("down") }
        try await app.waitUntil("\(id) is selected") { selected($0) == id }
    }

    // MARK: commands

    @Test("⌘K opens it; typing finds commands with their shortcut and marked letters; ↩ runs one; the recent ones come first")
    func findAndRunACommand() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.waitUntil("listed") { $0.pane.loadState == "loaded" }
            let item = try await app.menu(["Go", "Command Palette…"], perform: false)
            #expect(item.found && item.enabled)
            #expect(try await app.state().menu("Go")?.item("Command Palette…")?.key == "cmd+k")

            try await Self.open(app)
            #expect(try await app.elements().text(identifier: "palette.empty") == "Type to search commands, folders and tabs")

            try await app.type("nf")
            try await app.waitUntil("New Folder is found") { Self.ids($0).contains("file.new-folder") }
            let newFolder = Self.row(try await app.state(), "file.new-folder")
            #expect(newFolder["title"].string == "New Folder")
            #expect(newFolder["shortcut"].string == "⇧⌘N")
            #expect(newFolder["marked"].string == "NF")
            #expect(newFolder["hint"].string == "File")
            try await app.waitForElement("its row") { $0.identifier == "palette.row:file.new-folder" }

            // a command that cannot run now is not listed: there is nothing to go back to
            try await Self.retype(app, "back")
            #expect(!Self.ids(try await app.state()).contains("go.back"))

            try await Self.retype(app, "qqqq")
            try await app.waitForText(identifier: "palette.empty", equals: "No results for “qqqq”")

            // found by its words, the first result is selected, ↩ runs it
            try await Self.retype(app, "icons")
            try await app.waitUntil("View as Icons is first") { Self.selected($0) == "view.as-icons" }
            // a click on the empty part of the list leaves the selection where it is (two results: the middle is empty)
            try await Self.retype(app, "view icons")
            #expect(Self.ids(try await app.state()).count == 2)
            try await app.click(identifier: "palette.list")
            let kept = Self.selected(try await app.state())
            #expect(kept == "view.as-icons")
            #expect(Self.row(try await app.state(), "view.as-icons")["title"].string == "View as Icons")
            try await app.key("return")
            try await Self.closed(app)
            try await app.waitUntil("the icon view shows") { $0.pane.viewMode == "icon" }

            // the commands run from the palette come first when nothing is typed
            try await Self.open(app)
            try await app.waitUntil("recent commands") { Self.sections($0).first == "recentCommands" }
            #expect(Self.ids(try await app.state(), "recentCommands") == ["view.as-icons"])
            try await app.key("return")
            try await Self.closed(app)

            // a command of another feature, with its shortcut, only while it can run
            try await app.click(identifier: "entry:\(fx.path("notes.md"))")
            try await app.waitUntil("notes.md is selected") { $0.pane.selectedNames == ["notes.md"] }
            try await Self.open(app, "get info")
            #expect(Self.row(try await app.state(), "file.get-info")["shortcut"].string == "⌘I")

            // a click on a row runs it, also when what it runs is a sheet of its own
            try await Self.retype(app, "go to folder")
            try await app.click(identifier: "palette.row:go.to-folder")
            try await Self.closed(app)
            try await app.waitUntil("Go to Folder is open") { $0.feature("navigation")["goToFolderOpen"].bool == true }
        }
    }

    @Test("A standard menu line runs on the window: Select All from the palette selects the files")
    func selectAllActsOnTheWindow() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.click(identifier: "entry:\(fx.path("Beta"))")
            try await app.waitUntil("Beta is selected") { $0.pane.selectedNames == ["Beta"] }
            try await Self.open(app, "select all")
            try await app.waitUntil("Select All is selected") { Self.selected($0) == "menu.selectAll:" }
            #expect(Self.row(try await app.state(), "menu.selectAll:")["shortcut"].string == "⌘A")
            try await app.key("return")
            try await Self.closed(app)
            try await app.waitUntil("every file is selected") { $0.pane.selection.count == 4 }

            // the globe key shortcut reads as such, not as a bare letter
            try await Self.open(app, "full screen")
            #expect(Self.row(try await app.state(), "menu.toggleFullScreen:")["shortcut"].string != "F")
            try await app.key("escape")
            try await Self.closed(app)

            // a command that needs the keyboard back gets it: New Folder starts naming the folder, and typing names it
            try await Self.open(app, "new folder")
            try await app.waitUntil("New Folder is selected") { Self.selected($0) == "file.new-folder" }
            try await app.key("return")
            try await Self.closed(app)
            try await app.waitUntil("naming") { $0.feature("fileops")["rename"]["path"].string != nil }
            try await app.type("Gamma")
            try await app.key("return")
            try await app.waitUntil("the folder is named") { $0.pane.visibleNames.contains("Gamma") }
        }
    }

    @Test("What only the right-click menu or a column header offers is found too: sorting, Open in New Tab")
    func commandsWithoutAMenuLine() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // nothing selected: nothing to open
            try await Self.open(app, "open in new tab")
            #expect(!Self.ids(try await app.state()).contains("file.open-in-new-tab"))

            try await Self.retype(app, "sort by size")
            try await app.waitUntil("Sort by Size") { Self.selected($0) == "list.sort.size" }
            try await app.key("return")
            try await Self.closed(app)
            try await app.waitUntil("sorted by size") { $0.pane.sortKey == "size" }

            try await app.click(identifier: "entry:\(fx.path("Beta"))")
            try await app.waitUntil("Beta is selected") { $0.pane.selectedNames == ["Beta"] }
            try await Self.open(app, "open in new tab")
            try await app.waitUntil("Open in New Tab") { Self.selected($0) == "file.open-in-new-tab" }
            try await app.key("return")
            try await Self.closed(app)
            try await app.waitUntil("Beta in a new tab") { $0.tabCount == 2 }
        }
    }

    @Test("↑ / ↓ move and go round; nothing reaches the window behind; Esc, ⌘K, ⌘W and a click outside close it")
    func keysAndClosing() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            try await app.click(identifier: "entry:\(fx.path("Beta"))")
            try await app.waitUntil("Beta is selected") { $0.pane.selectedNames == ["Beta"] }

            try await Self.open(app, "new")
            // a sheet blocks ⌘Q unless it says otherwise (the driver cannot send Quit itself)
            #expect(try await app.state().feature("palette")["blocksQuit"].bool == false)
            let ids = Self.ids(try await app.state())
            try #require(ids.count > 2)
            try await app.waitUntil("the first is selected") { Self.selected($0) == ids[0] }
            try await app.key("down")
            try await app.waitUntil("down") { Self.selected($0) == ids[1] }
            try await app.key("up")
            try await app.key("up")
            try await app.waitUntil("up from the first goes to the last") { Self.selected($0) == ids[ids.count - 1] }
            try await app.key("down")
            try await app.waitUntil("and back") { Self.selected($0) == ids[0] }

            // ⌘T is not the palette's: the window behind a sheet takes no command
            try await app.key("cmd+t")
            let during = try await app.state()
            #expect(during.tabCount == 1)
            #expect(during.pane.selectedNames == ["Beta"])
            #expect(during.feature("palette")["open"].bool == true)

            try await app.key("escape")
            try await Self.closed(app)

            try await Self.open(app)
            try await app.key("cmd+k")
            try await Self.closed(app)

            try await Self.open(app, "tab")
            try await app.key("cmd+w")
            try await Self.closed(app)
            #expect(try await app.state().tabCount == 1)

            // a click on the window behind closes it, and does nothing else
            try await Self.open(app)
            try await app.click(identifier: "sidebar:\(home.path("Documents"))")
            try await Self.closed(app)
            let after = try await app.state()
            #expect(after.pane.path == fx.path)
            #expect(after.pane.selectedNames == ["Beta"])

            // the list has the keyboard again
            try await app.key("down")
            try await app.waitUntil("↓ walks the files") { $0.pane.selectedNames == ["budget.csv"] }
        }
    }

    // MARK: folders and tabs

    @Test("Goes to a Favorite and to a recent folder; ⌘↩ opens a folder in a new tab; the open tabs are listed")
    func foldersAndTabs() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome(["Documents/report.txt": "r"])
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            let documents = home.path("Documents"), downloads = home.path("Downloads")

            try await Self.open(app, "docs")
            try await app.waitUntil("Documents is offered") { Self.ids($0, "folders").contains(documents) }
            let favorite = Self.row(try await app.state(), documents)
            #expect(favorite["title"].string == "Documents")
            #expect(favorite["hint"].string == "~/Documents")
            #expect(favorite["tag"].string == "favorite")
            #expect(favorite["marked"].string == "Docs")
            try await Self.arrow(app, to: documents)
            try await app.waitForText(identifier: "palette.footer", equals: "↑↓ Move     ↩ Go     ⌘↩ Open in new tab     esc Close")
            try await app.key("return")
            try await Self.closed(app)
            try await app.waitUntil("in Documents") { $0.pane.path == documents }

            // where you came from is the first recent folder; where you are is not offered
            try await Self.open(app)
            try await app.waitUntil("recent folders") { Self.sections($0).contains("recentFolders") }
            #expect(Self.ids(try await app.state(), "recentFolders") == [fx.path])
            #expect(Self.row(try await app.state(), fx.path)["tag"].string == "recent")
            try await app.key("return")
            try await app.waitUntil("back") { $0.pane.path == fx.path }

            try await Self.open(app, "downloads")
            try await app.waitUntil("Downloads is offered") { Self.ids($0, "folders").contains(downloads) }
            try await Self.arrow(app, to: downloads)
            try await app.key("cmd+return")
            try await Self.closed(app)
            try await app.waitUntil("a new tab on Downloads") {
                $0.tabCount == 2 && $0.pane.path == downloads && $0.windows.first?.tabs.first?.activePane?.path == fx.path
            }

            // from the second tab the first is found by its folder's name, and picking it shows it
            try await Self.open(app, fx.name)
            try await app.waitUntil("the other tab is listed") { !Self.ids($0, "tabs").isEmpty }
            let tab = try #require(Self.rows(try await app.state(), "tabs").first)
            #expect(tab["title"].string == fx.name)
            #expect(tab["tag"].string == "tab")
            try await Self.arrow(app, to: try #require(tab["id"].string))
            try await app.key("return")
            try await Self.closed(app)
            try await app.waitUntil("the first tab shows") { $0.windows.first?.activeTab?.index == 0 && $0.pane.path == fx.path }
        }
    }

    @Test("Recent commands and folders survive a relaunch; a renamed folder follows, a deleted one is not offered")
    func recentsAreKept() async throws {
        let fx = try Fixture.make(["Alpha": .folder, "Ghost": .folder, "Zed": .folder])
        let home = try Fixture.makeHome()
        let userData = try Fixture.make([:], prefix: "se-ud")
        defer { fx.delete(); home.delete(); userData.delete() }
        let file = userData.path("settings/palette.json")
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData.path) { app in
            try await app.waitUntil("listed") { $0.pane.loadState == "loaded" }
            for name in ["Alpha", "Ghost"] {
                try await app.doubleClick(identifier: "entry:\(fx.path(name))")
                try await app.waitUntil("in \(name)") { $0.pane.path == fx.path(name) }
                try await app.key("cmd+up")
                try await app.waitUntil("out again") { $0.pane.path == fx.path && $0.pane.selectedNames == [name] }
            }
            try await Self.open(app, "icons")
            try await app.key("return")
            try await app.waitUntil("icons") { $0.pane.viewMode == "icon" }

            // rename a visited folder in the app: what is remembered follows
            try await app.click(identifier: "entry:\(fx.path("Alpha"))")
            try await app.key("return")
            try await app.waitUntil("renaming") { $0.feature("fileops")["rename"]["path"].string == fx.path("Alpha") }
            // ⌘K is not taken while a name is being typed
            try await app.key("cmd+k")
            #expect(try await app.state().feature("palette")["open"].bool == false)
            try await app.type("Gamma")
            try await app.key("return")
            try await app.waitUntil("the recent folder follows the rename") {
                $0.feature("palette")["recentFolders"].strings.contains(fx.path("Gamma"))
                    && !$0.feature("palette")["recentFolders"].strings.contains(fx.path("Alpha"))
            }
        }
        #expect(FileManager.default.fileExists(atPath: file))
        try fx.remove("Ghost")
        try? FileManager.default.removeItem(atPath: userData.path("settings/session.json"))

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData.path) { app in
            try await Self.open(app)
            try await app.waitUntil("what was used before, without what is gone") {
                Self.ids($0, "recentCommands") == ["view.as-icons"] && Self.ids($0, "recentFolders") == [fx.path("Gamma")]
            }
            #expect(!(try String(contentsOfFile: file, encoding: .utf8)).contains("Ghost"))
        }
    }

    // MARK: how it looks

    @Test("Commands, folders and tabs together, light and dark", arguments: [Appearance.light, .dark])
    func looks(_ appearance: Appearance) async throws {
        let home = try Fixture.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Documents"), home: home.path, appearance: appearance) { app in
            try await Self.open(app, "do")
            try await app.waitUntil("all three sections") { Self.sections($0) == ["commands", "folders", "tabs"] }
            // the capture of the sheet's window holds the window behind it too (`screenshot` draws the sheet a second time)
            try await app.sheetScreenshot(appearance == .light ? "K1-command-palette" : "K1-command-palette-dark")
        }
    }
}
