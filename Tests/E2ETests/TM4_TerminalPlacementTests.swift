import CoreGraphics
import E2EKit
import Foundation
import Testing

/// TM4 — Opening a terminal never replaces a file pane. Real shells in a fixture home (see TM1); the panes are read from
/// `state.features.split` and the window's own panes, the refusals from `state.features.terminal.refusedOpens`.
@Suite("TM4 · A terminal never replaces a file pane", .serialized)
struct TerminalPlacementE2ETests {
    typealias T = TerminalPaneE2ETests

    /// What a pane shows: its folder and view, the two things a replacement would have changed.
    struct Shown: Equatable {
        let id: String
        let path: String
        let viewMode: String
    }

    static func shown(_ app: SuperExplorerApp) async throws -> [Shown] {
        try await (app.state().focusedWindow?.activeTab?.panes ?? []).map { Shown(id: $0.id, path: $0.path, viewMode: $0.viewMode) }
    }

    static func rect(_ pane: JSONValue) -> CGRect {
        let f = pane["frame"]
        return CGRect(x: f["x"].double ?? 0, y: f["y"].double ?? 0, width: f["width"].double ?? 0, height: f["height"].double ?? 0)
    }

    static func panes(_ app: SuperExplorerApp) async throws -> [CGRect] {
        try await app.state().feature("split")["panes"].array.map(rect)
    }

    /// Two file panes, side by side, in different folders: the left in `Projects/app`, the right one up in `Projects`.
    static func twoPanes(_ app: SuperExplorerApp, home: Fixture) async throws {
        try await app.setFrame(CGRect(x: 80, y: 80, width: 1300, height: 800))
        try await app.key("ctrl+cmd+2")
        try await app.waitUntil("two panes") { $0.feature("split")["paneCount"].int == 2 }
        try await app.key("opt+cmd+2")
        try await app.waitUntil("pane 2 is active") { $0.feature("split")["active"].int == 2 }
        try await app.key("cmd+up")
        try await app.waitUntil("pane 2 is up in Projects") {
            $0.focusedWindow?.activeTab?.panes.last?.path == home.path("Projects")
        }
    }

