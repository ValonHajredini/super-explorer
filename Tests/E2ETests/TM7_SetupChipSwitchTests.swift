import CoreGraphics
import E2EKit
import Foundation
import Testing

/// TM7 — A chip whose setup is already open just switches to its tab: no question, the setup's terminal has the keyboard afterwards.
/// A chip whose setup is open nowhere still asks; "Open in New Tab" in the chip's menu opens a setup that is open already a second time.
@Suite("TM7 · A setup chip that is already open switches to its tab", .serialized)
struct SetupChipSwitchE2ETests {
    typealias T = TerminalPaneE2ETests
    typealias P = TerminalSetupsE2ETests

    static let env = T.env

    /// The shells of the tab at (`window`, `tab`) that have the keyboard (the first responder of the window in front is their screen).
    static func focusedShells(_ app: SuperExplorerApp, window: Int, tab: Int) async throws -> [JSONValue] {
        try await P.shells(app, window: window, tab: tab).filter { $0["focused"].bool == true }
    }

    // MARK: same window

    @Test("In the same window: the click shows the setup's tab at once, with no question, and its terminal has the keyboard")
    func sameWindow() async throws {
        let home = try P.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, env: Self.env) { app in
            try await P.arrange(app)
            let id = try await P.save(app)
            let questionBefore = try await P.question(app)
            try await app.key("cmd+t")
            try await app.waitUntil("a plain tab shows") { $0.windows[0].tabs.count == 2 && $0.windows[0].tabs[1].isActive }
            #expect(try await Self.focusedShells(app, window: 0, tab: 0).isEmpty, "the terminal is behind the plain tab")

            try await app.click(identifier: "terminal-setup:\(id)")
            try await app.waitUntil("the setup's tab shows") { $0.windows[0].tabs[0].isActive }
            try await app.waitUntil("its terminal has the keyboard") { state in
                state.feature("terminal")["terminals"].array.contains { $0["focused"].bool == true }
            }
            #expect(try await app.state().tabCount == 2, "no second copy was made")
            try await app.waitForNoSheet()
            #expect(try await P.question(app)["kind"].string == questionBefore["kind"].string, "nothing was asked")
            #expect(try await P.question(app)["title"].string == questionBefore["title"].string)
        }
    }

    // MARK: another window

    @Test("In another window: that window comes to the front with the setup's tab showing, with no question")
    func otherWindow() async throws {
        let home = try P.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, env: Self.env) { app in
            try await P.arrange(app)
            let id = try await P.save(app)
            let questionBefore = try await P.question(app)
            // a second tab in the first window hides the setup, and a window of its own is in front
            try await app.key("cmd+t")
            try await app.waitUntil("a plain tab shows") { $0.windows[0].tabs.count == 2 && $0.windows[0].tabs[1].isActive }
            try await app.key("cmd+n")
            try await app.waitUntil("a second window in front") { $0.windows.count == 2 && $0.focusedWindow?.index == 1 }
            try await app.waitUntil("the chip in the second window") { state in
                state.feature("terminalSetups")["strip"]["chips"].array.contains { $0["id"].string == id }
            }

            try await app.click(identifier: "terminal-setup:\(id)", window: 1)
            try await app.waitUntil("the first window is in front with the setup's tab showing") { state in
                state.focusedWindow?.index == 0 && state.windows[0].tabs[0].isActive && state.windows[0].tabs[0].json["setupID"].string == id
            }
            try await app.waitUntil("its terminal has the keyboard") { state in
                state.feature("terminal")["terminals"].array.contains { $0["focused"].bool == true }
            }
            try await app.waitForNoSheet()
            let state = try await app.state()
            #expect(state.windows.count == 2 && state.tabCount == 3, "nothing was opened")
            #expect(try await P.question(app)["title"].string == questionBefore["title"].string, "nothing was asked")
            #expect(try await P.question(app)["kind"].string == "save")
        }
    }

    // MARK: more than one copy

    @Test("Open in New Tab in the chip's menu opens it a second time; a click then prefers the copy in the clicked window")
    func severalCopies() async throws {
        let home = try P.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, env: Self.env) { app in
            try await P.arrange(app)
            let id = try await P.save(app)
            let chip = "terminal-setup:\(id)"
            try await app.key("cmd+n")
            try await app.waitUntil("a second window in front") { $0.windows.count == 2 && $0.focusedWindow?.index == 1 }
            try await app.waitUntil("the chip in the second window") { state in
                state.feature("terminalSetups")["strip"]["chips"].array.contains { $0["id"].string == id }
            }
            // the menu line is on every chip, and opens a copy in THIS window although the setup is open elsewhere
            #expect(try await app.contextMenu(identifier: chip)?.first == "Open in New Tab")
            try await app.contextMenu(identifier: chip, pick: 0)
            try await app.waitUntil("a copy in the second window") { state in
                state.windows[1].tabs.count == 2 && state.windows[1].tabs.contains { $0.json["setupID"].string == id }
            }
            #expect(try await P.item(app, named: "mybenpapi")["openCount"].int == 2)
            // the plain tab of the second window shows again; the click goes to the copy in THIS window, not to the first window
            try await app.waitUntil("the second window's tabs") { $0.windows[1].tabs.count == 2 }
            let plain = try await app.state().windows[1].tabs.firstIndex { $0.json["setupID"].string != id } ?? 0
            try await app.click(identifier: "tab:\(plain)", window: 1)
            try await app.waitUntil("the plain tab shows") { $0.windows[1].tabs[plain].isActive }
            try await app.click(identifier: chip, window: 1)
            try await app.waitUntil("the copy in the second window shows") { state in
                state.focusedWindow?.index == 1 && state.windows[1].tabs.first { $0.isActive }?.json["setupID"].string == id
            }
            #expect(try await app.state().tabCount == 3)
        }
    }

    // MARK: not open

    @Test("A chip whose setup is open nowhere still asks, and the » menu's lines behave like chips")
    func notOpenStillAsks() async throws {
        let home = try P.makeHome()
        let userData = try N2_TabsAndWindowsTests.makeUserData()
        defer { home.delete(); try? FileManager.default.removeItem(at: userData) }
        let names = (1...8).map { "Project number \($0)" }
        try P.seed(userData, names: names, folder: home.path("Projects/mybenpapi"))
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, userData: userData.path, env: Self.env) { app in
            try await app.setFrame(CGRect(x: 40, y: 40, width: 1100, height: 800))
            try await app.key("ctrl+`")
            try await T.waitForPrompt(app, "mybenpapi")
            try await app.key("ctrl+cmd+1")
            try await app.key("ctrl+cmd+2")
            try await app.waitUntil("two panes") { $0.feature("split")["paneCount"].int == 2 }
            let id = try await P.save(app, as: "this one")
            try await app.waitUntil("the strip is laid out") { $0.feature("terminalSetups")["strip"]["overflow"].array.count > 0 }

            // a chip that is open nowhere asks
            let strip = try await P.stripReport(app)
            let shown = try #require(strip["visible"].strings.first { $0 != id })
            try await app.click(identifier: "terminal-setup:\(shown)")
            _ = try await app.waitForSheetElement(timeout: 8, "the question") { $0.identifier == "terminal-setup.open-tab" }
            #expect(try await P.question(app)["kind"].string == "open")
            try await app.click(identifier: "terminal-setup.cancel")
            try await app.waitForNoSheet()

            // a » line is a chip's click: open the tab behind the » as a second tab, then the line of THIS tab's own setup is a no-op
            try await app.contextMenu(identifier: "terminal-setup.overflow", pick: 0)
            _ = try await app.waitForSheetElement(timeout: 8, "the question") { $0.identifier == "terminal-setup.open-tab" }
            try await app.click(identifier: "terminal-setup.open-tab")
            try await app.waitForNoSheet()
            try await app.waitUntil("a second tab") { $0.windows[0].tabs.count == 2 }
            // now that setup is open in the other tab: the » line goes there with no question
            try await app.click(identifier: "tab:0")
            try await app.waitUntil("the first tab shows") { $0.windows[0].tabs[0].isActive }
            let openedID = try await app.state().windows[0].tabs[1].json["setupID"].string ?? ""
            #expect(openedID.hasPrefix("seed-"))
            try await app.waitUntil("the strip lists it") { $0.feature("terminalSetups")["strip"]["chips"].array.contains { $0["id"].string == openedID } }
            let hidden = try await P.stripReport(app)["overflow"].strings
            if hidden.contains(openedID), let at = hidden.firstIndex(of: openedID) {
                try await app.contextMenu(identifier: "terminal-setup.overflow", pick: at)
            } else {
                try await app.click(identifier: "terminal-setup:\(openedID)")
            }
            try await app.waitUntil("the other tab shows with no question") { $0.windows[0].tabs[1].isActive }
            try await app.waitForNoSheet()
            #expect(try await app.state().tabCount == 2)
        }
    }

    // MARK: screenshots

    @Test("screenshots", arguments: [E2EKit.Appearance.light, .dark])
    func screenshots(_ appearance: E2EKit.Appearance) async throws {
        let home = try P.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, appearance: appearance, env: Self.env) { app in
            try await P.arrange(app)
            let id = try await P.save(app)
            try await app.key("cmd+t")
            try await app.waitUntil("a plain tab shows") { $0.windows[0].tabs.count == 2 && $0.windows[0].tabs[1].isActive }
            try await app.click(identifier: "terminal-setup:\(id)")
            try await app.waitUntil("the setup's tab shows, its terminal has the keyboard") { state in
                state.windows[0].tabs[0].isActive && state.feature("terminal")["terminals"].array.contains { $0["focused"].bool == true }
            }
            try await SplitViewTests.shot(app, appearance == .light ? "TM7-chip-switches" : "TM7-chip-switches-dark")
        }
    }
}
