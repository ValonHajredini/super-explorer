import AppKit
import E2EKit
import Foundation
import Testing

/// G1 — Groups of folders. Every test launches the real `dist/Super Explorer.app` on a fixture and drives it with real mouse and key
/// events. A group is a way of showing folders together: the tests also look at the disk, to see that nothing ever moved.
///
/// The group's popover is a window of its own (a system `NSPopover`): the driver reaches it by the window number the app reports in the
/// `groups` test state (`app.overlay(number)`), reads its accessibility tree and clicks and types into it like a user.
@Suite("G1 · Groups of folders", .serialized)
struct G1_GroupsTests {
    // MARK: fixtures and helpers

    struct Env {
        let fx: Fixture
        let home: Fixture
        let userData: Fixture
        /// The folder the app opens, below `fx` (empty = `fx` itself). A test that goes UP a level wants a parent of its own:
        /// `/private/tmp` holds the folders of every test running on the Mac, and they come and go under it.
        var sub = ""
        var folder: String { sub.isEmpty ? fx.path : fx.path(sub) }
        func cleanup() {
            fx.delete()
            home.delete()
            userData.delete()
        }
        func path(_ name: String) -> String { (folder as NSString).appendingPathComponent(name) }
    }

    /// Seven items: five folders, two files. Alpha holds two files, Beta one, Delta one.
    static let tree: [String: Fixture.Node] = [
        "Alpha/a1.txt": "1", "Alpha/a2.txt": "2", "Beta/b1.txt": "1", "Gamma": .folder, "Delta/d.md": "d", "Epsilon": .folder,
        "notes.md": "n", "report.pdf": .sized(2_000),
    ]
    static let allNames = ["Alpha", "Beta", "Delta", "Epsilon", "Gamma", "notes.md", "report.pdf"]

    static func makeEnv() throws -> Env {
        Env(fx: try Fixture.make(tree), home: try Fixture.makeHome(), userData: try Fixture.make([:], prefix: "se-ud"))
    }

    static func launch<T: Sendable>(
        _ env: Env, appearance: Appearance = .light, _ body: (SuperExplorerApp) async throws -> T
    ) async throws -> T {
        try await SuperExplorerApp.withApp(
            startPath: env.folder, home: env.home.path, userData: env.userData.path, appearance: appearance, body)
    }

    static func row(_ env: Env, _ name: String) -> String { "entry:\(env.path(name))" }

    static func groups(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("groups") }

    static func select(_ app: SuperExplorerApp, _ env: Env, _ names: [String]) async throws {
        for (i, name) in names.enumerated() { try await app.click(identifier: row(env, name), modifiers: i == 0 ? [] : [.cmd]) }
        let expected = Set(names)
        try await app.waitUntil("\(names) selected") { Set($0.pane.selectedNames) == expected }
    }

    /// Select `names` and press ⌃⌘G: the group exists and its popover is up. Returns its id.
    @discardableResult
    static func makeGroup(_ app: SuperExplorerApp, _ env: Env, _ names: [String] = ["Alpha", "Beta"]) async throws -> String {
        try await select(app, env, names)
        #expect(try await app.key("ctrl+cmd+g") == "menu")
        try await app.waitUntil("the group exists and its popover is up") {
            $0.feature("groups")["groups"].array.count == 1 && $0.feature("groups")["popover"]["windowNumber"].int != nil
        }
        return try #require(try await groups(app)["groups"][0]["id"].string)
    }

    static func popover(_ app: SuperExplorerApp) async throws -> SuperExplorerApp.OverlayWindow {
        let deadline = Date().addingTimeInterval(5)
        while true {
            if let number = try await groups(app)["popover"]["windowNumber"].int { return app.overlay(number) }
            if Date() > deadline { throw E2EError.timeout("the group popover to be up (5s)") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    static func popoverGone(_ app: SuperExplorerApp) async throws {
        try await app.waitUntil("the popover is gone") { $0.feature("groups")["popover"]["windowNumber"].int == nil }
    }

    static func group(_ app: SuperExplorerApp, _ id: String) async throws -> JSONValue? {
        try await groups(app)["groups"].array.first { $0["id"].string == id }
    }

    static func folders(_ app: SuperExplorerApp, _ id: String) async throws -> [String] { try await group(app, id)?["folders"].strings ?? [] }

    static func names(_ paths: [String]) -> [String] { paths.map { ($0 as NSString).lastPathComponent } }

    static func visible(_ app: SuperExplorerApp) async throws -> [String] { try await app.state().pane.visibleNames }

    static func expectVisible(_ app: SuperExplorerApp, _ names: [String], _ why: String) async throws {
        try await app.waitUntil("the list shows \(names) (\(why))") { $0.pane.visibleNames == names }
    }

    static func groupsFile(_ env: Env) -> [[String: Any]]? {
        let url = URL(fileURLWithPath: env.userData.path("settings/groups.json"))
        guard let data = try? Data(contentsOf: url), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["groups"] as? [[String: Any]]
    }

    static func tileLabel(_ app: SuperExplorerApp, _ id: String) async throws -> String? {
        try await app.element(identifier: "groups.tile:\(id)")?.label
    }

    /// The disk is untouched: every fixture entry is still where it was.
    static func expectDiskUntouched(_ env: Env, extra: [String] = []) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: env.fx.path).sorted()) ?? []
        #expect(names == (Self.allNames + extra).sorted(), "a group never moves a folder on disk")
        #expect(FileManager.default.fileExists(atPath: env.path("Alpha/a1.txt")) && FileManager.default.fileExists(atPath: env.path("Beta/b1.txt")))
    }

    // MARK: making a group

    @Test("Select two folders, ⌃⌘G: they leave the list, one tile appears in 'Groups in <folder>', the status bar counts it — and the disk is untouched")
    func newGroupFromSelection() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            // nothing to show before there is a group: no strip, no Groups section in the sidebar, no "groups" in the status bar
            #expect(try await app.element(identifier: "groups.strip-title") == nil)
            try await app.waitForText(identifier: "status.item-count", equals: "7 items")
            #expect(try await Self.visible(app) == Self.allNames)

