import CoreGraphics
import E2EKit
import Foundation
import Testing

/// TM8 — A saved terminal setup remembers its splits: the shells, where each one is, and where the dividers are. The setup is brought back
/// from its chip, after a relaunch, and "Update Setup" saves a changed arrangement again.
@Suite("TM8 · A saved setup remembers its splits", .serialized)
struct SetupSplitsE2ETests {
    typealias T = TerminalPaneE2ETests
    typealias P = TerminalSetupsE2ETests
    typealias S = TerminalSplitE2ETests

    static let env = T.env

    /// What a tab's terminal looks like: the tree's dividers (axis + share, pre-order) and each shell's folder name, in reading order.
    struct Layout: Equatable, CustomStringConvertible {
        var shares: [String]
        var folders: [String]
        var description: String { "shares \(shares) folders \(folders)" }
    }

    static func shares(_ tree: JSONValue) -> [String] {
        guard tree["axis"].string != nil else { return [] }
        return ["\(tree["axis"].string ?? "")=\(Int(((tree["share"].double ?? 0) * 100).rounded()))"] + shares(tree["first"]) + shares(tree["second"])
    }

    /// The layout of the tab at (`window`, `tab`).
    static func layout(_ app: SuperExplorerApp, window: Int = 0, tab: Int = 0) async throws -> Layout {
        let state = try await app.state()
        let panes = Set(state.windows[window].tabs[tab].panes.map { $0.json["id"].string ?? "" })
        let terminal = state.feature("terminal")
        let split = terminal["splits"].array.first { panes.contains($0["pane"].string ?? "") } ?? .null
        let folders = terminal["terminals"].array.filter { panes.contains($0["paneID"].string ?? "") }.map {
            ($0["folder"].string ?? "").split(separator: "/").last.map(String.init) ?? ""
        }
        return Layout(shares: shares(split["tree"]), folders: folders)
    }

    /// The owner's example, with each shell in a folder of its own and the dividers moved off 50 %:
    /// files | (A in mybenpapi | (B in other, over C in Sources)).
    static func arrange(_ app: SuperExplorerApp) async throws {
        try await P.arrange(app)  // A in mybenpapi, B in mybenpapi, C in Sources (focused)
        // B → other
        let b = try await P.shells(app).first { $0["primary"].bool == false && $0["focused"].bool == false }
        try await S.click(app, try #require(b))
        try await T.run(app, "cd ../other")
        try await app.waitUntil("B is in other") { state in
            state.feature("terminal")["terminals"].array.contains { $0["folder"].string?.hasSuffix("/Projects/other") == true }
        }
        // the vertical divider to about a third
        let split = try await S.split(app)
        let d = try #require(split["dividers"].array.first)
        let x = d["x"].double ?? 0, y = d["yFromTop"].double ?? 0
        try await app.drag(fromX: x, fromY: y, toX: x - 150, toY: y)
        try await app.waitUntil("the divider moved") { abs(($0.feature("terminal")["splits"][0]["tree"]["share"].double ?? 0.5) - 0.5) > 0.05 }
    }

    // MARK: reproduce

    @Test("Reproduction: three shells in three folders, saved and closed, come back from the chip with the same splits")
    func roundTrip() async throws {
        let home = try P.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, env: Self.env) { app in
            try await Self.arrange(app)
            let before = try await Self.layout(app)
            print("TM8 before:", before)
            let id = try await P.save(app)
            // a plain tab, then the setup's tab closed
            try await app.key("cmd+t")
            try await app.waitUntil("a plain tab shows") { $0.windows[0].tabs.count == 2 && $0.windows[0].tabs[1].isActive }
            try await app.click(identifier: "tab:0")
            try await app.waitUntil("the setup's tab shows") { $0.windows[0].tabs[0].isActive }
            try await app.key("cmd+w")
            try await app.waitUntil("one tab left") { $0.windows[0].tabs.count == 1 }
            try await app.click(identifier: "terminal-setup:\(id)")
            _ = try await app.waitForSheetElement(timeout: 8, "the question") { $0.identifier == "terminal-setup.open-tab" }
            try await app.click(identifier: "terminal-setup.open-tab")
            try await app.waitForNoSheet()
            try await app.waitUntil("two tabs") { $0.windows[0].tabs.count == 2 }
            let tab = try await app.state().windows[0].tabs.firstIndex { $0.json["setupID"].string == id } ?? 1
            try await P.waitForShells(app, 3, tab: tab)
            try await app.waitUntil("the shells are in their folders") { state in
                state.feature("terminal")["terminals"].array.filter { $0["running"].bool == true }.count == 3
            }
            let after = try await Self.layout(app, tab: tab)
            print("TM8 after:", after)
            #expect(after == before, "reopened \(after), saved \(before)")
        }
    }

