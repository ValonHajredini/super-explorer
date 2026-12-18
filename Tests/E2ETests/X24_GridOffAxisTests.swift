import E2EKit
import Foundation
import Testing

/// X24 · The files stay on screen when the window's chrome moves under a pane.
///
/// The owner's report: next to a terminal the file pane sometimes said "165 items" and showed none — the right scroll bar, no tile.
/// His log had the cause: as the terminal opened, the pane was for a moment given safe-area insets wider than itself (766 pt wide,
/// insets of 210 and 1,236). AppKit then puts an icon grid thousands of points to the left and leaves it there when the insets are
/// sane again. `split.e2e-impossible-insets` makes that moment (and ends it); every view must come out of it showing what it showed.
@Suite("X24 · A pane keeps showing its files through an impossible layout moment", .serialized)
struct GridOffAxisTests {
    typealias T = TerminalPaneE2ETests

    static func home() throws -> Fixture {
        var tree: [String: Fixture.Node] = [".zshrc": .file(T.zshrc + "\n")]
        for i in 0..<20 { tree[String(format: "Projects/Home/folder-%02d/a.txt", i)] = "x" }
        for i in 0..<130 { tree[String(format: "Projects/Home/file-%03d.txt", i)] = "x" }
        return try Fixture.makeHome(tree)
    }

    /// The entries drawn inside the window (a tile pushed out of it has a frame far outside).
    static func shown(_ app: SuperExplorerApp) async throws -> Int {
        let width = try await app.state().focusedWindow?.width ?? 0
        return try await app.elements().filter { $0.identifier.hasPrefix("entry:") && $0.frame.width > 0 && $0.frame.minX >= 0 && $0.frame.maxX <= width }.count
    }

    /// Wait until the number of entries drawn inside the window satisfies `predicate`; answers that number.
    @discardableResult
    static func waitForShown(_ app: SuperExplorerApp, _ what: String, timeout: Double = 8, _ predicate: (Int) -> Bool) async throws -> Int {
        let end = ContinuousClock.now + .seconds(timeout)
        var last = -1
        while ContinuousClock.now < end {
            last = try await shown(app)
            if predicate(last) { return last }
            try await Task.sleep(for: .milliseconds(100))
        }
        Issue.record("timed out waiting for \(what): \(last) entries are drawn inside the window")
        return last
    }

    @Test("Icons, list, columns and gallery all show their files again after the moment has passed", arguments: ["icon", "list", "column", "gallery"])
    func everyViewComesBack(view: String) async throws {
        let home = try Self.home()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/Home"), home: home.path, env: T.env) { app in
            try await app.setFrame(CGRect(x: 40, y: 120, width: 1700, height: 900))
            try await app.key(["icon": "cmd+1", "list": "cmd+2", "column": "cmd+3", "gallery": "cmd+4"][view] ?? "cmd+2")
            try await app.waitUntil("the pane shows \(view)") { $0.pane.json["viewMode"].string == view }
            try await app.key("ctrl+`")
            try await app.waitUntil("a terminal beside the files") { $0.feature("split")["layout"].string == "right" }
            try await T.waitForPrompt(app, "Home")
            let before = try await Self.waitForShown(app, "files on screen") { $0 > 0 }
            #expect(before > 0)

            #expect(try await app.command("split.e2e-impossible-insets"))
            if view == "icon" {
                try await app.waitUntil("the grid is pushed away") { ($0.feature("icon-view")["gridX"].double ?? 0) < -100 }
            }
            #expect(try await app.command("split.e2e-impossible-insets"))
            let after = try await Self.waitForShown(app, "the files to be back") { $0 == before }
            #expect(after == before)
            if view == "icon" {
                let grid = try await app.state().feature("icon-view")
                #expect(grid["gridX"].double == 0, "the grid is back at the scroll view's own edge")
                #expect(grid["scrollX"].double == -(grid["insetLeft"].double ?? 0), "and its left edge at the left edge of what is shown")
                #expect((grid["axisRecoveries"].int ?? 0) >= 1)
                #expect((grid["visibleTiles"].int ?? 0) > 0)
                try await app.screenshot("X24-grid-back-after-impossible-insets")
            }
        }
    }

    @Test("A grid that is where it belongs is never touched: scrolling, a terminal opening and closing cost no recovery")
    func noRecoveryWithoutCause() async throws {
        let home = try Self.home()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/Home"), home: home.path, env: T.env) { app in
            try await app.setFrame(CGRect(x: 40, y: 120, width: 1700, height: 900))
            try await app.key("cmd+1")
            try await app.waitUntil("icons") { ($0.feature("icon-view")["visibleTiles"].int ?? 0) > 0 }
            #expect(try await app.command("icon-view.scroll-to-end"))
            try await app.waitUntil("scrolled") { ($0.feature("icon-view")["scrollY"].double ?? 0) > 50 }
            try await app.key("ctrl+`")
            try await app.waitUntil("a terminal") { $0.feature("split")["layout"].string == "right" }
            try await T.waitForPrompt(app, "Home")
            try await T.run(app, "exit")  // the shell ends, its pane closes, the files have the tab to themselves again
            try await app.waitUntil("one pane again") { $0.feature("split")["layout"].string == "single" && $0.pane.json["viewMode"].string == "icon" }
            #expect(try await app.command("icon-view.scroll-to-start"))
            try await app.waitUntil("at the top") { ($0.feature("icon-view")["scrollY"].double ?? 1) <= 0 }
            let grid = try await app.state().feature("icon-view")
            #expect(grid["axisRecoveries"].int == 0)
            #expect(grid["gridX"].double == 0 && grid["scrollX"].double == -(grid["insetLeft"].double ?? 0))
            #expect((grid["visibleTiles"].int ?? 0) > 0)
        }
    }
}
