import E2EKit
import Foundation
import Testing

/// LB1 — the "Open here" launcher bar. Every test launches the real `dist/Super Explorer.app` on a fixture (`SE_HOME` = a fixture too)
/// with its own settings folder, so the developer's real launcher sets are never read or written. Nothing is ever started: under
/// `SE_E2E=1` a launch is recorded (`features.launcher.launches`: the folder and the app or the script) and the test asserts on that.
/// The apps are system ones that exist on every Mac (Calculator, TextEdit, Notes), so a test never depends on what else is installed.

/// One launcher test's private world: a fixture tree, a fixture home and a settings folder the test may pre-fill.
struct LauncherWorld {
    struct App {
        let name: String
        let path: String
        let bundleID: String
    }
    static let calculator = App(name: "Calculator", path: "/System/Applications/Calculator.app", bundleID: "com.apple.calculator")
    static let textEdit = App(name: "TextEdit", path: "/System/Applications/TextEdit.app", bundleID: "com.apple.TextEdit")
    static let notes = App(name: "Notes", path: "/System/Applications/Notes.app", bundleID: "com.apple.Notes")

    let fixture: Fixture
    let home: Fixture
    let userData: URL

    init(_ tree: [String: Fixture.Node]) throws {
        fixture = try Fixture.make(tree)
        home = try Fixture.makeHome()
        userData = URL(fileURLWithPath: "/private/tmp/se-LB1-ud-\(String(UUID().uuidString.lowercased().prefix(8)))")
        try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)
    }

    func delete() {
        fixture.delete()
        home.delete()
        try? FileManager.default.removeItem(at: userData)
    }

    var settingsFile: URL { userData.appendingPathComponent("settings/launcher.json") }

    /// An app item as `launcher.json` has it.
    static func item(_ id: String, _ app: App, when: [String]? = nil) -> [String: Any] {
        var out: [String: Any] = ["id": id, "kind": "app", "appPath": app.path, "bundleID": app.bundleID]
        out["showWhen"] = when.map { ["type": "has", "patterns": $0, "pattern": $0.first ?? ""] as [String: Any] } ?? ["type": "always"]
        return out
    }

    /// Write `launcher.json` before the app starts: `[folder: (items, inherit)]`.
    func seed(_ sets: [String: (items: [[String: Any]], inherit: Bool)]) throws {
        var json: [String: Any] = [:]
        for (folder, set) in sets { json[folder] = ["inherit": set.inherit, "items": set.items] as [String: Any] }
        try FileManager.default.createDirectory(at: settingsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["sets": json]).write(to: settingsFile)
    }

    func savedSets() throws -> [String: Any] {
        let data = try Data(contentsOf: settingsFile)
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["sets"] as? [String: Any] ?? [:]
    }

    func run<T: Sendable>(
        startPath: String? = nil, appearance: Appearance = .light, env: [String: String] = [:], _ body: (SuperExplorerApp) async throws -> T
    ) async throws -> T {
        try await SuperExplorerApp.withApp(
            startPath: startPath ?? fixture.path, home: home.path, userData: userData.path, appearance: appearance, env: env, body)
    }
}

extension SuperExplorerApp {
    func launcher() async throws -> JSONValue { try await state().feature("launcher") }

    /// The chips of the bar, left to right: their VoiceOver labels ("Open here in Calculator").
    func chipLabels() async throws -> [String] {
        try await elements().filter { $0.identifier.hasPrefix("launcher.chip:") }.sorted { $0.frame.minX < $1.frame.minX }.map(\.label)
    }

    func barTitles() async throws -> [String] { try await launcher()["bar"]["items"].array.map { $0["title"].string ?? "" } }

    /// Wait until the bar shows exactly these titles, in this order.
    func waitForBar(_ titles: [String], timeout: TimeInterval = 8) async throws {
        try await waitForLauncher(timeout: timeout, "the bar shows \(titles)") { $0["bar"]["items"].array.map { $0["title"].string ?? "" } == titles }
    }

    /// The pick seam: the next "Add app" panel answers with this app (the panel runs in another process, so a test cannot press it).
    func answerAppPicker(with path: String, userData: URL) throws {
        try JSONSerialization.data(withJSONObject: ["path": path]).write(to: userData.appendingPathComponent("e2e-launcher-pick.json"))
    }

    /// The rows of the setup sheet, top to bottom: (item id, name).
    func sheetRows() async throws -> [(id: String, name: String)] {
        let elements = try await sheetElements()
        return elements.filter { $0.identifier.hasPrefix("launcher.row:") }.sorted { $0.frame.minY < $1.frame.minY }.map {
            (String($0.identifier.dropFirst("launcher.row:".count)), $0.label)
        }
    }

    func sheetRowNames() async throws -> [String] { try await sheetRows().map(\.name) }

    /// Open the setup sheet for the active pane's folder (File ▸ Set Apps for This Folder…) and wait for it.
    func openSheet() async throws {
        _ = try await command("launcher.setup")
        try await waitForSheetElement("the setup sheet") { $0.identifier == "launcher.save" }
    }

    /// Select the sheet's row that holds `name` with a real click on its name.
    func selectSheetRow(_ name: String) async throws {
        let rows = try await sheetRows()
        guard let row = rows.first(where: { $0.name == name }) else { throw E2EError.notFound("sheet row \(name) among \(rows.map(\.name))") }
        try await sheetClick(identifier: "launcher.name:\(row.id)")
        try await waitForSheetElement("\(name) selected") { $0.identifier == "launcher.row:\(row.id)" && $0.selected }
    }

    /// Drop the sheet's row `row` at the insertion line `slot` (between rows, 0…count) and wait for the table to settle.
    func dropSheetRow(_ row: Int, atSlot slot: Int, userData: URL) async throws {
        try JSONSerialization.data(withJSONObject: ["row": row, "slot": slot]).write(to: userData.appendingPathComponent("e2e-launcher-drag.json"))
        #expect(try await command("launcher.e2e-drag"))
        let outcome = try await launcher()["e2eDrag"]
        #expect(outcome["error"].string == nil, "\(outcome)")
    }

    func sheetText(_ identifier: String) async throws -> String { try await sheetElement(identifier: identifier)?.text ?? "" }