    // MARK: Update Setup

    static func report(_ app: SuperExplorerApp) async throws -> JSONValue { try await P.setups(app) }

    static func updateShown(_ state: AppState) -> Bool { state.feature("terminalSetups")["updateButtonVisible"].bool == true }
    static func saveShown(_ state: AppState) -> Bool { state.feature("terminalSetups")["saveButtonVisible"].bool == true }

    @Test("A tab that is a saved setup offers Update Setup once its structure differs (not for a folder), and nothing before; the button saves, with no sheet")
    func updateSetup() async throws {
        let home = try P.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, env: Self.env) { app in
            try await Self.arrange(app)
            let id = try await P.save(app)
            let saved = try await Self.layout(app)
            // the tab IS the setup now: no Save Setup, and no Update Setup while nothing moved
            try await app.waitUntil("Save Setup is gone") { !Self.saveShown($0) }
            try await TerminalActivityE2ETests.holds(app, for: 2, "Update Setup shows although nothing changed") { !Self.updateShown($0) }
            #expect(try await app.menu(["View", "Terminal", "Update Setup"], perform: false).enabled == false, "the menu line waits too")

            // split the focused shell once more
            try await S.splitPane(app, "ctrl+cmd+-", expecting: 4)
            try await app.waitUntil("Update Setup appears where Save Setup sat") { Self.updateShown($0) && !Self.saveShown($0) }
            let strip = try await P.stripReport(app)
            #expect(strip["updateTitle"].string == "Update Setup")
            #expect(strip["updateLabel"].string == "Update “mybenpapi” with this tab")
            #expect(try await app.menu(["View", "Terminal", "Update Setup"], perform: false).enabled == true)
            try await SplitViewTests.shot(app, "TM8-update-setup-button")
            let before = try await Self.layout(app)
            #expect(before != saved && before.folders.count == 4)

            // one click saves it: no sheet, the chip's tab is still this tab, the button goes
            try await app.click(identifier: "terminal-setup.update")
            try await app.waitUntil("the setup has four shells") { state in
                state.feature("terminalSetups")["items"].array.first { $0["id"].string == id }?["shells"].int == 4
            }
            try await app.waitUntil("Update Setup is gone again") { !Self.updateShown($0) && !Self.saveShown($0) }
            try await app.waitForNoSheet()
            #expect(try await P.question(app)["kind"].string == "save", "no question was asked")

            // a divider is a change too
            let divider = try #require(try await S.split(app)["dividers"].array.first)
            let x = divider["x"].double ?? 0, y = divider["yFromTop"].double ?? 0
            try await app.drag(fromX: x, fromY: y, toX: x + 80, toY: y)
            try await app.waitUntil("Update Setup for a moved divider") { Self.updateShown($0) }
            try await app.menu(["View", "Terminal", "Update Setup"])
            try await app.waitUntil("saved by the menu line") { !Self.updateShown($0) }
            // a folder is no structure: a `cd` (and the file pane's own browsing) leaves the button away
            let foldersBefore = try await Self.layout(app).folders
            try await T.run(app, "cd ..")
            try await app.waitUntil("a shell is one folder up") { state in
                state.feature("terminal")["terminals"].array.map { ($0["folder"].string ?? "").split(separator: "/").last.map(String.init) ?? "" }
                    != foldersBefore
            }
            try await TerminalActivityE2ETests.holds(app, for: 2, "Update Setup shows for a cd") { !Self.updateShown($0) }

            // and what was saved comes back: close the tab (a plain one stays), open the chip
            try await app.key("cmd+t")
            try await app.waitUntil("a plain tab shows") { $0.windows[0].tabs.count == 2 && $0.windows[0].tabs[1].isActive }
            try await app.click(identifier: "tab:0")
            try await app.waitUntil("the setup's tab shows") { $0.windows[0].tabs[0].isActive }
            try await app.key("cmd+w")
            try await app.waitUntil("one tab left") { $0.windows[0].tabs.count == 1 }
            try await app.click(identifier: "terminal-setup:\(id)")
            _ = try await app.waitForSheetElement(timeout: 8, "the question") { $0.identifier == "terminal-setup.open-tab" }
            try await app.click(identifier: "terminal-setup.open-tab")
            try await app.waitForNoSheet()
            try await app.waitUntil("two tabs") { $0.windows[0].tabs.count == 2 }
            let tab = try await app.state().windows[0].tabs.firstIndex { $0.json["setupID"].string == id } ?? 1
            try await P.waitForShells(app, 4, tab: tab)
            let reopened = try await Self.layout(app, tab: tab)
            // the saved one (after the divider) — the cd after it was never saved
            #expect(reopened.shares.count == 3 && reopened.folders.count == 4, "\(reopened)")
            #expect(reopened.shares[0] != before.shares[0], "the divider that was moved and saved is where it was saved: \(reopened) vs \(before)")
            // a tab opened from its setup is exactly it: no Update Setup
            try await TerminalActivityE2ETests.holds(app, for: 2, "Update Setup shows for a tab that was just opened from its setup") { !Self.updateShown($0) }
        }
    }

    // MARK: relaunch

    @Test("After quit and relaunch the setup's tab is back with its splits, and is still exactly its setup")
    func relaunch() async throws {
        let home = try P.makeHome()
        let userData = try N2_TabsAndWindowsTests.makeUserData()
        defer { home.delete(); try? FileManager.default.removeItem(at: userData) }
        let project = home.path("Projects/mybenpapi")
        let first = try await SuperExplorerApp.launch(startPath: project, home: home.path, userData: userData.path, env: Self.env)
        var before = Layout(shares: [], folders: [])
        var id = ""
        var pids: [Int] = []
        do {
            try await Self.arrange(first)
            id = try await P.save(first)
            before = try await Self.layout(first)
            pids = try await P.shells(first).compactMap { $0["pid"].int }
            try await N2_TabsAndWindowsTests.waitForSession(userData, "the setup id is saved") { file in
                let tab = N2_TabsAndWindowsTests.sessionWindows(file).first.flatMap { N2_TabsAndWindowsTests.sessionTabs($0).first }
                return tab?["setupID"] as? String == id
            }
        } catch {
            await first.quit()
            throw error
        }
        await first.quit()
        for pid in pids { try await T.waitForExit(pid, "a shell of the app that quit") }

        let second = try await SuperExplorerApp.launch(startPath: home.path, home: home.path, userData: userData.path, env: Self.env)
        do {
            try await P.waitForShells(second, 3)
            let after = try await Self.layout(second)
            #expect(after == before, "after the relaunch \(after), before \(before)")
            #expect(try await second.state().windows[0].tabs[0].json["setupID"].string == id)
            try await TerminalActivityE2ETests.holds(second, for: 2, "Update Setup shows for a tab that came back from the session") { !Self.updateShown($0) && !Self.saveShown($0) }
            // the chip opens a second copy with the same splits
            try await second.contextMenu(identifier: "terminal-setup:\(id)", pick: 0)
            try await second.waitUntil("a second tab") { $0.windows[0].tabs.count == 2 }
            try await P.waitForShells(second, 3, tab: 1)
            let copy = try await Self.layout(second, tab: 1)
            #expect(copy == before, "the copy \(copy), saved \(before)")
        } catch {
            await second.quit()
            throw error
        }
        await second.quit()
    }

    // MARK: screenshots

    @Test("screenshots", arguments: [E2EKit.Appearance.light, .dark])
    func screenshots(_ appearance: E2EKit.Appearance) async throws {
        let home = try P.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, appearance: appearance, env: Self.env) { app in
            try await Self.arrange(app)
            _ = try await P.save(app)
            try await app.waitUntil("the footer shows the chip") { state in
                state.feature("terminalSetups")["strip"]["chips"].array.count == 1
            }
            try await SplitViewTests.shot(app, appearance == .light ? "TM8-setup-with-splits" : "TM8-setup-with-splits-dark")
        }
    }
}