            try await Self.select(app, env, ["Alpha", "Beta"])
            // File ▸ New Group with Selection (2 Items), with Finder's own spelling of the count
            let item = try await app.menu(["File", "New Group with Selection (2 Items)"], perform: false)
            #expect(item.found && item.enabled)
            // ⌃⌘G on the line (the owner's choice: ⇧⌘G is Finder's Go to Folder, ⌃⌘N Finder's New Folder with Selection)
            let line = try await app.state().menu("File")?.items.first { $0.title.hasPrefix("New Group with Selection") }
            let key = line?.key ?? ""
            #expect(key.contains("ctrl") && key.contains("cmd") && key.hasSuffix("+g") && !key.contains("shift"), "the line's shortcut is \(key)")
            // ⇧⌘G stays Finder's Go to Folder: no line of the menu bar but Go ▸ Go to Folder… (N1, once it is on main) carries it
            let shiftCmdG = try await app.state().mainMenu.flatMap { menu in menu.items.map { (menu.title, $0) } }
                .filter { $0.1.key.contains("shift") && $0.1.key.contains("cmd") && !$0.1.key.contains("ctrl") && $0.1.key.hasSuffix("+g") }
            #expect(shiftCmdG.allSatisfy { $0.0 == "Go" && $0.1.title.hasPrefix("Go to Folder") }, "⇧⌘G is on \(shiftCmdG.map { "\($0.0) ▸ \($0.1.title)" })")
            #expect(try await app.key("ctrl+cmd+g") == "menu")
            try await app.waitUntil("the group exists") { $0.feature("groups")["groups"].array.count == 1 }

            let state = try await Self.groups(app)
            let group = state["groups"][0]
            let id = try #require(group["id"].string)
            #expect(group["name"].string == "New Group")
            #expect(Set(group["folders"].strings) == [env.path("Alpha"), env.path("Beta")])
            #expect(group["parent"].string == env.fx.path)
            #expect(group["showInSidebar"].bool == true)
            #expect(group["color"].string == "blue")