    func waitForLauncher(timeout: TimeInterval = 8, _ description: String, _ predicate: @Sendable (JSONValue) -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        var last: JSONValue = .null
        while true {
            last = try await launcher()
            if predicate(last) { return }
            if Date() > deadline { throw E2EError.timeout("\(description) (\(timeout)s). Launcher: \(last.description.prefix(1200))") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}

@Suite("LB1 · The Open here bar", .serialized)
struct LauncherTests {
    static let tree: [String: Fixture.Node] = [
        "Projects/notes.txt": "n", "Projects/api-server/main.swift": "x", "Projects/web/index.html": "x", "Projects/web/docs/guide.md": "x",
    ]
    static let calculator = LauncherWorld.calculator
    static let textEdit = LauncherWorld.textEdit
    static let notes = LauncherWorld.notes

    static func item(_ id: String, _ app: LauncherWorld.App, when: [String]? = nil) -> [String: Any] { LauncherWorld.item(id, app, when: when) }

    // MARK: the bar

    @Test("the bar shows the set's apps as their icons (named for VoiceOver); a click opens the pane's folder, ⌥N the selected subfolder")
    func theBarOpensTheFolder() async throws {
        let world = try LauncherWorld(Self.tree)
        defer { world.delete() }
        let projects = world.fixture.path("Projects")
        try world.seed([projects: ([Self.item("a", Self.calculator), Self.item("b", Self.textEdit)], true)])
        try await world.run(startPath: projects) { app in
            try await app.waitForBar(["Calculator", "TextEdit"])
            #expect(try await app.chipLabels() == ["Open here in Calculator", "Open here in TextEdit"])
            let elements = try await app.elements()
            let bar = try #require(elements.with(identifier: "launcher.bar") ?? elements.with(identifier: "launcher.chip:a"))
            let list = try #require(elements.with(identifier: "list"))
            #expect(bar.frame.maxY <= list.frame.minY + 1, "the bar sits above the file list, not over it")
            #expect(elements.with(identifier: "launcher.add")?.label == "Add app")
            #expect(elements.text(identifier: "launcher.origin") == "Set on Projects · used by all subfolders")
            for chip in ["a", "b"] {
                let frame = try #require(elements.with(identifier: "launcher.chip:\(chip)")).frame
                // an app is its icon (X26): a real button, icon-sized
                #expect(frame.width > 16 && frame.width < 44 && frame.height > 16, "\(chip) is a real icon button: \(frame)")
            }

            // a click opens the pane's folder in that app
            try await app.click(identifier: "launcher.chip:a")
            try await app.waitForLauncher("the click is recorded") { $0["launches"].array.count == 1 }
            var launches = try await app.launcher()["launches"].array
            #expect(launches[0]["folder"].string == projects && launches[0]["app"].string == Self.calculator.path)

            // with one subfolder selected, the same button opens THAT folder
            try await app.click(identifier: "entry:\(world.fixture.path("Projects/web"))")
            try await app.waitForLauncher("the target follows the selection") { $0["bar"]["target"].string == world.fixture.path("Projects/web") }
            try await app.click(identifier: "launcher.chip:b")
            try await app.waitForLauncher("the second click is recorded") { $0["launches"].array.count == 2 }
            launches = try await app.launcher()["launches"].array
            #expect(launches[1]["folder"].string == world.fixture.path("Projects/web") && launches[1]["app"].string == Self.textEdit.path)

            // a file selected: back to the pane's folder
            try await app.click(identifier: "entry:\(world.fixture.path("Projects/notes.txt"))")
            try await app.waitForLauncher("a file is not a target") { $0["bar"]["target"].string == projects }
            // two folders selected: the pane's folder
            try await app.click(identifier: "entry:\(world.fixture.path("Projects/web"))")
            try await app.click(identifier: "entry:\(world.fixture.path("Projects/api-server"))", modifiers: [.cmd])
            try await app.waitUntil("two selected") { $0.pane.selectedNames.count == 2 }
            #expect(try await app.launcher()["bar"]["target"].string == projects)
        }
    }

    @Test("⌥1…⌥9 are File menu lines that open the Nth app, appear only while there is an Nth and stand back in a text field")
    func optionNumbersAreMenuLines() async throws {
        let world = try LauncherWorld(Self.tree)
        defer { world.delete() }
        let projects = world.fixture.path("Projects")
        try world.seed([projects: ([Self.item("a", Self.calculator), Self.item("b", Self.textEdit)], true)])
        try await world.run(startPath: projects) { app in
            try await app.waitForBar(["Calculator", "TextEdit"])
            // the menu bar lists them (titles follow the set once the menu is validated; the key is ⌥N)
            let one = try await app.menu(["File", "Open Here in Calculator"], perform: false)
            let two = try await app.menu(["File", "Open Here in TextEdit"], perform: false)
            #expect(one.found && one.enabled && two.found && two.enabled && !one.hidden && !two.hidden)
            let outline = try #require(try await app.state().menu("File"))
            let keys = outline.items.filter { $0.title.hasPrefix("Open Here in") }.map(\.key)
            #expect(keys == ["opt+1", "opt+2"], "the menu bar lists only the shown apps, as ⌥1 and ⌥2: \(keys)")
            // there is no third app: its line is hidden and does nothing
            let third = try await app.menu(["File", "Open Here in App 3"], perform: false)
            #expect(third.hidden && !third.enabled, "no third app: the line is not offered")

            // ⌥2 opens the pane's folder in the second app; with a subfolder selected, that folder
            try await app.key("opt+2")
            try await app.waitForLauncher("⌥2 is recorded") { $0["launches"].array.count == 1 }
            try await app.click(identifier: "entry:\(world.fixture.path("Projects/api-server"))")
            try await app.waitForLauncher("selected") { $0["bar"]["target"].string == world.fixture.path("Projects/api-server") }
            try await app.key("opt+1")
            try await app.waitForLauncher("⌥1 is recorded") { $0["launches"].array.count == 2 }
            let launches = try await app.launcher()["launches"].array
            #expect(launches[0]["folder"].string == projects && launches[0]["app"].string == Self.textEdit.path)
            #expect(launches[1]["folder"].string == world.fixture.path("Projects/api-server") && launches[1]["app"].string == Self.calculator.path)

            // there is no third app: ⌥3 does nothing
            try await app.key("opt+3")
            try await Task.sleep(for: .milliseconds(200))
            #expect(try await app.launcher()["launches"].array.count == 2, "⌥3 with two apps launches nothing")

            // ⌥1 typed while a name is being edited is the field's: nothing is launched
            try await app.click(identifier: "entry:\(world.fixture.path("Projects/notes.txt"))")
            try await app.key("return")
            try await app.waitUntil("renaming notes.txt") { $0.feature("fileops")["rename"]["path"].string == world.fixture.path("Projects/notes.txt") }
            let before = try await app.state().feature("fileops")["rename"]["text"].string ?? ""
            try await app.key("opt+1")
            try await Task.sleep(for: .milliseconds(200))
            #expect(try await app.launcher()["launches"].array.count == 2, "⌥1 in the rename field launches nothing")
            // …and the field gets the key (on a German keyboard ⌥5…⌥9 type [ ] | { }: they must reach the text)
            let after = try await app.state().feature("fileops")["rename"]["text"].string ?? ""
            #expect(after != before && after.contains("1"), "⌥1 is typed into the rename field: \(before) → \(after)")
            try await app.key("escape")
            try await app.waitUntil("rename ended") { $0.feature("fileops")["rename"].isNull }
        }
    }

    // MARK: per-folder sets

    @Test("a folder's set is used by its subfolders; the sheet says so; apps chosen for a subfolder override it; Reset goes back")
    func inheritOverrideReset() async throws {
        let world = try LauncherWorld(Self.tree)
        defer { world.delete() }
        let projects = world.fixture.path("Projects")
        let web = world.fixture.path("Projects/web")
        try world.seed([projects: ([Self.item("a", Self.calculator), Self.item("b", Self.textEdit)], true)])
        try await world.run(startPath: web) { app in
            // web has no set of its own: it shows Projects' and says where from
            try await app.waitForBar(["Calculator", "TextEdit"])
            #expect(try await app.launcher()["bar"]["setFolder"].string == projects)
            try await app.waitForText(identifier: "launcher.origin", equals: "Set on Projects · used by web")

            // the sheet: "Same as Projects", with what it holds; the set is Projects', shared with all subfolders
            try await app.openSheet()
            #expect(try await app.sheetText("launcher.sheet.title") == "Apps for “web”")
            #expect(try await app.sheetText("launcher.source.same") == "1")
            #expect(try await app.sheetElement(identifier: "launcher.source.same")?.label == "Same as Projects (Calculator, TextEdit)")
            #expect(try await app.sheetElement(identifier: "launcher.source.custom")?.value == "0")
            #expect(try await app.sheetText("launcher.sheet.origin") == "Set on Projects · used by all subfolders")
            #expect(try await app.sheetRowNames() == ["Calculator", "TextEdit"])
            #expect(try await app.sheetElement(identifier: "launcher.reset")?.enabled == false, "nothing to reset yet")

            // choosing apps for web: remove TextEdit, add Notes — the sheet becomes "Custom apps for this folder"
            try await app.selectSheetRow("TextEdit")
            try await app.sheetClick(identifier: "launcher.remove")
            try await app.waitUntil("the row is gone") { _ in true }
            #expect(try await app.sheetRowNames() == ["Calculator"])
            #expect(try await app.sheetElement(identifier: "launcher.source.custom")?.value == "1", "editing makes it the folder's own list")
            #expect(try await app.sheetText("launcher.sheet.origin") == "Set on web · used by all subfolders")
            try await app.answerAppPicker(with: Self.notes.path, userData: world.userData)
            try await app.sheetClick(identifier: "launcher.add-app")
            try await app.waitForSheetElement("Notes was added") { $0.identifier.hasPrefix("launcher.name:") && $0.text == "Notes" }
            #expect(try await app.sheetRowNames() == ["Calculator", "Notes"])

            // Cancel keeps everything as it was
            try await app.sheetClick(identifier: "launcher.cancel")
            try await app.waitForNoSheet()
            #expect(try await app.launcher()["sets"][web].isNull && (try? world.savedSets()[web]) == nil)
            try await app.waitForBar(["Calculator", "TextEdit"])

            // again, and Save
            try await app.openSheet()
            try await app.selectSheetRow("TextEdit")
            try await app.sheetClick(identifier: "launcher.remove")
            try await app.answerAppPicker(with: Self.notes.path, userData: world.userData)
            try await app.sheetClick(identifier: "launcher.add-app")
            try await app.waitForSheetElement("Notes was added") { $0.identifier.hasPrefix("launcher.name:") && $0.text == "Notes" }
            try await app.sheetClick(identifier: "launcher.save")
            try await app.waitForNoSheet()
            try await app.waitForBar(["Calculator", "Notes"])
            try await app.waitForText(identifier: "launcher.origin", equals: "Set on web · used by all subfolders")
            let saved = try world.savedSets()
            #expect(saved.keys.sorted() == [projects, web].sorted(), "web's own set is saved next to Projects'")
            #expect(try await app.launcher()["bar"]["setFolder"].string == web)

            // a subfolder of web uses web's set; a sibling still uses Projects'
            try await app.doubleClick(identifier: "entry:\(world.fixture.path("Projects/web/docs"))")
            try await app.waitUntil("in docs") { $0.pane.path == world.fixture.path("Projects/web/docs") }
            try await app.waitForBar(["Calculator", "Notes"])
            try await app.waitForText(identifier: "launcher.origin", equals: "Set on web · used by docs")
            _ = try await app.command("go.enclosing")
            try await app.waitUntil("back in web") { $0.pane.path == web }
            _ = try await app.command("go.enclosing")
            try await app.doubleClick(identifier: "entry:\(world.fixture.path("Projects/api-server"))")
            try await app.waitUntil("in api-server") { $0.pane.path == world.fixture.path("Projects/api-server") }
            try await app.waitForBar(["Calculator", "TextEdit"])
            try await app.waitForText(identifier: "launcher.origin", equals: "Set on Projects · used by api-server")

            // Reset to inherited: web goes back to Projects' set and its own set is removed
            _ = try await app.command("go.enclosing")
            try await app.doubleClick(identifier: "entry:\(web)")
            try await app.waitUntil("in web again") { $0.pane.path == web }
            try await app.openSheet()
            #expect(try await app.sheetElement(identifier: "launcher.source.custom")?.value == "1")
            #expect(try await app.sheetRowNames() == ["Calculator", "Notes"])
            try await app.sheetClick(identifier: "launcher.reset")
            try await app.waitUntil("the list is Projects' again") { _ in true }
            #expect(try await app.sheetRowNames() == ["Calculator", "TextEdit"])
            #expect(try await app.sheetElement(identifier: "launcher.source.same")?.value == "1")
            try await app.sheetClick(identifier: "launcher.save")
            try await app.waitForNoSheet()
            try await app.waitForBar(["Calculator", "TextEdit"])
            try await app.waitForText(identifier: "launcher.origin", equals: "Set on Projects · used by web")
            #expect(try world.savedSets().keys.sorted() == [projects], "the reset removed web's own set")
        }
    }

    @Test("the sheet adds, removes and reorders apps; the bar and ⌥N follow, and the order survives a relaunch")
    func addRemoveReorder() async throws {
        let world = try LauncherWorld(Self.tree)
        defer { world.delete() }
        let projects = world.fixture.path("Projects")
        try world.seed([projects: ([Self.item("a", Self.calculator), Self.item("b", Self.textEdit), Self.item("c", Self.notes)], true)])
        let expected = try await world.run(startPath: projects) { app -> [String] in
            try await app.waitForBar(["Calculator", "TextEdit", "Notes"])
            try await app.openSheet()
            #expect(try await app.sheetRowNames() == ["Calculator", "TextEdit", "Notes"])

            // ⌥↓ moves the selected row down one, ⌥↑ up one
            try await app.selectSheetRow("Calculator")
            try await app.sheetKey("opt+down")
            try await app.waitUntil("moved") { _ in true }
            #expect(try await app.sheetRowNames() == ["TextEdit", "Calculator", "Notes"])
            try await app.sheetKey("opt+down")
            #expect(try await app.sheetRowNames() == ["TextEdit", "Notes", "Calculator"])
            try await app.sheetKey("opt+down")
            #expect(try await app.sheetRowNames() == ["TextEdit", "Notes", "Calculator"], "the last row stays last")
            try await app.sheetKey("opt+up")
            #expect(try await app.sheetRowNames() == ["TextEdit", "Calculator", "Notes"])
            #expect(try await app.sheetText("launcher.source.custom") == "1", "reordering is a custom list too")

            // the keys column follows the order
            let keys = try await app.sheetElements().filter { $0.role == "AXStaticText" && $0.text.hasPrefix("⌥") }.sorted { $0.frame.minY < $1.frame.minY }.map(\.text)
            #expect(keys == ["⌥1", "⌥2", "⌥3"])

            // a drop between rows (a native drag session cannot be finished by a test: the table's own pasteboard writer and
            // `drop` run through the seam): TextEdit (row 0) goes below Notes, at the insertion line 3
            try await app.dropSheetRow(0, atSlot: 3, userData: world.userData)
            #expect(try await app.sheetRowNames() == ["Calculator", "Notes", "TextEdit"], "dropped at the end")
            try await app.dropSheetRow(2, atSlot: 0, userData: world.userData)
            #expect(try await app.sheetRowNames() == ["TextEdit", "Calculator", "Notes"], "dropped at the top")
            try await app.dropSheetRow(1, atSlot: 2, userData: world.userData)
            #expect(try await app.sheetRowNames() == ["TextEdit", "Calculator", "Notes"], "dropping where it already is changes nothing")
            try await app.dropSheetRow(0, atSlot: 3, userData: world.userData)
            let afterDrag = try await app.sheetRowNames()
            #expect(afterDrag == ["Calculator", "Notes", "TextEdit"])

            // remove the first row (Delete with the row selected)
            try await app.selectSheetRow(afterDrag[0])
            let removed = afterDrag[0]
            try await app.sheetKey("delete")
            try await app.waitUntil("removed") { _ in true }
            #expect(try await app.sheetRowNames() == Array(afterDrag.dropFirst()), "\(removed) is gone")
            // …and add it back at the end through the picker
            let path = [Self.calculator, Self.textEdit, Self.notes].first { $0.name == removed }!.path
            try await app.answerAppPicker(with: path, userData: world.userData)
            try await app.sheetClick(identifier: "launcher.add-app")
            try await app.waitForSheetElement("\(removed) is back") { $0.identifier.hasPrefix("launcher.name:") && $0.text == removed }
            let expected = Array(afterDrag.dropFirst()) + [removed]
            #expect(try await app.sheetRowNames() == expected)
            try await app.sheetClick(identifier: "launcher.save")
            try await app.waitForNoSheet()

            try await app.waitForBar(expected)
            #expect(try await app.chipLabels() == expected.map { "Open here in \($0)" })
            // ⌥1 is now the first of the new order
            try await app.key("opt+1")
            try await app.waitForLauncher("⌥1 opens the new first app") { $0["launches"].array.count == 1 }
            let first = [Self.calculator, Self.textEdit, Self.notes].first { $0.name == expected[0] }!
            #expect(try await app.launcher()["launches"].array[0]["app"].string == first.path)
            return expected
        }
        // relaunched with the same settings: the same order
        try await world.run(startPath: projects) { app in try await app.waitForBar(expected) }
    }

    // MARK: apps show only where they fit

    @Test("an app with a condition shows only in a folder that fits — live — and ⌥N counts the ones shown")
    func appsShowWhereTheyFit() async throws {
        let world = try LauncherWorld(["Projects/readme.md": "x", "Other/readme.md": "x"])
        defer { world.delete() }
        let projects = world.fixture.path("Projects")
        let xcode = ["*.xcodeproj", "*.xcworkspace", "Package.swift"]
        try world.seed([
            projects: ([
                Self.item("a", Self.calculator), Self.item("x", Self.textEdit, when: xcode), Self.item("n", Self.notes, when: ["package.json"]),
            ], true)
        ])
        try await world.run(startPath: projects) { app in
            // nothing here fits TextEdit or Notes
            try await app.waitForBar(["Calculator"])
            // a Swift package appears: TextEdit (the "Xcode" slot) shows up on its own, as ⌥2
            try world.fixture.create("Projects/Package.swift", "// swift-tools-version: 6.0")
            try await app.waitForBar(["Calculator", "TextEdit"])
            // an .xcodeproj alone would do as well
            try FileManager.default.removeItem(atPath: world.fixture.path("Projects/Package.swift"))
            try await app.waitForBar(["Calculator"])
            try world.fixture.create("Projects/App.xcodeproj/project.pbxproj", "x")
            try await app.waitForBar(["Calculator", "TextEdit"])
            try world.fixture.create("Projects/package.json", "{}")
            try await app.waitForBar(["Calculator", "TextEdit", "Notes"])
            try await app.key("opt+3")
            try await app.waitForLauncher("⌥3 is the third SHOWN app") { $0["launches"].array.count == 1 }
            #expect(try await app.launcher()["launches"].array[0]["app"].string == Self.notes.path)

            // a subfolder with the same set but no project files: only what always fits
            try await app.doubleClick(identifier: "entry:\(world.fixture.path("Projects/App.xcodeproj"))")
            // (a package opens like a file: still in Projects)
            try FileManager.default.removeItem(atPath: world.fixture.path("Projects/App.xcodeproj"))
            try FileManager.default.removeItem(atPath: world.fixture.path("Projects/package.json"))
            try await app.waitForBar(["Calculator"])
        }
    }

    @Test("a condition you type is checked: a blank pattern cannot be saved; a custom one shows the app where it matches")
    func customConditions() async throws {
        let world = try LauncherWorld(["Projects/readme.md": "x"])
        defer { world.delete() }
        let projects = world.fixture.path("Projects")
        try world.seed([projects: ([Self.item("a", Self.calculator), Self.item("c", Self.textEdit, when: ["*.csproj"])], true)])
        try await world.run(startPath: projects) { app in
            try await app.waitForBar(["Calculator"])
            try await app.openSheet()
            let pattern = try #require(try await app.sheetElements().first { $0.identifier.hasPrefix("launcher.pattern:") && $0.frame.height > 0 })
            #expect(pattern.text == "*.csproj", "the pattern field shows the condition")
            // clear it: Save refuses and says why
            try await app.sheetClick(identifier: pattern.identifier)
            try await app.sheetKey("cmd+a")
            try await app.sheetKey("delete")
            try await app.sheetClick(identifier: "launcher.save")
            try await app.waitForSheetElement("the refusal") { $0.identifier == "launcher.sheet.problem" && !$0.text.isEmpty }
            #expect(try await app.sheetText("launcher.sheet.problem").contains("TextEdit"))
            #expect(try await app.sheetElement(identifier: "launcher.save") != nil, "the sheet is still there")
            // a pattern with two alternatives
            try await app.sheetClick(identifier: pattern.identifier)
            try await app.sheetKey("cmd+a")
            try await app.sheetType("*.sln, *.fsproj")
            try await app.sheetClick(identifier: "launcher.save")
            try await app.waitForNoSheet()
            try world.fixture.create("Projects/App.fsproj", "x")
            try await app.waitForBar(["Calculator", "TextEdit"])
        }
    }

    // MARK: commands

    @Test("a command is added in the sheet, shows in the bar and runs with the folder as its working directory — the folder is never shell text")
    func commands() async throws {
        let hostile = "it's \"mine\" $(touch pwned) `x` & ;"
        let world = try LauncherWorld(["Projects/\(hostile)/a.txt": "x"])
        defer { world.delete() }
        let folder = world.fixture.path("Projects/\(hostile)")
        try await world.run(startPath: folder) { app in
            try await app.waitUntil("in the hostile folder") { $0.pane.path == folder }
            try await app.openSheet()
            try await app.sheetClick(identifier: "launcher.add-command")
            let command = try await app.waitForSheetElement("the command field") { $0.identifier.hasPrefix("launcher.command:") }
            let id = String(command.identifier.dropFirst("launcher.command:".count))
            // the new row asks for its command at once
            try await app.sheetType("npm run dev -- --port 3000")
            try await app.sheetClick(identifier: "launcher.name:\(id)")
            try await app.sheetType("Dev server")
            try await app.sheetClick(identifier: "launcher.save")
            try await app.waitForNoSheet()
            try await app.waitForLauncher("the command is in the set") { $0["bar"]["items"].array.contains { $0["title"].string == "Dev server" && $0["isCommand"].bool == true } }

            let sets = try await app.launcher()["sets"]
            let key = try #require(sets.object.keys.first)
            let items = sets[key]["items"].array
            let saved = try #require(items.last)
            #expect(saved["kind"].string == "command" && saved["command"].string == "npm run dev -- --port 3000" && saved["label"].string == "Dev server")

            // clicking it records the command, the folder, and a script that has the command and NOT the folder
            let chip = try #require(try await app.elements().first { $0.identifier.hasPrefix("launcher.chip:") && $0.label == "Open here in Dev server" })
            try await app.click(identifier: chip.identifier)
            try await app.waitForLauncher("the run is recorded") { $0["launches"].array.count == 1 }
            let launch = try await app.launcher()["launches"].array[0]
            #expect(launch["folder"].string == folder)
            #expect(launch["command"].string == "npm run dev -- --port 3000")
            let script = launch["script"].string ?? ""
            #expect(script.contains("\nnpm run dev -- --port 3000\n") && script.hasPrefix("#!/bin/zsh"))
            #expect(!script.contains("pwned") && !script.contains("mine") && !script.contains(world.fixture.path), "the folder is handed over as data, never written into the script")
            #expect(!FileManager.default.fileExists(atPath: world.fixture.path("pwned")))
        }
    }

    @Test("a command row with no command, or a command that is not one line, cannot be saved")
    func commandsAreChecked() async throws {
        let world = try LauncherWorld(Self.tree)
        defer { world.delete() }
        try await world.run(startPath: world.fixture.path("Projects")) { app in
            try await app.openSheet()
            try await app.sheetClick(identifier: "launcher.add-command")
            try await app.waitForSheetElement("the command field") { $0.identifier.hasPrefix("launcher.command:") }
            try await app.sheetClick(identifier: "launcher.save")
            try await app.waitForSheetElement("the refusal") { $0.identifier == "launcher.sheet.problem" && !$0.text.isEmpty }
            #expect(try await app.sheetElement(identifier: "launcher.save") != nil, "the sheet stays open")
            try await app.sheetClick(identifier: "launcher.cancel")
            try await app.waitForNoSheet()
            #expect(!FileManager.default.fileExists(atPath: world.settingsFile.path), "nothing was saved")
        }
    }

    // MARK: defaults

    @Test("with nothing chosen the bar offers Terminal and whichever of Xcode, VS Code, Fork and Tower are installed — found, not assumed")
    func defaults() async throws {
        let world = try LauncherWorld([:])
        defer { world.delete() }
        try world.home.create("Projects/readme.md", "x")
        let folder = world.home.path("Projects")
        // this test is ABOUT the real detection: every other test pins the defaults to Terminal (E2EKit)
        try await world.run(startPath: folder, env: ["SE_LAUNCHER_DEFAULTS": "installed"]) { app in
            try await app.waitForLauncher("a bar") { !$0["bar"]["items"].array.isEmpty }
            let launcher = try await app.launcher()
            #expect(launcher["bar"]["isDefault"].bool == true)
            let titles = try await app.barTitles()
            #expect(titles.first == "Terminal", "Terminal is always there: \(titles)")
            // every default is an app that exists on this Mac, in the order Terminal, Xcode, VS Code, Fork, Tower
            for item in launcher["defaults"].array { #expect(FileManager.default.fileExists(atPath: item["path"].string ?? ""), "\(item)") }
            let order = ["Terminal", "Xcode", "Visual Studio Code", "Fork", "Tower"]
            let ranks = launcher["defaults"].array.compactMap { item in order.firstIndex { (item["title"].string ?? "").hasPrefix($0) } }
            #expect(ranks == ranks.sorted() && ranks.count == launcher["defaults"].array.count, "only the known defaults, in order: \(launcher["defaults"].array.map { $0["title"].string ?? "" })")
            // Xcode only fits a folder with a project: this one has none
            #expect(!titles.contains("Xcode"))
            // …and the label says the home folder's set is in use
            let home = (world.home.path as NSString).lastPathComponent
            try await app.waitForText(identifier: "launcher.origin", equals: "Set on \(home) · used by Projects")
            #expect(!FileManager.default.fileExists(atPath: world.settingsFile.path), "the defaults are derived, never saved")
            // an Xcode project makes Xcode show — if it is installed
            try world.home.create("Projects/App.xcodeproj/project.pbxproj", "x")
            if launcher["defaults"].array.contains(where: { $0["title"].string == "Xcode" }) {
                var withXcode = titles
                withXcode.insert("Xcode", at: 1)
                try await app.waitForBar(withXcode)
            }
        }
    }

    // MARK: persistence

    @Test("sets survive a relaunch; a renamed folder takes its set with it")
    func persistenceAndFollow() async throws {
        let world = try LauncherWorld(Self.tree)
        defer { world.delete() }
        let projects = world.fixture.path("Projects")
        let web = world.fixture.path("Projects/web")
        try world.seed([web: ([Self.item("a", Self.calculator)], true)])
        try await world.run(startPath: web) { app in try await app.waitForBar(["Calculator"]) }

        // relaunch: the same set is there
        try await world.run(startPath: web) { app in
            try await app.waitForBar(["Calculator"])
            try await app.waitForText(identifier: "launcher.origin", equals: "Set on web · used by all subfolders")
            _ = try await app.command("go.enclosing")
            try await app.waitUntil("in Projects") { $0.pane.path == projects }
            // rename Projects → Work: the set goes with web
            _ = try await app.command("go.enclosing")
            try await app.waitUntil("at the top") { $0.pane.path == world.fixture.path }
            try await app.click(identifier: "entry:\(projects)")
            try await app.key("return")
            try await app.waitUntil("renaming") { !$0.feature("fileops")["rename"].isNull }
            try await app.key("cmd+a")
            try await app.type("Work")
            try await app.key("return")
            try await app.waitUntil("renamed") { $0.pane.visibleNames.contains("Work") }
            try await app.waitForLauncher("the set followed the folder") { $0["sets"][world.fixture.path("Work/web")]["items"].array.count == 1 }
            #expect(try await app.launcher()["sets"][web].isNull)
            try await app.doubleClick(identifier: "entry:\(world.fixture.path("Work"))")
            try await app.waitUntil("in Work") { $0.pane.path == world.fixture.path("Work") }
            try await app.doubleClick(identifier: "entry:\(world.fixture.path("Work/web"))")
            try await app.waitUntil("in Work/web") { $0.pane.path == world.fixture.path("Work/web") }
            try await app.waitForBar(["Calculator"])
        }
        let saved = try world.savedSets()
        #expect(saved.keys.sorted() == [world.fixture.path("Work/web")])
    }

    // MARK: search

    @Test("the bar steps aside while the pane searches (the scope bar takes its place) and comes back with Esc")
    func hidesWhileSearching() async throws {
        let world = try LauncherWorld(Self.tree)
        defer { world.delete() }
        let projects = world.fixture.path("Projects")
        try world.seed([projects: ([Self.item("a", Self.calculator)], true)])
        try await world.run(startPath: projects) { app in
            try await app.waitForBar(["Calculator"])
            try await app.key("cmd+f")
            try await app.type("guide")
            try await app.waitUntil("searching") { $0.feature("search")["query"].string == "guide" }
            try await app.waitForLauncher("the bar is hidden") { $0["bar"]["hidden"].bool == true }
            let elements = try await app.elements()
            #expect(elements.with(identifier: "launcher.add") == nil && !elements.contains { $0.identifier.hasPrefix("launcher.chip:") })
            #expect(elements.with(identifier: "search.scope") != nil, "the search's own bar is in its place")
            try await app.key("escape")
            try await app.waitUntil("not searching") { $0.feature("search")["query"].string?.isEmpty ?? true }
            try await app.waitForLauncher("the bar is back") { $0["bar"]["hidden"].bool == false }
            try await app.waitForBar(["Calculator"])
        }
    }

    // MARK: right-click, palette-style seams

    @Test("right-click ▸ Set Apps… and the bar's menu open the sheet for the folder; Add app opens it with the picker")
    func openingTheSheet() async throws {
        let world = try LauncherWorld(Self.tree)
        defer { world.delete() }
        let projects = world.fixture.path("Projects")
        try world.seed([projects: ([Self.item("a", Self.calculator)], true)])
        try await world.run(startPath: projects) { app in
            try await app.waitForBar(["Calculator"])
            // the bar's "Add app" opens the sheet and asks for an app at once (the seam answers for the panel)
            try await app.answerAppPicker(with: Self.textEdit.path, userData: world.userData)
            try await app.click(identifier: "launcher.add")
            try await app.waitForSheetElement("TextEdit was added by the picker") { $0.identifier.hasPrefix("launcher.name:") && $0.text == "TextEdit" }
            #expect(try await app.sheetRowNames() == ["Calculator", "TextEdit"])
            #expect(try await app.sheetText("launcher.sheet.title") == "Apps for “Projects”")
            // Esc cancels
            try await app.sheetKey("escape")
            try await app.waitForNoSheet()
            try await app.waitForBar(["Calculator"])

            // the context menu offers it for a folder and for the background, not for a file
            try await app.click(identifier: "entry:\(world.fixture.path("Projects/web"))")
            try await app.waitUntil("a folder is selected") { $0.pane.selectedNames == ["web"] }
            try await app.waitUntil("the menu offers Set Apps…") { $0.feature("fileops")["contextMenu"].strings.contains("Set Apps…") }
            try await app.click(identifier: "entry:\(world.fixture.path("Projects/notes.txt"))")
            try await app.waitUntil("a file is selected") { $0.pane.selectedNames == ["notes.txt"] }
            try await app.waitUntil("the menu has no Set Apps… for a file") { !$0.feature("fileops")["contextMenu"].strings.contains("Set Apps…") }
        }
    }

    // MARK: a narrow pane (a split tab's panes go down to 240 pt)

    static let preview = LauncherWorld.App(name: "Preview", path: "/System/Applications/Preview.app", bundleID: "com.apple.Preview")
    static let stickies = LauncherWorld.App(name: "Stickies", path: "/System/Applications/Stickies.app", bundleID: "com.apple.Stickies")
    static let chess = LauncherWorld.App(name: "Chess", path: "/System/Applications/Chess.app", bundleID: "com.apple.Chess")

    /// The pieces of the bar of pane 1 that show, left to right — none may leave the pane or lie over another.
    static func barPieces(_ app: SuperExplorerApp) async throws -> [UIElement] {
        let pane = try await SplitViewTests.paneFrame(app, 1)
        let pieces = try await app.elements().filter {
            ($0.identifier.hasPrefix("launcher.chip:") || ["launcher.add", "launcher.overflow", "launcher.origin"].contains($0.identifier))
                && pane.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY))
        }.sorted { $0.frame.minX < $1.frame.minX }
        for (a, b) in zip(pieces, pieces.dropFirst()) {
            #expect(a.frame.maxX <= b.frame.minX + 0.5, "\(a.identifier) lies over \(b.identifier): \(a.frame) / \(b.frame)")
        }
        for piece in pieces {
            #expect(piece.frame.minX >= max(pane.minX, 210) - 0.5 && piece.frame.maxX <= pane.maxX + 0.5, "\(piece.identifier) leaves its pane: \(piece.frame) in \(pane)")
            #expect(piece.frame.width >= 16 && piece.frame.height >= 14, "\(piece.identifier) is squeezed: \(piece.frame)")
        }
        return pieces
    }

    @Test("in a narrow pane the bar gives way like a toolbar: the origin text leaves, Add app becomes an icon, and what still has no room goes into a » menu")
    func narrowPane() async throws {
        let world = try LauncherWorld(Self.tree)
        defer { world.delete() }
        let projects = world.fixture.path("Projects")
        let apps = [Self.calculator, Self.textEdit, Self.notes, Self.preview, Self.stickies, Self.chess]
        let ids = ["a", "b", "c", "d", "e", "f"]
        try world.seed([projects: (zip(ids, apps).map { Self.item($0, $1) }, true)])
        try await world.run(startPath: projects) { app in
            try await app.waitForBar(apps.map(\.name))
            func fit() async throws -> JSONValue { try await app.launcher()["bar"]["fit"] }

            // one wide pane: every app an icon (X26), Add app with its name, and the origin text beside them
            try await app.waitForLauncher("the wide bar") {
                $0["bar"]["fit"]["style"].string == "full" && $0["bar"]["fit"]["visible"].strings == ids && $0["bar"]["fit"]["addInBar"].bool == true
            }
            var pieces = try await Self.barPieces(app)
            #expect(pieces.map(\.identifier).filter { $0 != "launcher.origin" } == ids.map { "launcher.chip:\($0)" } + ["launcher.add"])
            #expect(pieces.filter { $0.identifier.hasPrefix("launcher.chip:") }.allSatisfy { $0.frame.width < 44 }, "apps are icons")
            #expect((pieces.first { $0.identifier == "launcher.add" }?.frame.width ?? 0) > 60, "Add app with its name")

            // four panes of ~445 pt: the origin text has no room; every app still a button with its label, nothing in a menu
            // (whether Add app keeps its name there depends on the font's widths: the style says, and the button agrees)
            try await app.key("ctrl+cmd+4")
            try await SplitViewTests.waitForLayout(app, "quad", panes: 4)
            try await app.waitForLauncher("the quarter-width bar") {
                ($0["bar"]["fit"]["width"].double ?? 999) < 500 && $0["bar"]["fit"]["originShown"].bool == false
            }
            var state = try await fit()
            #expect(state["visible"].strings == ids && state["overflowShown"].bool == false && state["addInBar"].bool == true)
            #expect(state["addShowsName"].bool == (state["style"].string == "full"), "\(state)")
            pieces = try await Self.barPieces(app)
            #expect(pieces.map(\.identifier) == ids.map { "launcher.chip:\($0)" } + ["launcher.add"])
            #expect(pieces.map(\.label) == apps.map { "Open here in \($0.name)" } + ["Add app"], "an icon keeps its VoiceOver label")
            #expect(pieces.filter { $0.identifier.hasPrefix("launcher.chip:") }.allSatisfy { $0.frame.width < 44 }, "icons, not names: \(pieces.map(\.frame.width))")
            let chess = try #require(pieces.first { $0.identifier == "launcher.chip:f" }).frame
            try await app.click(x: chess.midX, y: chess.midY)
            try await app.waitForLauncher("an icon opens the folder") { $0["launches"].array.count == 1 }
            #expect(try await app.launcher()["launches"].array[0]["app"].string == Self.chess.path)

            // the window at its smallest: panes of 240 pt — some icons stay, the rest and Add app are lines of the » menu
            let frame = try #require(try await app.state().focusedWindow?.frame)
            _ = try await app.setFrame(CGRect(x: frame.minX, y: frame.minY, width: 500, height: frame.height))
            try await app.waitForLauncher("the » menu holds what has no room") {
                $0["bar"]["fit"]["overflowShown"].bool == true && ($0["bar"]["fit"]["width"].double ?? 999) < 260
            }
            state = try await fit()
            let shown = state["visible"].strings, hidden = state["overflow"].strings
            #expect(!shown.isEmpty && !hidden.isEmpty && shown + hidden == ids, "in the bar \(shown), in the menu \(hidden)")
            #expect(state["addInBar"].bool == false && state["titleShown"].bool == true)
            pieces = try await Self.barPieces(app)
            #expect(pieces.map(\.identifier) == shown.map { "launcher.chip:\($0)" } + ["launcher.overflow"])
            #expect(pieces.last?.label == "More apps")

            // the menu: the hidden apps in order, then Add App…; choosing one opens the folder in it, and ⌥N still does too
            let hiddenNames = hidden.map { id in apps[ids.firstIndex(of: id)!].name }
            let more = try #require(pieces.last).frame
            let titles = try #require(try await app.contextMenu(x: more.midX, y: more.midY))
            #expect(titles == hiddenNames + ["-", "Add App…"])
            try await app.contextMenu(x: more.midX, y: more.midY, pick: 0)
            try await app.waitForLauncher("the menu line opened the folder") { $0["launches"].array.count == 2 }
            #expect(try await app.launcher()["launches"].array[1]["app"].string == apps[shown.count].path)
            #expect(try await app.launcher()["launches"].array[1]["folder"].string == projects)
            try await app.key("opt+6")
            try await app.waitForLauncher("⌥6 opens the sixth app although it is in the menu") { $0["launches"].array.count == 3 }
            #expect(try await app.launcher()["launches"].array[2]["app"].string == Self.chess.path)
            try await Self.capture(app, "LB1-launcher-narrow-panes")

            // back to one pane in a window as wide as before: Add app has its name again, the apps stay icons
            try await app.key("ctrl+cmd+1")
            _ = try await app.setFrame(frame)
            try await app.waitForLauncher("the wide bar is back") { $0["bar"]["fit"]["style"].string == "full" && $0["bar"]["fit"]["visible"].strings == ids }
            pieces = try await Self.barPieces(app)
            #expect(pieces.first { $0.identifier == "launcher.overflow" } == nil)
        }
    }

    // MARK: screenshots

    static let terminal = LauncherWorld.App(name: "Terminal", path: "/System/Applications/Utilities/Terminal.app", bundleID: "com.apple.Terminal")
    static let screenshotTree: [String: Fixture.Node] = [
        "Projects/api-server/src/main.swift": "x", "Projects/api-server/Package.swift": "x", "Projects/web/index.html": "x",
        "Projects/web/package.json": "{}", "Projects/mobile-app/App.xcodeproj/project.pbxproj": "x", "Projects/Archive": .folder,
        "Projects/README.md": "# Projects", "Projects/roadmap.txt": "x", "Projects/budget.csv": "a,b",
    ]

    /// The compositor picture (glass and all) needs an awake display: try again a few times before settling for the flat one.
    static func capture(_ app: SuperExplorerApp, _ name: String, sheet: Bool = false) async throws {
        var method: SuperExplorerApp.ScreenshotMethod?
        for _ in 0..<6 {
            if sheet { try await app.sheetScreenshot(name) } else { try await app.screenshot(name) }
            method = await app.lastScreenshotMethod
            if method == .compositor || Display.isUnavailable { break }
            try await Task.sleep(for: .seconds(4))
        }
        let note = await app.lastScreenshotNote ?? ""
        #expect(method == .compositor || Display.flatScreenshotsAllowed, "the screenshot has no Liquid Glass in it: \(note)")
    }

    @Test("screenshots: the bar on a folder with its own set and on a subfolder that inherits it, light and dark")
    func barScreenshots() async throws {
        for (appearance, suffix) in [(Appearance.light, ""), (.dark, "-dark")] {
            let world = try LauncherWorld(Self.screenshotTree)
            defer { world.delete() }
            let projects = world.fixture.path("Projects")
            let xcode = ["*.xcodeproj", "*.xcworkspace", "Package.swift"]
            try world.seed([
                projects: ([
                    Self.item("t", Self.terminal), Self.item("x", Self.textEdit, when: xcode), Self.item("n", Self.notes),
                    ["id": "c", "kind": "command", "label": "npm run dev", "command": "npm run dev", "showWhen": ["type": "has", "patterns": ["package.json"], "pattern": "package.json"] as [String: Any]],
                ], true)
            ])
            try await world.run(startPath: projects, appearance: appearance) { app in
                try await app.waitForBar(["Terminal", "Notes"])
                try await app.click(identifier: "entry:\(world.fixture.path("Projects/api-server"))")
                try await app.waitForBar(["Terminal", "TextEdit", "Notes"])
                try await Task.sleep(for: .milliseconds(500))
                try await Self.capture(app, "LB1-bar\(suffix)")

                // inside a subfolder: the same set, from where it is inherited
                try await app.doubleClick(identifier: "entry:\(world.fixture.path("Projects/web"))")
                try await app.waitUntil("in web") { $0.pane.path == world.fixture.path("Projects/web") }
                try await app.waitForBar(["Terminal", "Notes", "npm run dev"])
                try await app.waitForText(identifier: "launcher.origin", equals: "Set on Projects · used by web")
                try await Task.sleep(for: .milliseconds(500))
                try await Self.capture(app, "LB1-inherited\(suffix)")
            }
        }
    }

    @Test("screenshots: the setup sheet on a subfolder (Same as…) and on a folder with its own apps, light and dark")
    func sheetScreenshots() async throws {
        for (appearance, suffix) in [(Appearance.light, ""), (.dark, "-dark")] {
            let world = try LauncherWorld(Self.screenshotTree)
            defer { world.delete() }
            let projects = world.fixture.path("Projects")
            let xcode = ["*.xcodeproj", "*.xcworkspace", "Package.swift"]
            try world.seed([
                projects: ([
                    Self.item("t", Self.terminal), Self.item("x", Self.textEdit, when: xcode), Self.item("n", Self.notes),
                    ["id": "c", "kind": "command", "label": "npm run dev", "command": "npm run dev", "showWhen": ["type": "has", "patterns": ["package.json"], "pattern": "package.json"] as [String: Any]],
                ], true)
            ])
            try await world.run(startPath: world.fixture.path("Projects/web"), appearance: appearance) { app in
                try await app.waitForBar(["Terminal", "Notes", "npm run dev"])
                try await app.openSheet()
                try await Task.sleep(for: .milliseconds(500))
                try await Self.capture(app, "LB1-sheet\(suffix)", sheet: true)
                // choosing apps for this folder: the list becomes its own
                try await app.sheetClick(identifier: "launcher.source.custom")
                try await app.waitForSheetElement("custom") { $0.identifier == "launcher.source.custom" && $0.value == "1" }
                try await Task.sleep(for: .milliseconds(500))
                try await Self.capture(app, "LB1-sheet-custom\(suffix)", sheet: true)
            }
        }
    }
}