    @Test("⌃` from the right pane (and from the left) adds the terminal as a third pane across the bottom; both file panes keep their folders")
    func twoFilePanesGrowTheGridOfThree() async throws {
        for origin in [2, 1] {
            let home = try T.makeHome()
            defer { home.delete() }
            try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: T.env) { app in
                try await Self.twoPanes(app, home: home)
                let before = try await Self.shown(app)
                #expect(before.map(\.path) == [home.path("Projects/app"), home.path("Projects")])
                let frames = try await Self.panes(app)

                try await app.key("opt+cmd+\(origin)")
                try await app.waitUntil("pane \(origin) is active") { $0.feature("split")["active"].int == origin }
                try await app.key("ctrl+`")
                try await app.waitUntil("three panes, the grid") {
                    $0.feature("split")["paneCount"].int == 3 && $0.feature("split")["layout"].string == "quad"
                }
                try await T.waitForPrompt(app, origin == 2 ? "Projects" : "app")

                let after = try await Self.shown(app)
                #expect(Array(after.prefix(2)) == before, "the two file panes keep their ids, folders and views, in their order")
                #expect(after[2].viewMode == "terminal" && after[2].path == (origin == 2 ? home.path("Projects") : home.path("Projects/app")))
                #expect(try await app.state().feature("split")["active"].int == 3, "the terminal is the active pane")
                let grid = try await Self.panes(app)
                #expect(grid.count == 3)
                #expect(grid[2].minY >= max(grid[0].maxY, grid[1].maxY) - 2, "the terminal lies below both file panes")
                #expect(grid[2].width >= grid[0].width + grid[1].width - 4, "…and spans the bottom")
                #expect(abs(grid[0].minY - grid[1].minY) < 2 && grid[0].minX < grid[1].minX, "the file panes stay side by side, in order")
                #expect(grid[0].width > 100 && frames.count == 2)
                #expect(try await T.terminals(app).count == 1)
                #expect(try await app.state().feature("terminal")["refusedOpens"].int == 0)
            }
        }
    }

    @Test("Four file panes and no terminal: ⌃` changes no pane, says so, and counts the refusal; closing a pane then lets it open")
    func fourFilePanesAreNeverReplaced() async throws {
        let home = try T.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: T.env) { app in
            try await app.setFrame(CGRect(x: 80, y: 80, width: 1300, height: 800))
            try await app.key("ctrl+cmd+4")
            try await app.waitUntil("four panes") { $0.feature("split")["paneCount"].int == 4 }
            let before = try await Self.shown(app)
            let active = try await app.state().feature("split")["active"].int

            try await app.key("ctrl+`")
            try await app.waitUntil("the refusal is counted") { $0.feature("terminal")["refusedOpens"].int == 1 }
            try await app.waitUntil("the user is told") {
                $0.feature("fileops")["alert"]["title"].string == "All four panes are in use."
                    && $0.feature("fileops")["alert"]["detail"].string == "Close one to open a terminal."
            }
            #expect(try await app.command("fileops.alert.button-1"))
            try await app.waitUntil("dismissed") { $0.feature("fileops")["alert"].isNull }
            #expect(try await Self.shown(app) == before, "no pane was replaced, moved or given another folder or view")
            #expect(try await T.terminals(app).isEmpty)
            #expect(try await app.state().feature("split")["active"].int == active)

            // a pane closed: the terminal comes as the fourth
            try await app.click(identifier: "split.close:4")
            try await app.waitUntil("three panes") { $0.feature("split")["paneCount"].int == 3 }
            try await app.key("ctrl+`")
            try await app.waitUntil("four panes again, the last a terminal") {
                $0.feature("split")["paneCount"].int == 4 && $0.focusedWindow?.activeTab?.panes.last?.viewMode == "terminal"
            }
            #expect(try await Self.shown(app).prefix(3).map(\.id) == before.prefix(3).map(\.id))
            #expect(try await app.state().feature("terminal")["refusedOpens"].int == 1)
        }
    }

    @Test("Four panes with a terminal: Open Terminal in New Pane adds a shell to that terminal, in the asking pane's folder")
    func aFullTabGetsAShellInTheTerminal() async throws {
        let home = try T.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: T.env) { app in
            try await Self.twoPanes(app, home: home)
            try await app.key("ctrl+`")  // from pane 2, up in Projects
            try await T.waitForPrompt(app, "Projects")
            try await app.key("ctrl+cmd+4")
            try await app.waitUntil("four panes") { $0.feature("split")["paneCount"].int == 4 }
            let before = try await Self.shown(app)
            #expect(before.map(\.viewMode).filter { $0 == "terminal" }.count == 1)
            let terminalPane = try #require(before.first { $0.viewMode == "terminal" })

            try await app.key("opt+cmd+1")
            try await app.waitUntil("pane 1 is active") { $0.feature("split")["active"].int == 1 }
            #expect(try await app.menu(["View", "Open Terminal in New Pane"]).performed)
            try await app.waitUntil("a second shell") { $0.feature("terminal")["terminals"].array.count == 2 }
            try await app.waitUntil("it is up in the asking pane's folder, with the keyboard") {
                $0.feature("terminal")["terminals"].array.contains {
                    $0["primary"].bool == false && $0["focused"].bool == true && $0["folder"].string == home.path("Projects/app")
                        && ($0["text"].string?.contains("se app %") ?? false)
                }
            }
            let terminals = try await T.terminals(app)
            #expect(Set(terminals.compactMap { $0["paneID"].string }) == [terminalPane.id], "both shells are in the one terminal pane")
            let after = try await Self.shown(app)
            #expect(after.map(\.id) == before.map(\.id) && after.map(\.viewMode) == before.map(\.viewMode), "no pane was made or replaced")
            #expect(after.filter { $0.viewMode != "terminal" }.map(\.path) == before.filter { $0.viewMode != "terminal" }.map(\.path))
            #expect(try await app.state().feature("split")["active"].int == 3, "the terminal pane is the active one")
            let splits = try await app.state().feature("terminal")["splits"].array
            #expect(splits.count == 1 && splits[0]["count"].int == 2)
            #expect(try await app.state().feature("terminal")["refusedOpens"].int == 0, "a shell in the terminal is no refusal")
        }
    }

    // MARK: screenshots

    @Test("screenshots", arguments: [E2EKit.Appearance.light, .dark])
    func screenshots(_ appearance: E2EKit.Appearance) async throws {
        let home = try T.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(
            startPath: home.path("Projects/app"), home: home.path, appearance: appearance, env: T.env
        ) { app in
            try await Self.twoPanes(app, home: home)
            try await app.key("ctrl+`")
            try await app.waitUntil("the grid of three") { $0.feature("split")["paneCount"].int == 3 }
            try await T.waitForPrompt(app, "Projects")
            try await T.run(app, "ls -G")
            try await T.waitForText(app, "app")
            try await Task.sleep(for: .milliseconds(400))
            try await SplitViewTests.shot(app, appearance == .light ? "TM4-terminal-keeps-files" : "TM4-terminal-keeps-files-dark")
        }
    }
}