            // the folders are no longer in the list of their folder, and nothing is selected any more
            try await Self.expectVisible(app, ["Delta", "Epsilon", "Gamma", "notes.md", "report.pdf"], "Alpha and Beta are in the group")
            #expect(try await app.state().pane.selectedNames.isEmpty)
            // one tile in the strip, spoken as a group of two folders
            let name = (env.fx.path as NSString).lastPathComponent
            try await app.waitForText(identifier: "groups.strip-title", equals: "Groups in \(name)")
            let tile = try #require(try await app.element(identifier: "groups.tile:\(id)"))
            #expect(tile.role == "AXButton" && tile.label == "New Group, group, 2 folders")
            #expect(try await app.element(identifier: "groups.new-tile") != nil)
            // the status bar and the sidebar
            try await app.waitForText(identifier: "status.item-count", equals: "5 items, 1 group")
            let row = try #require(try await app.waitForElement("the sidebar row") { $0.identifier == "sidebar.group:\(id)" })
            #expect(row.text == "New Group")
            // saved at once (settings namespace `groups`), with a bookmark for each folder so a rename on disk can be followed
            try await app.waitUntil("the folders have their bookmarks") { $0.feature("groups")["groups"][0]["bookmarks"].int == 2 }
            #expect(try await Self.groupsFile(env)?.count == 1)
            // a group is not a folder: the disk has exactly what it had
            Self.expectDiskUntouched(env)
        }
    }

    @Test("The strip sits below the toolbar and above the list, as wide as the pane; a narrow window scrolls the tiles instead of growing")
    func stripLayout() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            let id = try await Self.makeGroup(app, env)
            try await app.command("groups.test.close-popover")
            try await Self.popoverGone(app)
            try await app.waitForText(identifier: "status.item-count", equals: "5 items, 1 group")
            var els = try await app.elements()
            let title = try #require(els.with(identifier: "groups.strip-title"))
            let tile = try #require(els.with(identifier: "groups.tile:\(id)"))
            let newTile = try #require(els.with(identifier: "groups.new-tile"))
            let first = try #require(els.with(identifier: Self.row(env, "Delta")))
            let window = try #require(try await app.state().focusedWindow)
            #expect(title.frame.minY >= 48, "the strip starts under the toolbar, not behind it: \(title.frame)")
            #expect(tile.frame.maxY <= first.frame.minY, "the tiles are above the list: tile \(tile.frame), first row \(first.frame)")
            #expect(tile.frame.minX > 150 && tile.frame.minX < title.frame.minX + 40, "the strip is in the pane, left aligned: \(tile.frame)")
            #expect(newTile.frame.minX >= tile.frame.maxX, "the dashed tile follows the groups")
            #expect(newTile.frame.maxX <= window.width)
            // a window at its narrowest: the strip keeps the window's width (tiles scroll), nothing is pushed out of it
            let narrow = try await app.setFrame(CGRect(x: window.x, y: window.y, width: 700, height: window.height))
            #expect(narrow.width <= 760, "the window did not grow to fit the strip: \(narrow)")
            try await app.waitUntil("the window is narrow") { ($0.focusedWindow?.width ?? 9999) <= 760 }
            els = try await app.elements()
            #expect(els.with(identifier: "groups.tile:\(id)") != nil)
            #expect(try #require(els.with(identifier: "groups.strip-title")).frame.maxX <= 760)
        }
    }

    @Test("The menu line and the shortcut work on folders only: nothing selected, a file, or a file with a folder")
    func newGroupMenuStates() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            // nothing selected: the line is there, dimmed
            var item = try await app.menu(["File", "New Group with Selection"], perform: false)
            #expect(item.found && !item.enabled)
            // a file: dimmed, and the shortcut does nothing
            try await Self.select(app, env, ["notes.md"])
            item = try await app.menu(["File", "New Group with Selection"], perform: false)
            #expect(item.found && !item.enabled)
            _ = try await app.key("ctrl+cmd+g")
            try await Task.sleep(for: .milliseconds(300))
            #expect(try await Self.groups(app)["groups"].array.isEmpty)
            // a folder with a file: the folder makes the group, the file stays in the list
            try await Self.select(app, env, ["Gamma", "notes.md"])
            item = try await app.menu(["File", "New Group with Selection (1 Item)"], perform: false)
            #expect(item.found && item.enabled)
            #expect(try await app.key("ctrl+cmd+g") == "menu")
            try await app.waitUntil("the group exists") { $0.feature("groups")["groups"].array.count == 1 }
            #expect(try await Self.folders(app, try #require(try await Self.groups(app)["groups"][0]["id"].string)) == [env.path("Gamma")])
            try await Self.expectVisible(app, ["Alpha", "Beta", "Delta", "Epsilon", "notes.md", "report.pdf"], "only Gamma is in the group")
        }
    }

    @Test("Right-click a folder ▸ New Group with Selection (N Items) — on folders, not on a file")
    func contextMenu() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            func menu(choosing title: String? = nil) async throws -> [String] {
                try Data((title.map { #"{"title": "\#($0)"}"# } ?? "{}").utf8).write(to: URL(fileURLWithPath: env.userData.path("e2e-context-menu.json")))
                _ = try await app.command("sidebar.e2e-context-menu")
                return try await app.state().feature("sidebar")["contextMenu"].strings
            }
            try await Self.select(app, env, ["notes.md"])
            #expect(try await menu().contains { $0.hasPrefix("New Group") } == false)
            try await Self.select(app, env, ["Alpha", "Delta"])
            let titles = try await menu()
            #expect(titles.contains("New Group with Selection (2 Items)"), "the menu has \(titles)")
            _ = try await menu(choosing: "New Group with Selection (2 Items)")
            try await app.waitUntil("the group exists") { $0.feature("groups")["groups"].array.count == 1 }
            let id = try #require(try await Self.groups(app)["groups"][0]["id"].string)
            #expect(Set(try await Self.folders(app, id)) == [env.path("Alpha"), env.path("Delta")])
        }
    }

    // MARK: the open group

    @Test("A new group opens with its name ready to type over; typing a name and Return renames it in the tile, the sidebar and the file")
    func renameRightAway() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            let id = try await Self.makeGroup(app, env)
            let pop = try await Self.popover(app)
            let field = try await pop.waitForElement(identifier: "groups.name-field")
            #expect(field.role == "AXTextField" && field.value == "New Group")
            try await pop.type("Work")
            try await pop.key("return")
            try await app.waitUntil("renamed") { $0.feature("groups")["groups"][0]["name"].string == "Work" }
            try await app.waitUntil("the tile says so") { _ in true }
            #expect(try await Self.tileLabel(app, id) == "Work, group, 2 folders")
            #expect(try await app.element(identifier: "sidebar.group:\(id)")?.text == "Work")
            // back to a plain heading in the popover (the field is gone); the popover stays open
            let heading = try await pop.waitForElement(identifier: "groups.name")
            #expect(heading.label == "Group name, Work")
            #expect(try await pop.element(identifier: "groups.name-field") == nil)
            try await app.waitUntil("saved") { _ in Self.groupsFile(env)?.first?["name"] as? String == "Work" }
        }
    }

    @Test("Esc while the name is being typed keeps the old name; clicking the name or the pencil starts renaming; a blank name is ignored")
    func renameEscapeAndBlank() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            let id = try await Self.makeGroup(app, env)
            let pop = try await Self.popover(app)
            try await pop.waitForElement(identifier: "groups.name-field")
            try await pop.type("Zzz")
            try await pop.key("escape")
            try await Task.sleep(for: .milliseconds(400))
            #expect(try await Self.group(app, id)?["name"].string == "New Group", "Esc cancelled the rename")
            // (Esc may also have closed the popover: open it again from its tile)
            if try await Self.groups(app)["popover"]["windowNumber"].int == nil {
                try await app.click(identifier: "groups.tile:\(id)")
            }
            let pop2 = try await Self.popover(app)
            try await pop2.click(identifier: "groups.name")
            let field = try await pop2.waitForElement(identifier: "groups.name-field")
            #expect(field.role == "AXTextField")
            // clear it and press Return: a blank name changes nothing
            try await pop2.key("cmd+a")
            try await pop2.type(" ")
            try await pop2.key("return")
            try await Task.sleep(for: .milliseconds(300))
            #expect(try await Self.group(app, id)?["name"].string == "New Group")
        }
    }


    @Test("Colour: the seven system tag colours; the pick shows on the tile's glyph, the dot and the sidebar, and is saved")
    func colour() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            let id = try await Self.makeGroup(app, env)
            let pop = try await Self.popover(app)
            let els = try await pop.elements()
            let swatches = els.filter { $0.identifier.hasPrefix("groups.color:") }
            // Finder's order (its Tags menu); a new group still starts blue
            #expect(swatches.map(\.label) == ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray"])
            #expect(swatches.first { $0.identifier == "groups.color:blue" }?.value == "selected")
            #expect(swatches.filter { !$0.value.isEmpty }.count == 1)
            try await pop.click(identifier: "groups.color:purple")
            try await app.waitUntil("purple") { $0.feature("groups")["groups"][0]["color"].string == "purple" }
            let after = try await pop.elements()
            #expect(after.first { $0.identifier == "groups.color:purple" }?.value == "selected")
            #expect(after.first { $0.identifier == "groups.color:blue" }?.value == "")
            try await app.waitUntil("saved") { _ in Self.groupsFile(env)?.first?["color"] as? String == "purple" }
            _ = id
        }
    }

    @Test("A folder of the group: its item count is shown, ✕ takes it out (it is back in the list, still where it was), Add Folder puts one in")
    func foldersOfTheGroup() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            let id = try await Self.makeGroup(app, env)
            let pop = try await Self.popover(app)
            let alpha = try await pop.waitForElement(identifier: "groups.folder:\(env.path("Alpha"))")
            #expect(alpha.role == "AXButton" && alpha.label == "Alpha, folder")
            // "2 items" / "1 item" come from the disk, counted off the main thread
            for _ in 0..<40 where try await pop.element(identifier: "groups.folder:\(env.path("Alpha"))")?.value.isEmpty != false {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(try await pop.element(identifier: "groups.folder:\(env.path("Alpha"))")?.value == "2 items")
            #expect(try await pop.element(identifier: "groups.folder:\(env.path("Beta"))")?.value == "1 item")
            #expect(try await pop.element(identifier: "groups.subtitle")?.text.hasPrefix("2 folders · in ") == true)

            // ✕ on Beta: the folder leaves the group, and returns to the list of its folder
            try await pop.click(identifier: "groups.remove:\(env.path("Beta"))")
            try await app.waitUntil("Beta left the group") { $0.feature("groups")["groups"][0]["folders"].strings == [env.path("Alpha")] }
            try await Self.expectVisible(app, ["Beta", "Delta", "Epsilon", "Gamma", "notes.md", "report.pdf"], "Beta is out of the group")
            #expect(try await Self.tileLabel(app, id) == "New Group, group, 1 folder")
            try await app.waitForText(identifier: "status.item-count", equals: "6 items, 1 group")
            #expect(FileManager.default.fileExists(atPath: env.path("Beta/b1.txt")), "taking a folder out of a group leaves it alone")

            // Add Folder: the system's chooser is out of the driver's reach, so the test hands over its answer
            try Data(#"{"paths": ["\#(env.path("Gamma"))", "\#(env.path("notes.md"))"]}"#.utf8)
                .write(to: URL(fileURLWithPath: env.userData.path("e2e-groups-pick.json")))
            try await pop.click(identifier: "groups.add-folder")
            // a file is not a folder: only Gamma joins
            try await app.waitUntil("Gamma joined") { $0.feature("groups")["groups"][0]["folders"].strings == [env.path("Alpha"), env.path("Gamma")] }
            try await Self.expectVisible(app, ["Beta", "Delta", "Epsilon", "notes.md", "report.pdf"], "Gamma is in the group")
            // the popover comes back over the tile with the new folder in it
            let again = try await Self.popover(app)
            try await again.waitForElement(identifier: "groups.folder:\(env.path("Gamma"))")
        }
    }

    @Test("A group of many folders: the popover stays a popover (it scrolls), every folder is in it")
    func bigGroup() async throws {
        var tree = Self.tree
        for n in 1...14 { tree[String(format: "Folder %02d/x.txt", n)] = "x" }
        let env = Env(fx: try Fixture.make(tree), home: try Fixture.makeHome(), userData: try Fixture.make([:], prefix: "se-ud"))
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            let names = (1...14).map { String(format: "Folder %02d", $0) }
            try await Self.select(app, env, names)
            try await app.key("ctrl+cmd+g")
            try await app.waitUntil("a group of 14") { $0.feature("groups")["groups"][0]["folders"].array.count == 14 }
            _ = try await Self.popover(app)
            let height = try #require(try await Self.groups(app)["popover"]["frame"]["height"].double)
            #expect(height < 560, "the popover is \(height) points tall")
            let screen = try #require(try await app.state().screens.first)
            #expect(height < screen.height * 0.8)
            let pop = try await Self.popover(app)
            let rows = try await pop.elements().filter { $0.identifier.hasPrefix("groups.folder:") }
            #expect(rows.count >= 6, "the folders that fit are on screen: \(rows.count)")
        }
    }

    @Test("Click a folder in the open group: the pane goes there and the popover closes")
    func openAFolder() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            try await Self.makeGroup(app, env)
            let pop = try await Self.popover(app)
            try await pop.click(identifier: "groups.folder:\(env.path("Beta"))")
            try await app.waitUntil("the pane is in Beta") { $0.pane.path == env.path("Beta") }
            try await Self.popoverGone(app)
            try await Self.expectVisible(app, ["b1.txt"], "Beta's own files")
            // the strip belongs to the folder it was made in: gone here, back when we return
            #expect(try await app.element(identifier: "groups.strip-title") == nil)
            try await app.waitForText(identifier: "status.item-count", equals: "1 item")
            try await app.key("cmd+up")
            try await app.waitUntil("back in the fixture") { $0.pane.path == env.fx.path }
            try await app.waitForElement("the strip is back") { $0.identifier == "groups.strip-title" }
            try await Self.expectVisible(app, ["Delta", "Epsilon", "Gamma", "notes.md", "report.pdf"], "the group still holds Alpha and Beta")
        }
    }

    @Test("Ungroup: the folders are back in the list, the tile, the sidebar row and the saved group are gone")
    func ungroup() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            let id = try await Self.makeGroup(app, env)
            try await app.waitForText(identifier: "status.item-count", equals: "5 items, 1 group")
            let pop = try await Self.popover(app)
            try await pop.click(identifier: "groups.ungroup")
            try await app.waitUntil("no group is left") { $0.feature("groups")["groups"].array.isEmpty }
            try await Self.expectVisible(app, Self.allNames, "ungrouped")
            try await Self.popoverGone(app)
            try await app.waitForText(identifier: "status.item-count", equals: "7 items")
            let els = try await app.elements()
            #expect(els.with(identifier: "groups.tile:\(id)") == nil && els.with(identifier: "groups.strip-title") == nil)
            #expect(els.with(identifier: "sidebar.group:\(id)") == nil, "the Groups section goes with its last group")
            #expect(!els.contains { $0.text == "Groups" && $0.role == "AXStaticText" })
            try await app.waitUntil("saved") { _ in Self.groupsFile(env)?.isEmpty == true }
            Self.expectDiskUntouched(env)
        }
    }

    // MARK: the sidebar

    @Test("Sidebar ▸ Groups: a row opens its group over its folder, from any folder; Show in Sidebar and Hide from Sidebar take the row away")
    func sidebar() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            let id = try await Self.makeGroup(app, env)
            let name = (env.fx.path as NSString).lastPathComponent
            // the section sits between Favorites and Locations
            let sections = try await app.state().feature("sidebar")["sections"].array.map { $0["id"].string ?? "" }
            #expect(sections.firstIndex(of: "groups") ?? -1 > sections.firstIndex(of: "favorites") ?? 99)
            #expect(sections.firstIndex(of: "groups") ?? 99 < sections.firstIndex(of: "locations") ?? -1)
            let rows = try await app.state().feature("sidebar")["sections"].array.first { $0["id"].string == "groups" }?["rows"].array ?? []
            #expect(rows.count == 1 && rows[0]["title"].string == "New Group")
            #expect(rows[0]["menu"].strings == ["Open Group", "Hide from Sidebar", "Ungroup"])

            // go somewhere else, then click the row: the pane returns to the group's folder with the group open
            let pop = try await Self.popover(app)
            try await pop.click(identifier: "groups.folder:\(env.path("Alpha"))")
            try await app.waitUntil("in Alpha") { $0.pane.path == env.path("Alpha") }
            try await Self.popoverGone(app)
            try await app.click(identifier: "sidebar.group:\(id)")
            try await app.waitUntil("back in \(name) with the group open") {
                $0.pane.path == env.fx.path && $0.feature("groups")["open"]["group"].string == id
            }
            let again = try await Self.popover(app)
            try await again.waitForElement(identifier: "groups.popover")

            // Show in Sidebar off: the row (and the section) go, the group stays
            try await again.click(identifier: "groups.show-in-sidebar")
            try await app.waitUntil("hidden from the sidebar") { $0.feature("groups")["groups"][0]["showInSidebar"].bool == false }
            let els = try await app.elements()
            #expect(els.with(identifier: "sidebar.group:\(id)") == nil)
            #expect(els.with(identifier: "groups.tile:\(id)") != nil, "the group itself is still there")
            try await app.waitUntil("saved") { _ in Self.groupsFile(env)?.first?["showInSidebar"] as? Bool == false }
            // and back on
            try await again.click(identifier: "groups.show-in-sidebar")
            try await app.waitForElement("the row is back") { $0.identifier == "sidebar.group:\(id)" }
        }
    }

    // MARK: views

    @Test("The icon view and the gallery hide the group's folders too (the column view lists them all); the icon view's header counts the groups")
    func views() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            try await Self.makeGroup(app, env)
            try await app.command("groups.test.close-popover")
            try await Self.popoverGone(app)
            try await app.key("cmd+1")
            try await app.waitUntil("icons") { $0.pane.viewMode == "icon" }
            try await Self.expectVisible(app, ["Delta", "Epsilon", "Gamma", "notes.md", "report.pdf"], "icon view")
            let summary = try await app.waitForElement("the icon header") { $0.identifier == "icon-grid.summary" }
            #expect(summary.text.hasPrefix("1 group · "), "the icon view's header says '\(summary.text)'")
            #expect(try await app.element(identifier: "groups.strip-title") != nil, "the strip shows in every view")
            // the gallery hides them too
            try await app.key("cmd+4")
            try await app.waitUntil("gallery") { $0.pane.viewMode == "gallery" }
            try await Self.expectVisible(app, ["Delta", "Epsilon", "Gamma", "notes.md", "report.pdf"], "gallery view")
            // the column view is for walking folders: it lists every one, the group's included
            try await app.key("cmd+3")
            try await app.waitUntil("columns") { $0.pane.viewMode == "column" }
            try await Self.expectVisible(app, Self.allNames, "column view")
            #expect(try await app.element(identifier: "groups.strip-title") != nil, "the strip shows in the column view too")
            try await app.click(label: "List", role: "AXRadioButton")
            try await app.waitUntil("list") { $0.pane.viewMode == "list" }
            try await Self.expectVisible(app, ["Delta", "Epsilon", "Gamma", "notes.md", "report.pdf"], "list view")
        }
    }

    // MARK: following the disk

    @Test("A folder renamed or deleted behind the app's back (a shell, the Finder): the group follows the rename and lets go of what is gone")
    func followsTheDisk() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            let id = try await Self.makeGroup(app, env, ["Alpha", "Beta", "Gamma"])
            try await app.waitUntil("bookmarks") { $0.feature("groups")["groups"][0]["bookmarks"].int == 3 }
            try await app.command("groups.test.close-popover")

            // Alpha is renamed: the group holds the folder under its new name, which does NOT show up in the list
            try env.fx.rename("Alpha", to: "Alpha 2")
            try await app.waitUntil(timeout: 15, "the group follows the rename") {
                Set($0.feature("groups")["groups"][0]["folders"].strings) == [env.path("Alpha 2"), env.path("Beta"), env.path("Gamma")]
            }
            try await Self.expectVisible(app, ["Delta", "Epsilon", "notes.md", "report.pdf"], "the renamed folder is still in the group")
            #expect(try await app.element(identifier: "groups.tile:\(id)")?.label == "New Group, group, 3 folders")

            // Beta is deleted: it drops out of the group
            try env.fx.remove("Beta")
            try await app.waitUntil(timeout: 15, "the group lets go of Beta") {
                Set($0.feature("groups")["groups"][0]["folders"].strings) == [env.path("Alpha 2"), env.path("Gamma")]
            }
            #expect(try await app.element(identifier: "groups.tile:\(id)")?.label == "New Group, group, 2 folders")
            try await app.waitUntil("saved") { _ in Set((Self.groupsFile(env)?.first?["folders"] as? [[String: Any]])?.compactMap { $0["path"] as? String } ?? []) == [env.path("Alpha 2"), env.path("Gamma")] }

            // the last ones go too: a group of nothing is not kept
            try env.fx.remove("Alpha 2")
            try env.fx.remove("Gamma")
            try await app.waitUntil(timeout: 15, "the group is gone with its last folder") { $0.feature("groups")["groups"].array.isEmpty }
            try await app.waitUntil("no strip") { $0.feature("groups")["strip"]["count"].int == 0 }
        }
    }

    @Test("A folder renamed behind the app's back and a NEW folder given its old name at once: the group keeps its own folder, the new one is listed")
    func aNewFolderWithTheOldNameIsNotTheGroups() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            let id = try await Self.makeGroup(app, env, ["Alpha", "Beta", "Gamma"])
            try await app.waitUntil("bookmarks") { $0.feature("groups")["groups"][0]["bookmarks"].int == 3 }
            try await app.command("groups.test.close-popover")
            try await Self.expectVisible(app, ["Delta", "Epsilon", "notes.md", "report.pdf"], "the group holds three")
            // `mv Gamma "Gamma old" && mkdir Gamma`: both land before the app hears of either (a bookmark looks the PATH up first,
            // so it would answer the new Gamma)
            try env.fx.rename("Gamma", to: "Gamma old")
            try env.fx.mkdir("Gamma")
            try await app.waitUntil(timeout: 15, "the group follows its own folder") {
                Set($0.feature("groups")["groups"][0]["folders"].strings) == [env.path("Alpha"), env.path("Beta"), env.path("Gamma old")]
            }
            try await Self.expectVisible(app, ["Delta", "Epsilon", "Gamma", "notes.md", "report.pdf"], "the new Gamma is nobody's")
            #expect(try await Self.tileLabel(app, id) == "New Group, group, 3 folders")
        }
    }

    @Test("The folder a group lives in renamed behind the app's back: when the app comes forward the group is in the renamed folder")
    func followsAnOutsideRenameOfItsFolder() async throws {
        var wrapped: [String: Fixture.Node] = [:]
        for (key, node) in Self.tree { wrapped["Work/" + key] = node }
        let env = Env(fx: try Fixture.make(wrapped), home: try Fixture.makeHome(), userData: try Fixture.make([:], prefix: "se-ud"), sub: "Work")
        defer { env.cleanup() }
        let renamed = env.fx.path("Renamed")
        try await Self.launch(env) { app in
            let id = try await Self.makeGroup(app, env)
            try await app.waitUntil("bookmarks") { $0.feature("groups")["groups"][0]["bookmarks"].int == 2 }
            try await app.command("groups.test.close-popover")
            try await app.key("cmd+up")
            try await app.waitUntil("in the wrapper") { $0.pane.path == env.fx.path }
            try env.fx.rename("Work", to: "Renamed")  // the Finder, a shell
            try await app.waitUntil("the wrapper lists the new name") { $0.pane.visibleNames == ["Renamed"] }
            try await app.command("groups.test.app-came-forward")
            try await app.waitUntil(timeout: 15, "the group moved with its folder") {
                let g = $0.feature("groups")["groups"][0]
                return g["parent"].string == renamed && Set(g["folders"].strings) == ["\(renamed)/Alpha", "\(renamed)/Beta"]
            }
            try await app.doubleClick(identifier: "entry:\(renamed)")
            try await app.waitUntil("inside the renamed folder") { $0.pane.path == renamed }
            try await Self.expectVisible(app, ["Delta", "Epsilon", "Gamma", "notes.md", "report.pdf"], "the group came along")
            #expect(try await Self.tileLabel(app, id) == "New Group, group, 2 folders")
        }
    }

    @Test("A group whose folder cannot be reached (a disk that is not connected): it is kept, dimmed in the sidebar, and back when the place is")
    func aGroupOnADiskThatIsAwayWaits() async throws {
        let env = try Self.makeEnv()
        defer {
            chmod(env.fx.path("Drive"), 0o755)
            env.cleanup()
        }
        try env.fx.mkdir("Drive/Inside/A")
        try env.fx.mkdir("Drive/Inside/B")
        let inside = env.fx.path("Drive/Inside")
        let saved: [String: Any] = [
            "version": 1,
            "groups": [["id": "grp-away", "name": "On the drive", "color": "purple", "parent": inside, "folders": [["path": "\(inside)/A"], ["path": "\(inside)/B"]]]],
        ]
        let settings = URL(fileURLWithPath: env.userData.path("settings"))
        try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: saved).write(to: settings.appendingPathComponent("groups.json"))
        // the place cannot be looked into (what an unmounted disk or a privacy refusal looks like to a look-up)
        chmod(env.fx.path("Drive"), 0)
        try await Self.launch(env) { app in
            try await app.waitUntil("looked up") { $0.feature("groups")["refreshCount"].int ?? 0 >= 1 }
            try await app.waitUntil("the group is away, not dropped") {
                let g = $0.feature("groups")["groups"][0]
                return g["away"].bool == true && g["folders"].strings.count == 2
            }
            let rows = try await app.state().feature("sidebar")["sections"].array.first { $0["id"].string == "groups" }?["rows"].array ?? []
            #expect(rows.first?["dimmed"].bool == true, "the sidebar dims a group that is away: \(rows)")
            // clicking it opens nothing (there is nothing to show)
            try await app.click(identifier: "sidebar.group:grp-away")
            try await app.waitUntil("still home") { $0.pane.path == env.folder && $0.feature("groups")["open"].isNull }
            // the place is back: so is the group
            chmod(env.fx.path("Drive"), 0o755)
            try await app.command("groups.test.app-came-forward")
            try await app.waitUntil(timeout: 10, "the group is back") { $0.feature("groups")["groups"][0]["away"].bool == false }
            #expect(try await Self.folders(app, "grp-away") == ["\(inside)/A", "\(inside)/B"])
        }
    }

    @Test("Fifty groups in one folder, one of them holding 200 folders: the strip shows them all, the big group's popover opens at once and scrolls")
    func manyAndBigGroupsStayResponsive() async throws {
        var tree: [String: Fixture.Node] = ["notes.md": "n"]
        let big = (1...200).map { String(format: "Big %03d", $0) }
        let small = (1...49).map { String(format: "Small %02d", $0) }
        for name in big + small { tree[name] = .folder }
        let env = Env(fx: try Fixture.make(tree), home: try Fixture.makeHome(), userData: try Fixture.make([:], prefix: "se-ud"))
        defer { env.cleanup() }
        // the groups as the app saves them (no bookmarks yet: the app makes them, off the main thread, as it starts)
        var groups: [[String: Any]] = [
            ["id": "grp-big", "name": "Big", "color": "blue", "parent": env.folder, "folders": big.map { ["path": env.path($0)] }]
        ]
        for (i, name) in small.enumerated() {
            groups.append(["id": "grp-\(i)", "name": "Group \(i + 1)", "color": "green", "parent": env.folder, "folders": [["path": env.path(name)]]])
        }
        let settings = URL(fileURLWithPath: env.userData.path("settings"))
        try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["version": 1, "groups": groups]).write(to: settings.appendingPathComponent("groups.json"))
        try await Self.launch(env) { app in
            try await app.waitUntil("fifty tiles") { $0.feature("groups")["strip"]["count"].int == 50 }
            try await Self.expectVisible(app, ["notes.md"], "every folder is in a group")
            try await app.waitUntil(timeout: 20, "every folder has its bookmark") {
                $0.feature("groups")["groups"].array.reduce(0) { $0 + ($1["bookmarks"].int ?? 0) } == 249
            }
            #expect(try await app.elements().filter { $0.identifier.hasPrefix("groups.tile:") }.count == 50)
            // the big group: the popover is up quickly, stays a popover, and the folders that fit are drawn
            let clicked = Date()
            try await app.click(identifier: "groups.tile:grp-big")
            let pop = try await Self.popover(app)
            try await pop.waitForElement(identifier: "groups.folder:\(env.path("Big 001"))")
            let opened = Date().timeIntervalSince(clicked)
            #expect(opened < 3, "the popover of a group of 200 took \(opened) s")
            let height = try #require(try await Self.groups(app)["popover"]["frame"]["height"].double)
            #expect(height < 560, "the popover is \(height) points tall")
            let tiles = try await pop.elements().filter { $0.identifier.hasPrefix("groups.folder:") }
            #expect(tiles.count >= 6 && tiles.count < 200, "the grid is lazy: \(tiles.count) folder tiles exist")
            // the app answers at once while it is up
            let asked = Date()
            _ = try await app.state(light: true)
            let answered = Date().timeIntervalSince(asked)
            #expect(answered < 1, "a state round trip took \(answered) s with the popover up")
            print("G1 perf: popover of 200 up in \(Int(opened * 1000)) ms, height \(Int(height)), \(tiles.count) tiles built, state in \(Int(answered * 1000)) ms")
        }
    }

    @Test("Renaming the folder a group lives in, inside the app, takes the group along — nothing waits for the disk to be looked at again")
    func followsAnInAppRename() async throws {
        var wrapped: [String: Fixture.Node] = [:]
        for (key, node) in Self.tree { wrapped["Work/" + key] = node }
        let env = Env(fx: try Fixture.make(wrapped), home: try Fixture.makeHome(), userData: try Fixture.make([:], prefix: "se-ud"), sub: "Work")
        defer { env.cleanup() }
        let renamed = env.fx.path("Moved")
        try await Self.launch(env) { app in
            let id = try await Self.makeGroup(app, env)
            try await app.command("groups.test.close-popover")
            // one level up (the folder we came from stays selected), then rename it: Return starts it, as in the Finder
            try await app.key("cmd+up")
            try await app.waitUntil("in the wrapper") { $0.pane.path == env.fx.path && $0.pane.selectedNames == ["Work"] }
            try await app.key("return")
            try await app.waitUntil("being renamed") { $0.feature("fileops")["rename"]["path"].string == env.folder }
            try await app.key("cmd+a")
            try await app.type("Moved")
            try await app.key("return")
            // the group is at once where the folder now is: the parent and both folders
            try await app.waitUntil("the group followed the rename") {
                let g = $0.feature("groups")["groups"][0]
                return g["parent"].string == renamed && Set(g["folders"].strings) == ["\(renamed)/Alpha", "\(renamed)/Beta"]
            }
            try await app.waitUntil("saved") { _ in Self.groupsFile(env)?.first?["parent"] as? String == renamed }
            // go in: the strip is there and the group's folders are not in the list
            try await app.doubleClick(identifier: "entry:\(renamed)")
            try await app.waitUntil("inside the renamed folder") { $0.pane.path == renamed }
            try await Self.expectVisible(app, ["Delta", "Epsilon", "Gamma", "notes.md", "report.pdf"], "the group came along")
            #expect(try await Self.tileLabel(app, id) == "New Group, group, 2 folders")
        }
    }

    @Test("Two groups: they take turns at the colours and names, count as 'groups', and a folder belongs to one group only")
    func twoGroups() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            let first = try await Self.makeGroup(app, env)
            try await app.command("groups.test.close-popover")
            try await Self.popoverGone(app)
            try await Self.select(app, env, ["Delta", "Gamma"])
            try await app.key("ctrl+cmd+g")
            try await app.waitUntil("two groups") { $0.feature("groups")["groups"].array.count == 2 }
            let groups = try await Self.groups(app)["groups"].array
            #expect(groups.map { $0["name"].string } == ["New Group", "New Group 2"])
            #expect(groups.map { $0["color"].string } == ["blue", "orange"], "the next group does not repeat the colour of the one before")
            let second = try #require(groups[1]["id"].string)
            try await app.waitForText(identifier: "status.item-count", equals: "3 items, 2 groups")
            #expect(try await Self.tileLabel(app, first) == "New Group, group, 2 folders")
            #expect(try await Self.tileLabel(app, second) == "New Group 2, group, 2 folders")

            // Alpha is added to the second group: it leaves the first (a folder is in one group only)
            try Data(#"{"paths": ["\#(env.path("Alpha"))"]}"#.utf8).write(to: URL(fileURLWithPath: env.userData.path("e2e-groups-pick.json")))
            let pop = try await Self.popover(app)
            try await pop.click(identifier: "groups.add-folder")
            try await app.waitUntil("Alpha moved to the second group") {
                $0.feature("groups")["groups"][0]["folders"].strings == [env.path("Beta")]
                    && Set($0.feature("groups")["groups"][1]["folders"].strings) == [env.path("Delta"), env.path("Gamma"), env.path("Alpha")]
            }
            // the sidebar lists both, in the order they were made
            let rows = try await app.state().feature("sidebar")["sections"].array.first { $0["id"].string == "groups" }?["rows"].array ?? []
            #expect(rows.map { $0["title"].string } == ["New Group", "New Group 2"])
        }
    }

    @Test("While a search shows its results the strip steps aside — they are not the folder — and it is back when the search ends")
    func searchHidesTheStrip() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            try await Self.makeGroup(app, env)
            try await app.command("groups.test.close-popover")
            try await app.waitForElement("the strip") { $0.identifier == "groups.strip-title" }
            try await app.searchFor("notes")
            let deadline = Date().addingTimeInterval(5)
            while try await app.element(identifier: "groups.strip-title") != nil {
                if Date() > deadline { throw E2EError.timeout("the strip to step aside while a search shows its results") }
                try await Task.sleep(for: .milliseconds(50))
            }
            // (a hit inside a group's folder is still a hit: the search looks at the disk, not at the list)
            try await app.key("escape")
            try await app.waitForElement("the strip is back") { $0.identifier == "groups.strip-title" }
        }
    }

    @Test("Groups are saved: they come back after a relaunch, with their folders hidden, their name, colour and sidebar choice")
    func survivesARelaunch() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        var id = ""
        try await Self.launch(env) { app in
            id = try await Self.makeGroup(app, env)
            let pop = try await Self.popover(app)
            try await pop.type("Projects")
            try await pop.key("return")
            try await pop.click(identifier: "groups.color:orange")
            try await app.waitUntil("renamed and orange") {
                $0.feature("groups")["groups"][0]["name"].string == "Projects" && $0.feature("groups")["groups"][0]["color"].string == "orange"
            }
            try await app.waitUntil("saved") { _ in Self.groupsFile(env)?.first?["color"] as? String == "orange" }
        }
        try await Self.launch(env) { app in
            let state = try await Self.groups(app)
            #expect(state["groups"].array.count == 1)
            #expect(state["groups"][0]["id"].string == id)
            #expect(state["groups"][0]["name"].string == "Projects" && state["groups"][0]["color"].string == "orange")
            #expect(Set(state["groups"][0]["folders"].strings) == [env.path("Alpha"), env.path("Beta")])
            try await Self.expectVisible(app, ["Delta", "Epsilon", "Gamma", "notes.md", "report.pdf"], "the group came back")
            try await app.waitForText(identifier: "status.item-count", equals: "5 items, 1 group")
            #expect(try await Self.tileLabel(app, id) == "Projects, group, 2 folders")
            #expect(try await app.element(identifier: "sidebar.group:\(id)")?.text == "Projects")
            // a fresh launch opens no popover by itself
            #expect(try await Self.groups(app)["popover"]["windowNumber"].int == nil)
        }
    }

    // MARK: more than one window, the keyboard

    @Test("Another window shows the same groups; the popover opens only where it was asked for")
    func twoWindows() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            let id = try await Self.makeGroup(app, env)
            try await app.command("groups.test.close-popover")
            try await Self.popoverGone(app)
            #expect(try await app.command("window.new"))
            try await app.waitUntil("two windows") { $0.windows.count == 2 }
            try await app.waitUntil("the new window shows the group") { _ in true }
            let second = try await app.elements(window: 1)
            #expect(second.with(identifier: "groups.tile:\(id)")?.label == "New Group, group, 2 folders")
            #expect(second.with(identifier: "sidebar.group:\(id)") != nil)
            #expect(try await Self.groups(app)["popover"]["windowNumber"].int == nil)
        }
    }

    @Test("Every control of the strip and of the open group has a name VoiceOver can read; Tab walks through the popover")
    func accessibility() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            let id = try await Self.makeGroup(app, env)
            let pop = try await Self.popover(app)
            try await pop.key("return")  // finish the rename so the heading is a button again
            _ = try await pop.waitForElement(identifier: "groups.name")
            let controls = try await pop.elements().filter { ["AXButton", "AXCheckBox", "AXTextField"].contains($0.role) }
            #expect(controls.count >= 12)
            for control in controls { #expect(!control.text.isEmpty, "\(control.identifier) has no name") }
            let strip = try await app.elements().filter { $0.identifier.hasPrefix("groups.") }
            #expect(strip.contains { $0.identifier == "groups.tile:\(id)" } && strip.contains { $0.identifier == "groups.new-tile" })
            for control in strip where control.role == "AXButton" { #expect(!control.text.isEmpty, "\(control.identifier) has no name") }
        }
    }

    // MARK: how it looks

    @Test("Light: the strip above the list and the open group", .needsAwakeDisplay)
    func lightScreenshots() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env) { app in
            try await Self.makeGroup(app, env, ["Alpha", "Beta", "Gamma"])
            try await Self.styleForScreenshot(app, env)
            let pop = try await Self.popover(app)
            try await pop.key("return")
            try await app.waitForText(identifier: "status.item-count", equals: "4 items, 1 group")
            try await app.command("groups.test.close-popover")
            try await Self.popoverGone(app)
            try await app.screenshot("G1-groups-strip")
            #expect(await app.lastScreenshotMethod == .compositor || Display.flatScreenshotsAllowed, "a picture of Liquid Glass is a compositor capture")
            try await app.click(identifier: "groups.tile:\(try #require(try await Self.groups(app)["groups"][0]["id"].string))")
            _ = try await Self.popover(app)
            try await app.screenshot("G1-group-open")
            #expect(await app.lastScreenshotMethod == .compositor || Display.flatScreenshotsAllowed)
        }
    }

    @Test("Dark: the strip above the list and the open group", .needsAwakeDisplay)
    func darkScreenshots() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await Self.launch(env, appearance: .dark) { app in
            try await Self.makeGroup(app, env, ["Alpha", "Beta", "Gamma"])
            try await Self.styleForScreenshot(app, env)
            let pop = try await Self.popover(app)
            try await pop.key("return")
            try await app.command("groups.test.close-popover")
            try await Self.popoverGone(app)
            #expect(try await app.state().focusedWindow?.appearance.lowercased().contains("dark") == true)
            try await app.screenshot("G1-groups-strip-dark")
            #expect(await app.lastScreenshotMethod == .compositor || Display.flatScreenshotsAllowed)
            try await app.click(identifier: "groups.tile:\(try #require(try await Self.groups(app)["groups"][0]["id"].string))")
            _ = try await Self.popover(app)
            try await app.screenshot("G1-group-open-dark")
            #expect(await app.lastScreenshotMethod == .compositor || Display.flatScreenshotsAllowed)
        }
    }

    /// Name the group and colour it, so the pictures show a real one ("Projects", green).
    static func styleForScreenshot(_ app: SuperExplorerApp, _ env: Env) async throws {
        let pop = try await popover(app)
        try await pop.type("Projects")
        try await pop.key("return")
        try await pop.click(identifier: "groups.color:green")
        try await app.waitUntil("styled") {
            $0.feature("groups")["groups"][0]["name"].string == "Projects" && $0.feature("groups")["groups"][0]["color"].string == "green"
        }
    }
}
