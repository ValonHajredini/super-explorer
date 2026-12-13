import E2EKit
import Foundation
import Testing

/// K2 — Settings (⌘,; Hap's E14.3): where new windows and tabs open, the default view, hidden files and which sidebar sections show.
/// Applied at once, kept across a relaunch, written only under `SE_USER_DATA`. The folder panel cannot be driven: the file
/// `<userData>/e2e-settings-pick.json` stands for what the user picked in it (none = Cancel).
@Suite("K2 · Settings")
struct K2_SettingsTests {
    static let tree: [String: Fixture.Node] = [
        "Alpha/a.txt": "a", "Target/t.txt": "t", ".secret": "x", "notes.md": "# notes",
    ]

    static func entry(_ path: String) -> String { "entry:\(path)" }

    static func makeUserData() throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp/se-ud-k2-\(UUID().uuidString.lowercased().prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func preferencesFile(_ userData: URL) -> [String: Any] {
        let url = userData.appendingPathComponent("settings/preferences.json")
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    static func pick(_ userData: URL, _ path: String) throws {
        try JSONSerialization.data(withJSONObject: ["path": path]).write(to: userData.appendingPathComponent("e2e-settings-pick.json"))
    }

    /// ⌘, and the Settings window.
    static func openSettings(_ app: SuperExplorerApp) async throws -> SuperExplorerApp.OverlayWindow {
        try await app.key("cmd+,")
        try await app.waitUntil("the Settings window is open") { $0.feature("settings")["isOpen"].bool == true }
        let number = try #require(try await app.state().feature("settings")["windowNumber"].int)
        return app.overlay(number)
    }

    /// ⌘W in the Settings window.
    static func closeSettings(_ app: SuperExplorerApp) async throws {
        let number = try #require(try await app.state().feature("settings")["windowNumber"].int)
        try await app.overlay(number).key("cmd+w")
        try await app.waitUntil("the Settings window is closed") { $0.feature("settings")["isOpen"].bool == false }
    }

    static let places = "settings.new-windows"
    static let views = "settings.default-view"

    /// What a pop-up shows.
    static func waitForChoice(_ settings: SuperExplorerApp.OverlayWindow, _ identifier: String, _ item: String) async throws {
        let deadline = Date().addingTimeInterval(5)
        while true {
            let value = try await settings.element(identifier: identifier)?.value
            if value == item { return }
            if Date() > deadline { throw E2EError.timeout("\(identifier) shows \(value ?? "nothing"), not \(item)") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// The value ("0" / "1") of the checkbox with this identifier.
    static func isOn(_ settings: SuperExplorerApp.OverlayWindow, _ identifier: String) async throws -> Bool {
        let element = try await settings.elements().first { $0.identifier == identifier && $0.role == "AXCheckBox" }
        return try #require(element, "no checkbox \(identifier)").value == "1"
    }

    static func sidebarIDs(_ app: SuperExplorerApp) async throws -> Set<String> {
        Set(try await app.elements().map(\.identifier).filter { $0.hasPrefix("sidebar") || $0.hasPrefix("dropstack") })
    }

    static func waitForSidebar(_ app: SuperExplorerApp, _ description: String, _ predicate: (Set<String>) -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while true {
            let ids = try await sidebarIDs(app)
            if predicate(ids) { return }
            if Date() > deadline { throw E2EError.timeout("\(description): \(ids.sorted())") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    static func waitForTabs(_ app: SuperExplorerApp, _ count: Int) async throws {
        try await app.waitUntil("\(count) tabs") { $0.focusedWindow?.tabs.count == count }
    }

    static func closeTab(_ app: SuperExplorerApp, leaving count: Int) async throws {
        try await app.key("cmd+w")
        try await waitForTabs(app, count)
    }

    @Test("⌘, sets where new windows and tabs open, the view, hidden files and the sidebar — at once, and after a relaunch")
    func settingsApplyAndPersist() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        let userData = try Self.makeUserData()
        defer { fx.delete(); home.delete(); try? FileManager.default.removeItem(at: userData) }
        // a tagged file, so the Tags section has a row
        var values = URLResourceValues()
        values.tagNames = ["Red"]
        var notes = URL(fileURLWithPath: fx.path("notes.md"))
        try notes.setResourceValues(values)
        let env = ["SE_SPOTLIGHT_ROOT": fx.path]
        let target = fx.path("Target")

        let first = try await SuperExplorerApp.launch(startPath: fx.path, home: home.path, userData: userData.path, env: env)
        do {
            // as before there were settings: a new tab is the current folder, as a list; hidden files are hidden
            try await first.key("cmd+t")
            try await Self.waitForTabs(first, 2)
            try await first.waitUntil("the new tab is on the current folder") { $0.pane.path == fx.path && $0.pane.viewMode == "list" }
            #expect(try await first.state().pane.visibleNames.contains(".secret") == false)
            try await Self.closeTab(first, leaving: 1)
            try await Self.waitForSidebar(first, "every section is there") {
                $0.isSuperset(of: ["sidebar.header:favorites", "sidebar.header:locations", "sidebar.header:tags", "dropstack.card"])
            }

            // ⌘, — the system's Settings window, with its two panes
            var settings = try await Self.openSettings(first)
            #expect(try await first.state().otherWindows.contains("Settings"))
            try await settings.waitForElement(identifier: "toolbar.general")
            try await settings.waitForElement(identifier: "toolbar.sidebar")
            try await Self.waitForChoice(settings, Self.places, "Current folder")
            try await Self.waitForChoice(settings, Self.views, "Same as current")
            // pop-ups as Finder's: the places, then "Other…"; the views after "Same as current"
            #expect(try await settings.popUp(identifier: Self.places) == ["Current folder", "Home folder", "-", "Other…"])
            #expect(try await settings.popUp(identifier: Self.views) == ["Same as current", "-", "Icons", "List", "Columns", "Gallery"])
            #expect(try await Self.isOn(settings, "settings.show-hidden") == false)

            // a chosen folder, "Other…" as in Finder
            try Self.pick(userData, target)
            try await settings.popUp(identifier: Self.places, pick: "Other…")
            try await first.waitUntil("Target is the folder") {
                $0.feature("settings")["folder"].string == target && $0.feature("settings")["newWindows"].string == "folder"
            }
            try await Self.waitForChoice(settings, Self.places, "Target")
            #expect(try await first.state().feature("settings")["folderAsks"].int == 1)
            #expect(try await settings.popUp(identifier: Self.places) == ["Current folder", "Home folder", "Target", "-", "Other…"])
            try await Self.closeSettings(first)

            try await first.key("cmd+t")
            try await Self.waitForTabs(first, 2)
            try await first.waitUntil("⌘T opens Target") { $0.pane.path == target }
            try await Self.closeTab(first, leaving: 1)
            try await first.key("cmd+n")
            try await first.waitUntil("⌘N opens Target") { $0.windows.count == 2 && $0.pane.path == target }
            try await first.key("cmd+shift+w")
            try await first.waitUntil("one window again") { $0.windows.count == 1 && $0.pane.path == fx.path }

            // Home
            settings = try await Self.openSettings(first)
            try await settings.popUp(identifier: Self.places, pick: "Home folder")
            try await first.waitUntil("Home") { $0.feature("settings")["newWindows"].string == "home" }
            try await Self.closeSettings(first)
            try await first.key("cmd+t")
            try await Self.waitForTabs(first, 2)
            try await first.waitUntil("⌘T opens home") { $0.pane.path == home.path }
            try await Self.closeTab(first, leaving: 1)

            // …and back to the folder picked before: no second question
            settings = try await Self.openSettings(first)
            try await settings.popUp(identifier: Self.places, pick: "Target")  // the folder chosen before has its own line
            try await first.waitUntil("the folder again") { $0.feature("settings")["newWindows"].string == "folder" }
            #expect(try await first.state().feature("settings")["folderAsks"].int == 1)

            // default view: Icons — the tab that is open stays a list
            try await settings.popUp(identifier: Self.views, pick: "Icons")
            try await first.waitUntil("Icons is the default") { $0.feature("settings")["defaultView"].string == "icon" }
            #expect(try await first.state().pane.viewMode == "list")
            try await Self.closeSettings(first)
            try await first.key("cmd+t")
            try await Self.waitForTabs(first, 2)
            try await first.waitUntil("a new tab of Target as icons") { $0.pane.path == target && $0.pane.viewMode == "icon" }
            try await first.key("cmd+shift+[")
            try await first.waitUntil("the first tab is still a list") { $0.pane.path == fx.path && $0.pane.viewMode == "list" }

            // hidden files: every pane at once
            settings = try await Self.openSettings(first)
            try await settings.click(identifier: "settings.show-hidden")
            try await first.waitUntil("every pane shows hidden files") { state in
                state.windows.allSatisfy { w in w.tabs.allSatisfy { t in t.panes.allSatisfy(\.showHidden) } }
            }
            try await first.waitUntil(".secret is in the list") { $0.pane.visibleNames.contains(".secret") }
            try await settings.screenshot("K2-settings-general")

            // the sidebar: Drop Stack, Tags and Locations off, at once; Favorites stays
            try await settings.click(identifier: "toolbar.sidebar")
            try await settings.waitForElement(identifier: "settings.sidebar.tags")
            for name in ["dropstack", "groups", "locations", "tags"] {
                #expect(try await Self.isOn(settings, "settings.sidebar.\(name)"), "\(name) starts on")
            }
            try await settings.click(identifier: "settings.sidebar.tags")
            try await Self.waitForSidebar(first, "Tags is gone") { !$0.contains("sidebar.header:tags") }
            try await settings.click(identifier: "settings.sidebar.dropstack")
            try await Self.waitForSidebar(first, "the Drop Stack is gone") { !$0.contains("dropstack.card") }
            try await settings.click(identifier: "settings.sidebar.locations")
            try await Self.waitForSidebar(first, "Locations is gone") { !$0.contains("sidebar.header:locations") }
            #expect(try await Self.sidebarIDs(first).contains("sidebar.header:favorites"))
            #expect(try await first.menu(["View", "Show Drop Stack"], perform: false).found, "the View menu says the same")
            // each comes back when ticked again
            try await settings.click(identifier: "settings.sidebar.locations")
            try await Self.waitForSidebar(first, "Locations is back") { $0.contains("sidebar.header:locations") }
            try await settings.screenshot("K2-settings-sidebar")
            try await Self.closeSettings(first)
            await first.quit()
        } catch {
            await first.quit()
            throw error
        }

        // on disk, under the test's own folder
        let saved = Self.preferencesFile(userData)
        #expect(saved["newWindows"] as? String == "folder")
        #expect(saved["folder"] as? String == target)
        #expect(saved["defaultView"] as? String == "icon")
        #expect(saved["showHidden"] as? Bool == true)
        #expect(saved["hiddenSections"] as? [String] == ["tags"])

        let second = try await SuperExplorerApp.launch(startPath: fx.path, home: home.path, userData: userData.path, env: env)
        do {
            try await second.waitUntil("both tabs are back") { $0.focusedWindow?.tabs.count == 2 }
            try await Self.waitForSidebar(second, "the sidebar is as it was left") {
                $0.contains("sidebar.header:favorites") && $0.contains("sidebar.header:locations")
                    && !$0.contains("sidebar.header:tags") && !$0.contains("dropstack.card")
            }
            let settings = try await Self.openSettings(second)
            try await Self.waitForChoice(settings, Self.places, "Target")
            try await Self.waitForChoice(settings, Self.views, "Icons")
            #expect(try await Self.isOn(settings, "settings.show-hidden"))
            try await Self.closeSettings(second)

            // the first ⌘T already follows the settings
            try await second.key("cmd+t")
            try await Self.waitForTabs(second, 3)
            try await second.waitUntil("Target, as icons, hidden files shown") {
                $0.pane.path == target && $0.pane.viewMode == "icon" && $0.pane.showHidden
            }

            // with no window at all, File ▸ New Window does too
            for left in [2, 1] { try await Self.closeTab(second, leaving: left) }
            try await second.key("cmd+w")
            try await second.waitUntil("no window") { $0.windows.isEmpty }
            // ⌘W still closes Settings with no browser window behind it
            try await second.menu(["Super Explorer", "Settings…"])
            try await second.waitUntil("Settings is open") { $0.feature("settings")["isOpen"].bool == true }
            try await Self.closeSettings(second)
            try await second.menu(["File", "New Window"])
            try await second.waitUntil("a new window on Target, as icons, hidden files shown") {
                $0.windows.count == 1 && $0.pane.path == target && $0.pane.viewMode == "icon" && $0.pane.showHidden
            }
            await second.quit()
        } catch {
            await second.quit()
            throw error
        }
    }

    @Test("a cancelled folder panel changes nothing; a chosen folder that is gone gives way to the current one; a renamed one is followed")
    func chosenFolderCancelledGoneAndRenamed() async throws {
        let fx = try Fixture.make(Self.tree)
        let elsewhere = try Fixture.make(["Gone/g.txt": "g"])
        let userData = try Self.makeUserData()
        defer { fx.delete(); elsewhere.delete(); try? FileManager.default.removeItem(at: userData) }
        let gone = elsewhere.path("Gone")

        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path, appearance: .dark) { app in
            var settings = try await Self.openSettings(app)
            // no pick file = Cancel: the pop-up goes back to the choice in effect
            try await settings.popUp(identifier: Self.places, pick: "Other…")
            try await app.waitUntil("the panel was asked for") { $0.feature("settings")["folderAsks"].int == 1 }
            #expect(try await app.state().feature("settings")["newWindows"].string == "current")
            try await Self.waitForChoice(settings, Self.places, "Current folder")

            try Self.pick(userData, gone)
            try await settings.popUp(identifier: Self.places, pick: "Other…")
            try await app.waitUntil("Gone is chosen") { $0.feature("settings")["folder"].string == gone }
            #expect(try await settings.element(identifier: "settings.folder-gone") == nil)
            try await Self.closeSettings(app)

            try await app.key("cmd+t")
            try await Self.waitForTabs(app, 2)
            try await app.waitUntil("Gone opens") { $0.pane.path == gone }
            try await Self.closeTab(app, leaving: 1)

            // it vanishes: ⌘T opens the current folder and says why
            try elsewhere.remove("Gone")
            try await app.key("cmd+t")
            try await Self.waitForTabs(app, 2)
            try await app.waitUntil("the current folder instead") { $0.pane.path == fx.path }
            try await app.waitForText(identifier: "vanished.notice", equals: "“Gone” is gone. Opened the current folder instead.")
            settings = try await Self.openSettings(app)
            try await settings.waitForElement(identifier: "settings.folder-gone")
            try await settings.screenshot("K2-settings-folder-gone-dark")
            try await Self.closeSettings(app)
            try await Self.closeTab(app, leaving: 1)
            // a new window says it as well
            try await app.key("cmd+n")
            try await app.waitUntil("a window on the current folder") { $0.windows.count == 2 && $0.pane.path == fx.path }
            try await app.waitForText(identifier: "vanished.notice", equals: "“Gone” is gone. Opened the current folder instead.")
            try await app.key("cmd+shift+w")
            try await app.waitUntil("one window again") { $0.windows.count == 1 }

            // it is back: so is the setting
            try elsewhere.mkdir("Gone")
            try await app.key("cmd+t")
            try await Self.waitForTabs(app, 2)
            try await app.waitUntil("Gone opens again") { $0.pane.path == gone }
            try await Self.closeTab(app, leaving: 1)

            // renamed in the app: the setting follows
            try Self.pick(userData, fx.path("Target"))
            settings = try await Self.openSettings(app)
            try await settings.popUp(identifier: Self.places, pick: "Other…")
            try await app.waitUntil("Target is chosen") { $0.feature("settings")["folder"].string == fx.path("Target") }
            try await Self.closeSettings(app)
            try await app.click(identifier: Self.entry(fx.path("Target")))
            try await app.waitUntil("Target is selected") { $0.pane.selectedNames == ["Target"] }
            try await app.key("return")
            try await app.type("Renamed")
            try await app.key("return")
            try await app.waitUntil("the setting follows") { $0.feature("settings")["folder"].string == fx.path("Renamed") }
            try await app.key("cmd+t")
            try await Self.waitForTabs(app, 2)
            try await app.waitUntil("⌘T opens the renamed folder") { $0.pane.path == fx.path("Renamed") }
        }
    }
}
