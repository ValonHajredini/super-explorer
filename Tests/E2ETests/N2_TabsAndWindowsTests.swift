import E2EKit
import Foundation
import Testing

/// N2 — Tabs and windows that come back. Every test launches the real `dist/Super Explorer.app` and drives it through the
/// in-process test driver. A tab is a native window tab (`NSWindow` tabbing): `state.windows[i]` is a visible window (a tab
/// group), `.tabs` its tabs in tab-bar order, `.activeTab` the one showing.
@Suite("N2 · Tabs and windows that come back")
struct N2_TabsAndWindowsTests {
    static let tree: [String: Fixture.Node] = [
        "Alpha/a1.txt": "a1", "Alpha/a2.txt": "a2", "Alpha/Deep/d.txt": "d",
        "Beta/b.txt": "b", "Gamma": .folder, "notes.md": "# notes", ".secret": "hidden",
    ]

    static func entry(_ fx: Fixture, _ rel: String) -> String { "entry:\(fx.path(rel))" }

    /// `<userData>/settings/session.json` as a JSON object (nil while it does not exist).
    static func sessionFile(_ userData: URL) -> [String: Any]? {
        let url = userData.appendingPathComponent("settings/session.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Is there a real menu line at this path? (The driver throws for a line that does not exist.)
    static func menuLineExists(_ app: SuperExplorerApp, _ path: [String]) async -> Bool {
        (try? await app.menu(path, perform: false))?.found ?? false
    }

    static func makeUserData() throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp/se-ud-n2-\(UUID().uuidString.lowercased().prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Poll the session file until `predicate` holds for it (it is written ~0.35 s after a change).
    static func waitForSession(
        _ userData: URL, timeout: TimeInterval = 6, _ description: String, _ predicate: ([String: Any]) -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let file = sessionFile(userData), predicate(file) { return }
            if Date() > deadline { throw E2EError.timeout("the session file: \(description)") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    static func sessionWindows(_ file: [String: Any]) -> [[String: Any]] { file["windows"] as? [[String: Any]] ?? [] }
    static func sessionTabs(_ window: [String: Any]) -> [[String: Any]] { window["tabs"] as? [[String: Any]] ?? [] }
    static func sessionPath(_ tab: [String: Any]) -> String? { ((tab["panes"] as? [[String: Any]])?.first)?["path"] as? String }

    // MARK: ⌘T, ⌘W, switching

    @Test("⌘T opens a native tab on the current folder; each tab keeps its own history, selection and settings")
    func tabsKeepTheirOwnState() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            // tab 0: select a file
            try await app.click(identifier: Self.entry(fx, "notes.md"))
            try await app.waitUntil("notes.md is selected") { $0.pane.selectedNames == ["notes.md"] }

            // ⌘T goes through the real File ▸ New Tab line and opens a tab on the same folder, right after this one
            let via = try await app.key("cmd+t")
            #expect(via == "menu")
            try await app.waitUntil("a second tab") { $0.windows.count == 1 && $0.windows[0].tabs.count == 2 }
            var window = try #require(try await app.state().focusedWindow)
            #expect(window.tabs.map(\.isActive) == [false, true], "the new tab shows")
            #expect(window.tabBarVisible, "two tabs: the system tab bar shows")
            let fresh = try #require(window.tabs[1].activePane)
            #expect(fresh.path == fx.path && !fresh.canGoBack, "a new tab starts on the current folder with no history")
            #expect(fresh.selection.isEmpty, "…and no selection")

            // tab 1: walk down two folders, come back up (Deep stays selected), show hidden files
            try await app.doubleClick(identifier: Self.entry(fx, "Alpha"))
            try await app.waitUntil("tab 1 is in Alpha") { $0.pane.path == fx.path("Alpha") }
            try await app.doubleClick(identifier: Self.entry(fx, "Alpha/Deep"))
            try await app.waitUntil("tab 1 is in Deep") { $0.pane.path == fx.path("Alpha/Deep") }
            try await app.key("cmd+up")
            try await app.waitUntil("Deep is selected in Alpha") { $0.pane.path == fx.path("Alpha") && $0.pane.selectedNames == ["Deep"] }
            try await app.key("cmd+shift+.")
            try await app.waitUntil("tab 1 shows hidden files") { $0.pane.showHidden }

            // ⇧⌘[ goes to the previous tab: tab 0 is exactly as we left it
            try await app.key("cmd+shift+[")
            try await app.waitUntil("tab 0 shows") { $0.focusedWindow?.activeTab?.index == 0 }
            window = try #require(try await app.state().focusedWindow)
            let first = try #require(window.tabs[0].activePane)
            #expect(first.path == fx.path && first.selectedNames == ["notes.md"] && !first.canGoBack && !first.showHidden)
            #expect(window.tabs[0].title == fx.name && window.title == fx.name, "the tab and window title is the folder name")
            let second = try #require(window.tabs[1].activePane)
            #expect(second.path == fx.path("Alpha") && second.selectedNames == ["Deep"] && second.canGoBack && second.showHidden)
            #expect(window.tabs[1].title == "Alpha")

            // ⇧⌘] goes to the next one — as a real keyboard reports it ("}", the shifted character) as well; ⌃Tab / ⌃⇧Tab
            // switch too, and all of them wrap around
            #expect(try await app.key("cmd+shift+}") == "router")
            try await app.waitUntil("tab 1 shows") { $0.focusedWindow?.activeTab?.index == 1 }
            #expect(try await app.key("cmd+shift+{") == "router")
            try await app.waitUntil("tab 0 shows again") { $0.focusedWindow?.activeTab?.index == 0 }
            try await app.key("cmd+shift+]")
            try await app.waitUntil("tab 1 shows once more") { $0.focusedWindow?.activeTab?.index == 1 }
            try await app.key("ctrl+tab")
            try await app.waitUntil("⌃Tab wraps to tab 0") { $0.focusedWindow?.activeTab?.index == 0 }
            try await app.key("ctrl+shift+tab")
            try await app.waitUntil("⌃⇧Tab wraps to tab 1") { $0.focusedWindow?.activeTab?.index == 1 }
            try await app.key("cmd+shift+]")
            try await app.waitUntil("⇧⌘] wraps to tab 0") { $0.focusedWindow?.activeTab?.index == 0 }

            // a new tab copies the view settings of the one it was opened from
            try await app.key("cmd+shift+]")
            try await app.waitUntil("tab 1 shows again") { $0.focusedWindow?.activeTab?.index == 1 }
            try await app.key("cmd+t")
            try await app.waitUntil("a third tab, after tab 1") { $0.focusedWindow?.tabs.count == 3 && $0.focusedWindow?.activeTab?.index == 2 }
            window = try #require(try await app.state().focusedWindow)
            #expect(window.tabTitles == [fx.name, "Alpha", "Alpha"])
            #expect(window.tabs[2].activePane?.showHidden == true, "a new tab looks like the one it was opened from")

            // …and opens right after the one you are in, not at the end of the bar
            try await app.key("cmd+shift+]")  // wraps to tab 0
            try await app.waitUntil("tab 0 shows") { $0.focusedWindow?.activeTab?.index == 0 }
            try await app.key("cmd+t")
            try await app.waitUntil("a fourth tab, right after tab 0") { $0.focusedWindow?.tabs.count == 4 && $0.focusedWindow?.activeTab?.index == 1 }
            window = try #require(try await app.state().focusedWindow)
            #expect(window.tabTitles == [fx.name, fx.name, "Alpha", "Alpha"], "the new tab is second: \(window.tabTitles)")
            #expect(window.tabs[1].activePane?.path == fx.path && window.tabs[1].activePane?.showHidden == false)
        }
    }

    @Test("dragging a tab to another place in the bar is saved, and the order comes back")
    func tabOrderIsSavedAndRestored() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        let userData = try Self.makeUserData()
        defer { fx.delete(); home.delete(); try? FileManager.default.removeItem(at: userData) }

        let first = try await SuperExplorerApp.launch(startPath: fx.path, home: home.path, userData: userData.path)
        do {
            try await first.key("cmd+t")
            try await first.doubleClick(identifier: Self.entry(fx, "Alpha"))
            try await first.key("cmd+t")
            try await first.key("cmd+up")
            try await first.doubleClick(identifier: Self.entry(fx, "Beta"))
            try await first.waitUntil("three tabs: root, Alpha, Beta") { $0.focusedWindow?.tabTitles == [fx.name, "Alpha", "Beta"] }
            try await Self.waitForSession(userData, "tabs: root, Alpha, Beta") { Self.sessionTabs(Self.sessionWindows($0)[0]).compactMap(Self.sessionPath) == [fx.path, fx.path("Alpha"), fx.path("Beta")] }

            // the first tab moves to the end of the bar while Beta keeps showing: the session file notices without any other event
            // (no key, move or resize — only the tab bar changed)
            try await first.moveTab(to: 2, tab: 0)
            try await first.waitUntil("the bar reads Alpha, Beta, root") { $0.focusedWindow?.tabTitles == ["Alpha", "Beta", fx.name] }
            try await Self.waitForSession(userData, "tabs: Alpha, Beta, root") {
                Self.sessionTabs(Self.sessionWindows($0)[0]).compactMap(Self.sessionPath) == [fx.path("Alpha"), fx.path("Beta"), fx.path]
            }
        } catch {
            await first.quit()
            throw error
        }
        await first.quit()

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData.path) { app in
            let window = try #require(try await app.state().focusedWindow)
            #expect(window.tabTitles == ["Alpha", "Beta", fx.name] && window.activeTab?.index == 1, "the bar is as it was left: \(window.tabTitles)")
        }
    }

    @Test("⌘W closes the tab (the menu says so), the last tab's ⌘W closes the window and the app stays")
    func closingTabsAndTheLastWindow() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            // one tab: ⌘W is "Close Window"
            #expect(await Self.menuLineExists(app, ["File", "Close Window"]))
            #expect(await Self.menuLineExists(app, ["File", "Close Tab"]) == false)
            try await app.key("cmd+t")
            try await app.waitUntil("two tabs") { $0.focusedWindow?.tabs.count == 2 }
            try await app.doubleClick(identifier: Self.entry(fx, "Beta"))
            try await app.waitUntil("tab 1 is in Beta") { $0.pane.path == fx.path("Beta") }
            // two tabs: ⌘W is "Close Tab" and ⇧⌘W "Close Window" appears
            #expect(await Self.menuLineExists(app, ["File", "Close Tab"]))

            try await app.key("cmd+w")
            try await app.waitUntil("one tab left") { $0.focusedWindow?.tabs.count == 1 }
            var window = try #require(try await app.state().focusedWindow)
            #expect(window.tabs[0].activePane?.path == fx.path, "the tab that was closed was the one in Beta")
            #expect(!window.tabBarVisible, "one tab: the tab bar goes away by itself")
            #expect(await Self.menuLineExists(app, ["File", "Close Tab"]) == false, "…and so does the Close Tab line")

            // the only tab: ⌘W closes the window; the app keeps running with no window (like Finder)
            try await app.key("cmd+w")
            try await app.waitUntil("no window is left") { $0.windows.isEmpty }
            // File ▸ New Window works with no window open
            let opened = try await app.menu(["File", "New Window"])
            #expect(opened.performed)
            try await app.waitUntil("a window again") { $0.windows.count == 1 }
            window = try #require(try await app.state().focusedWindow)
            #expect(window.tabs.count == 1)
        }
    }

    // MARK: windows

    @Test("⌘N opens a window on the active folder with its own tabs; ⇧⌘W closes a window with all its tabs")
    func newWindowAndCloseWindow() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            try await app.doubleClick(identifier: Self.entry(fx, "Alpha"))
            try await app.waitUntil("in Alpha") { $0.pane.path == fx.path("Alpha") }
            let before = try #require(try await app.state().focusedWindow).frame

            #expect(try await app.key("cmd+n") == "menu")
            try await app.waitUntil("a second window") { $0.windows.count == 2 }
            var state = try await app.state()
            #expect(state.windows[1].isFocused && !state.windows[0].isFocused, "the new window is the focused one")
            #expect(state.windows[1].tabs.count == 1 && state.windows[1].tabs[0].activePane?.path == fx.path("Alpha"), "on the folder you were in")
            let after = state.windows[1].frame
            #expect(after.size == before.size, "same size as the window it came from")
            #expect(after.minX == before.minX + 22 && after.maxY == before.maxY - 22, "cascaded down and to the right")

            // windows do not share anything: go into Deep in the new window, window 0 stays in Alpha
            try await app.doubleClick(identifier: Self.entry(fx, "Alpha/Deep"))
            try await app.waitUntil("window 1 is in Deep") { $0.windows[1].activeTab?.activePane?.path == fx.path("Alpha/Deep") }
            state = try await app.state()
            #expect(state.windows[0].activeTab?.activePane?.path == fx.path("Alpha"))

            // tabs belong to their window: ⌘T in window 1 does not add one to window 0
            try await app.key("cmd+t")
            try await app.waitUntil("window 1 has two tabs") { $0.windows[1].tabs.count == 2 }
            #expect(try await app.state().windows[0].tabs.count == 1)
            try await app.key("cmd+t")
            try await app.waitUntil("window 1 has three tabs") { $0.windows[1].tabs.count == 3 }
            #expect(try await app.menu(["File", "Close Window"], perform: false).found, "⇧⌘W has its own line while there are tabs")

            // ⇧⌘W closes the window with every tab in it
            try await app.key("cmd+shift+w")
            try await app.waitUntil("window 1 is gone") { $0.windows.count == 1 }
            state = try await app.state()
            #expect(state.windows[0].tabs.count == 1 && state.windows[0].isFocused)
            #expect(state.tabCount == 1, "no tab of the closed window is left over")
        }
    }

    @Test("the tab bar's + button opens a tab on the folder of the tab you are in")
    func plusButtonOfTheTabBar() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            try await app.doubleClick(identifier: Self.entry(fx, "Beta"))
            try await app.waitUntil("in Beta") { $0.pane.path == fx.path("Beta") }
            try await app.key("cmd+t")  // two tabs: now the tab bar (and its + button) is there
            try await app.waitUntil("two tabs") { $0.focusedWindow?.tabs.count == 2 }
            let window = try #require(try await app.state().focusedWindow)
            // the system's "+" sits at the right end of the tab bar, just under the toolbar (window coordinates, top-left origin)
            try await app.click(x: window.width - 14, y: 66)
            try await app.waitUntil("a third tab, from the + button") { $0.focusedWindow?.tabs.count == 3 }
            let after = try #require(try await app.state().focusedWindow)
            #expect(after.activeTab?.index == 2 && after.activeTab?.activePane?.path == fx.path("Beta"))
        }
    }

    // MARK: opening a folder in a tab or a window

    @Test("⌘-double-click a folder opens it in a new tab; a plain double-click still goes in")
    func commandDoubleClickOpensATab() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            try await app.doubleClick(identifier: Self.entry(fx, "Beta"), modifiers: [.cmd])
            try await app.waitUntil("a new tab on Beta") { $0.focusedWindow?.tabs.count == 2 }
            var window = try #require(try await app.state().focusedWindow)
            #expect(window.activeTab?.index == 1 && window.activeTab?.activePane?.path == fx.path("Beta"), "the new tab shows the folder")
            #expect(window.tabs[0].activePane?.path == fx.path, "the tab you were in did not move")

            // back in tab 0, a plain double-click goes into the folder in place
            try await app.key("cmd+shift+[")
            try await app.waitUntil("tab 0 shows") { $0.focusedWindow?.activeTab?.index == 0 }
            try await app.doubleClick(identifier: Self.entry(fx, "Gamma"))
            try await app.waitUntil("tab 0 is in Gamma") { $0.focusedWindow?.tabs[0].activePane?.path == fx.path("Gamma") }
            window = try #require(try await app.state().focusedWindow)
            #expect(window.tabs.count == 2)

            // ⌘-double-click a file is a plain open (the default app), no tab
            try await app.key("cmd+up")
            try await app.waitUntil("back in the fixture") { $0.pane.path == fx.path }
            try await app.doubleClick(identifier: Self.entry(fx, "notes.md"), modifiers: [.cmd])
            try await app.waitUntil("notes.md was opened") { $0.opened == [fx.path("notes.md")] }
            #expect(try await app.state().focusedWindow?.tabs.count == 2)
        }
    }

    @Test("Open in New Tab / Open in New Window: the commands other stories call")
    func openInNewTabAndWindowCommands() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            // nothing selected, or only files: not available
            #expect(try await app.command("file.open-in-new-tab") == false)
            try await app.click(identifier: Self.entry(fx, "notes.md"))
            try await app.waitUntil("a file is selected") { $0.pane.selectedNames == ["notes.md"] }
            #expect(try await app.command("file.open-in-new-tab") == false)

            // two folders selected: one tab each, in selection order, the last one showing
            try await app.click(identifier: Self.entry(fx, "Alpha"))
            try await app.click(identifier: Self.entry(fx, "Gamma"), modifiers: [.cmd])
            try await app.waitUntil("two folders are selected") { $0.pane.selectedNames.sorted() == ["Alpha", "Gamma"] }
            #expect(try await app.command("file.open-in-new-tab"))
            try await app.waitUntil("two new tabs") { $0.focusedWindow?.tabs.count == 3 }
            var window = try #require(try await app.state().focusedWindow)
            #expect(window.tabTitles == [fx.name, "Alpha", "Gamma"] && window.activeTab?.index == 2)

            try await app.key("cmd+shift+[")
            try await app.key("cmd+shift+[")
            try await app.waitUntil("tab 0 shows") { $0.focusedWindow?.activeTab?.index == 0 }
            #expect(try await app.command("file.open-in-new-window"))
            try await app.waitUntil("two new windows") { $0.windows.count == 3 }
            let state = try await app.state()
            #expect(Set(state.windows.dropFirst().compactMap { $0.activeTab?.activePane?.path }) == [fx.path("Alpha"), fx.path("Gamma")])
            window = state.windows[0]
            #expect(window.tabs.count == 3, "the first window keeps its tabs")
        }
    }

    // MARK: the system's own tab commands

    @Test("Window ▸ Move Tab to New Window and Merge All Windows are the system's, a lone window has no tab bar, and the session follows")
    func systemTabMenus() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        let userData = try Self.makeUserData()
        defer { fx.delete(); home.delete(); try? FileManager.default.removeItem(at: userData) }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData.path) { app in
            // a window with one tab shows no tab bar (Finder neither): no tab of its own in the accessibility tree
            func tabBarTabs() async throws -> [String] {
                try await app.elements().filter { $0.role == "AXRadioButton" && $0.label == fx.name }.map(\.label)
            }
            #expect(try await tabBarTabs().isEmpty, "no tab bar on a lone window")
            // the system's tab lines are there; with one tab there is nothing to move or show. (A test never performs Show / Hide
            // Tab Bar: AppKit keeps that choice in the developer's REAL defaults — a second tab shows the bar anyway.)
            for line in [["View", "Show Tab Bar"], ["View", "Show All Tabs"], ["Window", "Move Tab to New Window"], ["Window", "Merge All Windows"]] {
                #expect(await Self.menuLineExists(app, line), "\(line.joined(separator: " ▸ ")) is in the menu bar")
            }
            // …in the system's order (Finder, Safari, TextEdit): Show Previous Tab, Show Next Tab, Move Tab to New Window, Merge All Windows
            let windowMenu = try #require(try await app.state().menu("Window")).items.map(\.title)
            let tabLines = ["Show Previous Tab", "Show Next Tab", "Move Tab to New Window", "Merge All Windows"]
            #expect(windowMenu.filter(tabLines.contains) == tabLines, "the Window menu's tab lines: \(windowMenu)")
            #expect(try await app.menu(["Window", "Move Tab to New Window"], perform: false).enabled == false)
            #expect(try await app.menu(["Window", "Merge All Windows"], perform: false).enabled == false, "one window: nothing to merge")

            try await app.key("cmd+t")
            try await app.doubleClick(identifier: Self.entry(fx, "Alpha"))
            try await app.key("cmd+t")
            try await app.waitUntil("three tabs, the last one in Alpha") { $0.focusedWindow?.tabs.count == 3 }
            try await Self.waitForSession(userData, "one window with three tabs") {
                Self.sessionWindows($0).count == 1 && Self.sessionTabs(Self.sessionWindows($0)[0]).count == 3
            }

            // with tabs the lines are live, and the tab bar shows by itself
            #expect(try await app.menu(["Window", "Move Tab to New Window"], perform: false).enabled)
            _ = try await app.waitForElement("the tab bar") { $0.role == "AXRadioButton" && $0.label == fx.name }

            // Move Tab to New Window: the showing tab (Alpha) becomes a window of its own
            #expect(try await app.menu(["Window", "Move Tab to New Window"]).performed)
            try await app.waitUntil("two windows") { $0.windows.count == 2 }
            var state = try await app.state()
            #expect(state.windows.map(\.tabs.count).sorted() == [1, 2])
            try await Self.waitForSession(userData, "two windows (tab order and grouping follow the tab bar)") {
                Self.sessionWindows($0).map { Self.sessionTabs($0).count }.sorted() == [1, 2]
            }

            // Merge All Windows: back to one window with all three tabs
            #expect(try await app.menu(["Window", "Merge All Windows"], perform: false).enabled, "two windows can merge")
            #expect(try await app.menu(["Window", "Merge All Windows"]).performed)
            try await app.waitUntil("one window with three tabs") { $0.windows.count == 1 && $0.windows[0].tabs.count == 3 }
            try await Self.waitForSession(userData, "one window again") {
                Self.sessionWindows($0).count == 1 && Self.sessionTabs(Self.sessionWindows($0)[0]).count == 3
            }
            state = try await app.state()
            #expect(state.tabCount == 3)
        }
    }

    // MARK: coming back

    @Test("quit and relaunch: every window and tab is back with folder, history, selection, view, sort, size and place")
    func everythingComesBackAfterARelaunch() async throws {
        let fx = try Fixture.make(Self.tree)
        let elsewhere = try Fixture.make(["Other/o.txt": "o"], prefix: "se-fixture")
        let home = try Fixture.makeHome()
        let userData = try Self.makeUserData()
        defer { fx.delete(); elsewhere.delete(); home.delete(); try? FileManager.default.removeItem(at: userData) }

        // ---- first run: window 0 with three tabs, window 1 resized and moved
        let first = try await SuperExplorerApp.launch(startPath: fx.path, home: home.path, userData: userData.path)
        var frames: [CGRect] = []
        var titles: [[String]] = []
        var wanted = CGRect.zero
        do {
            try await first.click(identifier: Self.entry(fx, "notes.md"))
            try await first.waitUntil("notes.md is selected") { $0.pane.selectedNames == ["notes.md"] }

            try await first.key("cmd+t")                                       // tab 1: Alpha, Deep, back up, hidden files on
            try await first.doubleClick(identifier: Self.entry(fx, "Alpha"))
            try await first.doubleClick(identifier: Self.entry(fx, "Alpha/Deep"))
            try await first.waitUntil("tab 1 is in Deep") { $0.pane.path == fx.path("Alpha/Deep") }
            try await first.key("cmd+up")
            try await first.key("cmd+shift+.")
            try await first.waitUntil("tab 1 is set up") { $0.pane.selectedNames == ["Deep"] && $0.pane.showHidden }

            try await first.key("cmd+t")                                       // tab 2: a copy of tab 1's folder, one deeper
            try await first.doubleClick(identifier: Self.entry(fx, "Alpha/Deep"))
            try await first.waitUntil("tab 2 is in Deep") { $0.focusedWindow?.activeTab?.index == 2 && $0.pane.path == fx.path("Alpha/Deep") }
            try await first.key("cmd+shift+[")                                 // …and go back to tab 1: it is the one that shows
            try await first.waitUntil("tab 1 shows") { $0.focusedWindow?.activeTab?.index == 1 }

            try await first.key("cmd+n")                                       // window 1 on Alpha, then Beta
            try await first.waitUntil("window 1") { $0.windows.count == 2 }
            try await first.key("cmd+up")
            try await first.doubleClick(identifier: Self.entry(fx, "Beta"))
            try await first.waitUntil("window 1 is in Beta") { $0.windows[1].activeTab?.activePane?.path == fx.path("Beta") }
            try await first.click(identifier: Self.entry(fx, "Beta/b.txt"))
            try await first.waitUntil("b.txt is selected") { $0.pane.selectedNames == ["b.txt"] }
            let screen = try #require(try await first.state().screens.first)
            wanted = CGRect(x: screen.minX + 80, y: screen.minY + 60, width: 900, height: 560)
            try await first.setFrame(wanted, window: 1)

            // the session file follows the changes by itself, before anything quits
            try await Self.waitForSession(userData, "two windows, the second one resized") {
                let windows = Self.sessionWindows($0)
                return windows.count == 2 && (windows.last?["frame"] as? [String: Any])?["width"] as? Double == 900
            }
            let state = try await first.state()
            frames = state.windows.map(\.frame)
            titles = state.windows.map(\.tabTitles)
            #expect(state.windows[0].tabs.count == 3 && state.windows[1].tabs.count == 1)
        } catch {
            await first.quit()
            throw error
        }
        await first.quit()

        // ---- second run: a different start folder — the saved session wins
        let second = try await SuperExplorerApp.launch(startPath: elsewhere.path, home: home.path, userData: userData.path)
        do {
            let state = try await second.state()
            #expect(state.windows.count == 2, "both windows are back")
            // the windows come back in the same stacking: the one that was in front is still the focused one
            let ordered = state.windows
            #expect(ordered.map(\.tabTitles).sorted { $0.count > $1.count } == titles.sorted { $0.count > $1.count })
            let big = try #require(ordered.first { $0.tabs.count == 3 })
            #expect(big.tabTitles == [fx.name, "Alpha", "Deep"] || big.tabTitles == titles[0], "tab order is kept: \(big.tabTitles) vs \(titles)")
            #expect(big.activeTab?.index == 1, "the tab that was showing shows")
            #expect(big.tabBarVisible)
            #expect(big.isRestorable == false, "AppKit's own restoration is off: nothing is restored twice")

            let tab0 = try #require(big.tabs[0].activePane)
            #expect(tab0.path == fx.path && tab0.selectedNames == ["notes.md"] && !tab0.showHidden)
            let tab1 = try #require(big.tabs[1].activePane)
            #expect(tab1.path == fx.path("Alpha") && tab1.selectedNames == ["Deep"] && tab1.showHidden && tab1.canGoBack, "folder, selection, view flags and history")
            #expect(tab1.viewMode == "list")
            let tab2 = try #require(big.tabs[2].activePane)
            #expect(tab2.path == fx.path("Alpha/Deep"))

            let small = try #require(ordered.first { $0.tabs.count == 1 })
            #expect(small.activeTab?.activePane?.path == fx.path("Beta"))
            #expect(small.activeTab?.activePane?.selectedNames == ["b.txt"])
            #expect(abs(small.frame.width - 900) < 1 && abs(small.frame.height - 560) < 1, "size is back: \(small.frame)")
            #expect(abs(small.frame.minX - wanted.minX) < 1 && abs(small.frame.minY - wanted.minY) < 1, "place is back: \(small.frame)")
            #expect(frames.count == 2)
            #expect(small.isFocused && !big.isFocused, "the window that was in front is in front again")

            // every restored tab's toolbar follows ITS history (tab 1 showing: Back on; tab 0 has none; tab 2 has some)
            try await second.waitUntil("the restored list is loaded") { $0.windows.allSatisfy { w in w.tabs.allSatisfy { $0.panes.allSatisfy { $0.loadState == "loaded" } } } }
            func backEnabled() async throws -> Bool? {
                try await second.elements(window: big.index).with(identifier: "toolbar.go.back")?.enabled
            }
            #expect(try await backEnabled() == true)
            try await second.key("cmd+shift+[", window: big.index)
            try await second.waitUntil("tab 0 shows") { $0.windows[big.index].activeTab?.index == 0 }
            #expect(try await backEnabled() == false, "tab 0 never went anywhere: nothing to go back to")
            try await second.key("cmd+shift+[", window: big.index)  // wraps to tab 2
            try await second.waitUntil("tab 2 shows") { $0.windows[big.index].activeTab?.index == 2 }
            #expect(try await backEnabled() == true)
            try await second.key("cmd+shift+]", window: big.index)
            try await second.key("cmd+shift+]", window: big.index)  // tab 0, tab 1 again: the one that was showing
            try await second.waitUntil("tab 1 shows") { $0.windows[big.index].activeTab?.index == 1 }
            try await second.screenshot("N2-tabs-restored", window: big.index)
        } catch {
            await second.quit()
            throw error
        }
        await second.quit()
    }

    @Test("a frame on an unplugged display lands on a visible screen; a folder that is gone reopens at its nearest parent")
    func vanishedDisplayAndFolder() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        let userData = try Self.makeUserData()
        defer { fx.delete(); home.delete(); try? FileManager.default.removeItem(at: userData) }

        func pane(_ path: String, history: [String]? = nil, index: Int = 0, selection: [String] = []) -> [String: Any] {
            ["path": path, "history": history ?? [path], "historyIndex": index, "selection": selection, "viewMode": "list",
             "sort": ["key": "name", "ascending": true], "showHidden": false]
        }
        func tab(_ panes: [String: Any]...) -> [String: Any] { ["layout": "single", "activePane": 0, "panes": panes] }
        // a window on a display 90000 points to the right (nothing is there), and one far below every screen
        let session: [String: Any] = [
            "version": 1,
            "windows": [
                [
                    "frame": ["x": 90000, "y": 300, "width": 1000, "height": 640], "isFullScreen": false, "selectedTab": 0,
                    "tabs": [
                        tab(pane(fx.path("Alpha/Deep/gone/deeper"), history: [fx.path("Beta"), fx.path("Alpha/Deep/gone/deeper")], index: 1, selection: [fx.path("Alpha/Deep/gone/deeper/x")])),
                        tab(pane(fx.path("Beta"), selection: [fx.path("Beta/b.txt")])),
                    ],
                ],
                [
                    "frame": ["x": 100, "y": -5000, "width": 900, "height": 600], "isFullScreen": false, "selectedTab": 0,
                    "tabs": [tab(pane(fx.path("Gamma")))],
                ],
            ],
        ]
        try FileManager.default.createDirectory(at: userData.appendingPathComponent("settings"), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: session).write(to: userData.appendingPathComponent("settings/session.json"))

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData.path) { app in
            let state = try await app.state()
            #expect(state.windows.count == 2)
            let screens = state.screens
            #expect(!screens.isEmpty)
            for window in state.windows {
                #expect(window.onScreen, "window \(window.index) is on a connected display: \(window.frame) vs \(screens)")
                #expect(screens.contains { $0.contains(CGPoint(x: window.frame.midX, y: window.frame.maxY - 20)) }, "its title bar is reachable")
            }
            // AppKit would only nudge a lost window to the nearest edge: ours is centred on the main screen (same size, the
            // second one cascaded down and to the right of the first), so it is plainly in view
            let main = try #require(screens.first)
            let centred = state.windows.first { $0.tabs.count == 2 }!.frame
            #expect(abs(centred.midX - main.midX) < 1 && abs(centred.midY - main.midY) < 1, "centred on the main screen: \(centred) in \(main)")
            #expect(centred.width == 1000 && centred.height == 640, "keeps its size")
            let cascaded = state.windows.first { $0.tabs.count == 1 }!.frame
            #expect(abs(cascaded.midX - (main.midX + 22)) < 1 && abs(cascaded.midY - (main.midY - 22)) < 1, "the second one is cascaded: \(cascaded)")

            let one = try #require(state.windows.first { $0.tabs.count == 2 })
            let gone = try #require(one.tabs[0].activePane)
            #expect(gone.path == fx.path("Alpha/Deep"), "…/gone/deeper does not exist: the nearest folder that does is Deep (\(gone.path))")
            #expect(gone.selection.isEmpty, "a selection in a folder that is gone is dropped")
            #expect(gone.history == [fx.path("Beta"), fx.path("Alpha/Deep")], "history keeps the entries that still exist")
            #expect(one.tabs[1].activePane?.path == fx.path("Beta") && one.tabs[1].activePane?.selectedNames == ["b.txt"])
        }
    }

    @Test("a folder on a disk that is no longer connected reopens at home, not at the list of disks")
    func folderOnAMissingDiskReopensAtHome() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        let volumes = try Fixture.make(["Backup/Old": .folder], prefix: "se-vol")
        let userData = try Self.makeUserData()
        defer { fx.delete(); home.delete(); volumes.delete(); try? FileManager.default.removeItem(at: userData) }

        // two tabs: one deep on "Stick" (not mounted any more; it had been reached from the fixture), one in a folder that is gone
        // on "Backup" (still mounted). An older build's file: no sort, view, selection or full-screen keys — it still restores.
        let stick = volumes.path("Stick/Photos/2024")
        let session: [String: Any] = [
            "version": 1,
            "windows": [
                [
                    "frame": ["x": 200, "y": 200, "width": 900, "height": 600], "selectedTab": 0,
                    "tabs": [
                        ["panes": [["path": stick, "history": [fx.path, volumes.path("Stick"), stick], "historyIndex": 2]]],
                        ["panes": [["path": volumes.path("Backup/Old/gone")]]],
                    ],
                ]
            ],
        ]
        try FileManager.default.createDirectory(at: userData.appendingPathComponent("settings"), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: session).write(to: userData.appendingPathComponent("settings/session.json"))

        try await SuperExplorerApp.withApp(
            startPath: fx.path, home: home.path, userData: userData.path, env: ["SE_VOLUMES_DIR": volumes.path]
        ) { app in
            try await app.waitUntil("the tab that was on the missing disk is at home") {
                $0.windows.count == 1 && $0.windows[0].tabs.count == 2 && $0.windows[0].tabs[0].activePane?.path == home.path
            }
            let window = try #require(try await app.state().windows.first)
            let lost = try #require(window.tabs[0].activePane)
            #expect(lost.history == [fx.path, home.path] && lost.canGoBack && !lost.canGoForward, "Back never leads onto the missing disk: \(lost.history)")
            #expect(window.tabs[1].activePane?.path == volumes.path("Backup/Old"), "a disk that is there: the nearest folder on it")
        }
    }

    @Test("the red close button closes every tab; when that was the last window, all of its tabs come back")
    func theLastWindowComesBackWholeAfterItsCloseButton() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        let userData = try Self.makeUserData()
        defer { fx.delete(); home.delete(); try? FileManager.default.removeItem(at: userData) }

        /// The window's own close button (the leftmost of the three title-bar buttons).
        func closeButton(_ app: SuperExplorerApp, window: Int) async throws -> CGPoint {
            let buttons = try await app.elements(window: window).filter {
                $0.role == "AXButton" && $0.identifier.isEmpty && $0.label.isEmpty && $0.frame.minY < 30 && $0.frame.width < 20
            }
            let close = try #require(buttons.min { $0.frame.minX < $1.frame.minX }, "the title bar's buttons")
            return CGPoint(x: close.frame.midX, y: close.frame.midY)
        }

        let first = try await SuperExplorerApp.launch(startPath: fx.path, home: home.path, userData: userData.path)
        do {
            // window 0: three tabs (the fixture, Alpha, Beta), Alpha showing; window 1: one tab in Gamma
            try await first.key("cmd+t")
            try await first.doubleClick(identifier: Self.entry(fx, "Alpha"))
            try await first.waitUntil("tab 1 is in Alpha") { $0.pane.path == fx.path("Alpha") }
            try await first.key("cmd+t")
            try await first.key("cmd+up")
            try await first.doubleClick(identifier: Self.entry(fx, "Beta"))
            try await first.waitUntil("tab 2 is in Beta") { $0.pane.path == fx.path("Beta") }
            try await first.key("cmd+shift+[")
            try await first.waitUntil("Alpha shows") { $0.focusedWindow?.activeTab?.index == 1 }
            try await first.key("cmd+n")
            try await first.waitUntil("a second window") { $0.windows.count == 2 && $0.focusedWindow?.tabs.count == 1 }
            try await first.doubleClick(identifier: Self.entry(fx, "Alpha/Deep"))
            try await first.waitUntil("the second window is in Deep") { $0.pane.path == fx.path("Alpha/Deep") }
            try await Self.waitForSession(userData, "two windows") { Self.sessionWindows($0).count == 2 }

            // the one-tab window first: closed by the user, it stays closed
            var state = try await first.state()
            let lone = try #require(state.windows.first { $0.tabs.count == 1 })
            var point = try await closeButton(first, window: lone.index)
            try await first.click(x: point.x, y: point.y, window: lone.index)
            try await first.waitUntil("one window left") { $0.windows.count == 1 }

            // then, at once, the three-tab window by its red button: every tab closes
            state = try await first.state()
            #expect(state.windows[0].tabs.count == 3)
            point = try await closeButton(first, window: 0)
            try await first.click(x: point.x, y: point.y, window: 0)
            try await first.waitUntil("no window is left") { $0.windows.isEmpty && $0.tabCount == 0 }
            let file = try #require(Self.sessionFile(userData))
            #expect(
                Self.sessionWindows(file).map { Self.sessionTabs($0).compactMap(Self.sessionPath) } == [[fx.path, fx.path("Alpha"), fx.path("Beta")]],
                "the file keeps the last window whole — not its last tab alone, and not the window closed before it")
        } catch {
            await first.quit()
            throw error
        }
        await first.quit()

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData.path) { app in
            let state = try await app.state()
            #expect(state.windows.count == 1)
            #expect(state.windows.first?.tabTitles == [fx.name, "Alpha", "Beta"], "all three tabs, in order")
            #expect(state.windows.first?.activeTab?.index == 1, "…and the one that was showing shows")
        }
    }

    @Test("with \"Prefer tabs when opening documents: Always\", saved windows still come back as the windows they were")
    func savedWindowsStayWindowsWhenTheSystemPrefersTabs() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        let userData = try Self.makeUserData()
        defer { fx.delete(); home.delete(); try? FileManager.default.removeItem(at: userData) }

        let first = try await SuperExplorerApp.launch(startPath: fx.path, home: home.path, userData: userData.path)
        do {
            try await first.key("cmd+t")
            try await first.key("cmd+n")
            try await first.waitUntil("two windows") { $0.windows.count == 2 }
            try await first.doubleClick(identifier: Self.entry(fx, "Beta"))
            try await first.waitUntil("the second window is in Beta") { $0.pane.path == fx.path("Beta") }
            try await Self.waitForSession(userData, "two windows, two tabs and one") {
                Self.sessionWindows($0).map { Self.sessionTabs($0).count } == [2, 1]
            }
        } catch {
            await first.quit()
            throw error
        }
        await first.quit()

        // the setting is the system's (System Settings ▸ Desktop & Dock); the argument domain sets it for this launch only
        try await SuperExplorerApp.withApp(
            startPath: fx.path, home: home.path, userData: userData.path, env: ["-AppleWindowTabbingMode": "always"]
        ) { app in
            let state = try await app.state()
            #expect(state.windows.map(\.tabs.count) == [2, 1], "two windows, not one window with three tabs: \(state.windows.map(\.tabTitles))")
            #expect(state.focusedWindow?.tabs.count == 1 && state.pane.path == fx.path("Beta"), "the window that was in front is in front")
        }
    }

    @Test("a damaged or newer session file is ignored: the app opens its normal first window")
    func unreadableSessionFiles() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        for (label, content) in [
            ("not json", "{ this is not json"),
            ("a newer version", #"{"version": 99, "windows": [{"frame": {"x":0,"y":0,"width":800,"height":600}, "isFullScreen": false, "selectedTab": 0, "tabs": [{"layout":"single","activePane":0,"panes":[{"path":"/tmp","history":["/tmp"],"historyIndex":0,"selection":[],"viewMode":"list","sort":{"key":"name","ascending":true},"showHidden":false}]}]}]}"#),
            ("no windows", #"{"version": 1, "windows": []}"#),
            ("a window without tabs", #"{"version": 1, "windows": [{"frame": {"x":0,"y":0,"width":800,"height":600}, "isFullScreen": false, "selectedTab": 0, "tabs": []}]}"#),
        ] {
            let userData = try Self.makeUserData()
            defer { try? FileManager.default.removeItem(at: userData) }
            try FileManager.default.createDirectory(at: userData.appendingPathComponent("settings"), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: userData.appendingPathComponent("settings/session.json"))
            try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData.path) { app in
                let state = try await app.state()
                #expect(state.windows.count == 1 && state.pane.path == fx.path, "\(label): one window on the start folder")
            }
        }
    }

    @Test("closing the last window and quitting: the next launch brings that window back")
    func lastClosedWindowComesBack() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        let userData = try Self.makeUserData()
        defer { fx.delete(); home.delete(); try? FileManager.default.removeItem(at: userData) }

        let first = try await SuperExplorerApp.launch(startPath: fx.path, home: home.path, userData: userData.path)
        do {
            try await first.key("cmd+t")
            try await first.doubleClick(identifier: Self.entry(fx, "Beta"))
            try await first.waitUntil("tab 1 is in Beta") { $0.pane.path == fx.path("Beta") }
            try await first.key("cmd+shift+w")  // the whole (last) window, both tabs
            try await first.waitUntil("no window is left") { $0.windows.isEmpty }
        } catch {
            await first.quit()
            throw error
        }
        await first.quit()

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData.path) { app in
            let state = try await app.state()
            #expect(state.windows.count == 1 && state.windows[0].tabs.count == 2, "the window and both of its tabs")
            #expect(state.windows[0].tabs[1].activePane?.path == fx.path("Beta"))
        }
    }

    /// Opt-in: entering full screen switches the display to a new Space for a moment, which a routine `make e2e` (run by several
    /// people and agents at once) must not do to whoever is using the Mac. Run it with `SE_E2E_FULLSCREEN=1`.
    @Test(
        "full screen comes back (opt-in: SE_E2E_FULLSCREEN=1)",
        .enabled(if: ProcessInfo.processInfo.environment["SE_E2E_FULLSCREEN"] == "1"))
    func fullScreenComesBack() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        let userData = try Self.makeUserData()
        defer { fx.delete(); home.delete(); try? FileManager.default.removeItem(at: userData) }

        var normalFrame = CGRect.zero
        let first = try await SuperExplorerApp.launch(startPath: fx.path, home: home.path, userData: userData.path)
        do {
            try await first.key("cmd+t")
            try await first.doubleClick(identifier: Self.entry(fx, "Beta"))
            try await first.waitUntil("tab 1 is in Beta") { $0.pane.path == fx.path("Beta") }
            normalFrame = try #require(try await first.state().focusedWindow).frame
            #expect(try await first.menu(["View", "Enter Full Screen"]).performed)
            try await first.waitUntil(timeout: 15, "the window is full screen") { $0.focusedWindow?.isFullScreen == true && $0.focusedWindow?.isChangingFullScreen == false }
            try await Self.waitForSession(userData, "the window is saved as full screen, with its normal frame") {
                let window = Self.sessionWindows($0).first
                let frame = window?["frame"] as? [String: Any]
                return window?["isFullScreen"] as? Bool == true && frame?["width"] as? Double == normalFrame.width
            }
        } catch {
            await first.quit()
            throw error
        }
        await first.quit()

        let second = try await SuperExplorerApp.launch(startPath: fx.path, home: home.path, userData: userData.path)
        do {
            try await second.waitUntil(timeout: 15, "the restored window is full screen") { $0.focusedWindow?.isFullScreen == true && $0.focusedWindow?.isChangingFullScreen == false }
            let window = try #require(try await second.state().focusedWindow)
            #expect(window.tabs.count == 2 && window.activeTab?.activePane?.path == fx.path("Beta"), "both tabs came back inside it")
            // leaving full screen goes back to the frame the window had before
            #expect(try await second.menu(["View", "Exit Full Screen"]).performed, "the View menu reads Exit Full Screen: it really is")
            try await second.waitUntil(timeout: 15, "the window left full screen") { $0.focusedWindow?.isFullScreen == false && $0.focusedWindow?.isChangingFullScreen == false }
            let back = try #require(try await second.state().focusedWindow).frame
            #expect(abs(back.width - normalFrame.width) < 2 && abs(back.height - normalFrame.height) < 2, "frame \(back) vs \(normalFrame)")
        } catch {
            await second.quit()
            throw error
        }
        await second.quit()
    }

    // MARK: pictures

    @Test("light mode: three tabs in the system tab bar")
    func tabBarLight() async throws { try await screenshot(.light, name: "N2-tabs-windows") }

    @Test("dark mode: the same window, dark")
    func tabBarDark() async throws { try await screenshot(.dark, name: "N2-tabs-windows-dark") }

    private func screenshot(_ appearance: Appearance, name: String) async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, appearance: appearance) { app in
            try await app.key("cmd+t")
            try await app.doubleClick(identifier: Self.entry(fx, "Alpha"))
            try await app.waitUntil("tab 1 is in Alpha") { $0.pane.path == fx.path("Alpha") }
            try await app.key("cmd+t")
            try await app.key("cmd+up")
            try await app.doubleClick(identifier: Self.entry(fx, "Beta"))
            try await app.waitUntil("tab 2 is in Beta") { $0.pane.path == fx.path("Beta") }
            try await app.waitUntil("everything is loaded") { $0.pane.loadState == "loaded" && $0.pane.visibleNames == ["b.txt"] }
            try await app.screenshot(name)
        }
    }
}
