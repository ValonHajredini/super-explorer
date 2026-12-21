import E2EKit
import Foundation
import Testing

@Suite("TB4 · A new tab opens on the Desktop, as the last tab")
struct NewTabTests {
    static let tree: [String: Fixture.Node] = ["Alpha/a.txt": "a", "Beta/b.txt": "b", "notes.md": "# n"]
    /// The settings decide, as in the real app (E2EKit keeps other tests' new tabs in their fixture).
    static let env = ["SE_NEW_TABS": ""]

    @Test("+ and ⌘T from the first of three tabs: the new tab is on the Desktop, last, and showing; Open in New Tab stays beside its tab")
    func desktopAndLast() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        let desktop = home.path("Desktop")

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, env: Self.env) { app in
            func expectTabs(_ paths: [String], active: Int, _ what: String) async throws {
                try await app.waitUntil(what) { state in
                    guard let window = state.focusedWindow else { return false }
                    return window.tabs.map { $0.activePane?.path ?? "" } == paths && window.activeTab?.index == active
                }
            }
            try await app.click(identifier: "tab.new-button")
            try await expectTabs([fx.path, desktop], active: 1, "+ opens the Desktop")

            // from the FIRST tab: still last, and it is the one that shows
            try await app.click(identifier: "tab:0")
            try await expectTabs([fx.path, desktop], active: 0, "the first tab shows")
            try await app.click(identifier: "tab.new-button")
            try await expectTabs([fx.path, desktop, desktop], active: 2, "+ from the first tab: last, and showing")
            try await app.waitForElement("the third tab") { $0.identifier == "tab:2" }
            try await app.screenshot("TB4-new-tab-on-desktop")

            try await app.click(identifier: "tab:0")
            try await expectTabs([fx.path, desktop, desktop], active: 0, "the first tab shows again")
            try await app.key("cmd+t")
            try await expectTabs([fx.path, desktop, desktop, desktop], active: 3, "⌘T does the same")

            // a folder opened by name goes beside the tab it came from
            try await app.click(identifier: "tab:0")
            try await expectTabs([fx.path, desktop, desktop, desktop], active: 0, "back in the first tab")
            try await app.click(identifier: "entry:\(fx.path("Alpha"))")
            try await app.waitUntil("Alpha is selected") { $0.pane.selectedNames == ["Alpha"] }
            #expect(try await app.command("file.open-in-new-tab"))
            try await expectTabs([fx.path, fx.path("Alpha"), desktop, desktop, desktop], active: 1, "Open in New Tab stays beside")
        }
    }

    @Test("Settings ▸ New tabs open: another place is used at once; a Desktop that is gone gives way to the current folder")
    func settingAndGone() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, env: Self.env) { app in
            try home.remove("Desktop")
            try await app.click(identifier: "tab.new-button")
            try await app.waitUntil("the current folder instead") { $0.focusedWindow?.tabs.count == 2 && $0.pane.path == fx.path }
            try await app.waitForText(identifier: "vanished.notice", equals: "“Desktop” is gone. Opened the current folder instead.")

            try await app.menu(["Super Explorer", "Settings…"])
            try await app.waitUntil("Settings is open") { $0.feature("settings")["isOpen"].bool == true }
            let settings = app.overlay(try #require(try await app.state().feature("settings")["windowNumber"].int))
            try await settings.waitForElement(identifier: "settings.new-tabs")
            #expect(
                try await settings.popUp(identifier: "settings.new-tabs")
                    == ["Desktop", "Current folder", "Home folder", "-", "Same as new windows"])
            try await settings.screenshot("TB4-settings-new-tabs")
            try await settings.popUp(identifier: "settings.new-tabs", pick: "Home folder")
            try await app.waitUntil("Home is chosen") { $0.feature("settings")["newTabs"].string == "home" }
            try await settings.key("cmd+w")
            try await app.waitUntil("Settings is closed") { $0.feature("settings")["isOpen"].bool == false }

            try await app.click(identifier: "tab.new-button")
            try await app.waitUntil("a tab on home") { $0.focusedWindow?.tabs.count == 3 && $0.pane.path == home.path }
        }
    }
}
