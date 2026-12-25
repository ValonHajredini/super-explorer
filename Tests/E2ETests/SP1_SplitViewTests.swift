import CoreGraphics
import E2EKit
import Foundation
import Testing

/// SP1 — Split the window into up to four panes. Every test launches the real `dist/Super Explorer.app` on a fixture (`SE_HOME` = a
/// fixture too) and drives it with real mouse and key events; what the panes do is read from `state.features.split` (layout, the
/// panes' numbers, frames and active flag, the dividers) and from the windows' own panes in `state.windows`. A row of a pane is found
/// by its `entry:<path>` identifier inside that pane's frame — two panes in one folder show the same identifiers.
@Suite("SP1 · Split view", .serialized)
struct SplitViewTests {
    static let tree: [String: Fixture.Node] = [
        "Alpha/a1.txt": "a1", "Alpha/a2.txt": "a2", "Alpha/Deep/d.txt": "d",
        "Beta/b1.txt": "b1", "Beta/b2.txt": "b2", "Beta/b3.txt": "b3", "Gamma/g1.txt": "g1",
        "notes.md": "# notes", "report.txt": "report", ".secret": "hidden",
    ]

    // MARK: helpers

    static func split(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("split") }

    static func frame(_ pane: JSONValue) -> CGRect {
        let f = pane["frame"]
        return CGRect(x: f["x"].double ?? 0, y: f["y"].double ?? 0, width: f["width"].double ?? 0, height: f["height"].double ?? 0)
    }

    static func paneFrame(_ app: SuperExplorerApp, _ number: Int) async throws -> CGRect {
        let panes = try await split(app)["panes"].array
        return panes.indices.contains(number - 1) ? frame(panes[number - 1]) : .zero
    }

    /// The width of the part of a pane the user sees: what the floating sidebar covers (the first 210 pt of the window) and what the
    /// preview pane (P1) covers (from `trailingEdge` on) is not it.
    static func visibleWidth(_ frame: CGRect, sidebar: Double = 210, trailingEdge: Double = .infinity) -> Double {
        min(frame.maxX, trailingEdge) - max(frame.minX, sidebar)
    }

    /// Where the part of the window the panes show ends on the right: the preview pane's edge while it is open over them (P1: the
    /// content runs under it, as it does under the sidebar), else the window's.
    static func trailingEdge(_ state: AppState) -> Double {
        (state.focusedWindow?.width ?? 0) - (state.feature("preview")["shown"].bool == true ? state.feature("preview")["width"].double ?? 0 : 0)
    }

    static func entry(_ fx: Fixture, _ rel: String) -> String { "entry:\(fx.path(rel))" }

    /// Where to click a row (or an icon tile) of pane `number`: a list row can be wider than its pane (the table scrolls sideways), so
    /// its middle may lie in the next pane — the Name column, 60 pt in, is always the pane's own.
    static func point(of el: UIElement, in area: CGRect) -> CGPoint {
        let wide = el.frame.width > area.width * 0.8
        return CGPoint(x: wide ? el.frame.minX + 60 : el.frame.midX, y: el.frame.midY)
    }

    /// The row `path` shows in pane `number`.
    static func row(_ app: SuperExplorerApp, _ path: String, inPane number: Int) async throws -> UIElement {
        let area = try await paneFrame(app, number)
        return try await app.waitForElement("row \(path) in pane \(number)") {
            $0.identifier == "entry:\(path)" && area.contains(point(of: $0, in: area))
        }
    }

    static func click(
        _ app: SuperExplorerApp, _ path: String, inPane number: Int, count: Int = 1, modifiers: [Modifier] = []
    ) async throws {
        let el = try await row(app, path, inPane: number)
        let at = point(of: el, in: try await paneFrame(app, number))
        try await app.click(x: at.x, y: at.y, count: count, modifiers: modifiers)
    }

    static func waitForLayout(_ app: SuperExplorerApp, _ layout: String, panes: Int) async throws {
        try await app.waitUntil("the tab is \(layout) with \(panes) panes") {
            $0.feature("split")["layout"].string == layout && $0.feature("split")["paneCount"].int == panes
        }
    }

    static func activeNumber(_ app: SuperExplorerApp) async throws -> Int { try await split(app)["active"].int ?? 0 }

    static func waitForActive(_ app: SuperExplorerApp, _ number: Int) async throws {
        try await app.waitUntil("pane \(number) is the active one") { $0.feature("split")["active"].int == number }
    }

    static func panes(_ app: SuperExplorerApp) async throws -> [PaneSnapshot] {
        try await app.state().focusedWindow?.activeTab?.panes ?? []
    }

    /// `docs/screenshots/<name>.png` as the compositor draws it (a flat fallback is taken again; the third one fails the test).
    static func shot(_ app: SuperExplorerApp, _ name: String) async throws {
        for attempt in 1...3 {
            try await app.screenshot(name)
            if await app.lastScreenshotMethod == .compositor || Display.flatScreenshotsAllowed { return }
            if attempt < 3 { try await Task.sleep(for: .milliseconds(500)) }
        }
        Issue.record("\(name): the compositor could not capture the window (\(await app.lastScreenshotNote ?? "no reason given"))")
    }

    /// View ▸ Show Sidebar, until the sidebar is back. AppKit drops a `toggleSidebar:` that reaches it as the collapse animation ends
    /// (some 200–250 ms after Hide Sidebar; measured on main as well, with one pane — about one toggle in ten sent in that window is
    /// lost and the line goes on reading "Show Sidebar"), and a test gets there exactly then. So the line is chosen again while it
    /// still reads so.
    static func showSidebar(_ app: SuperExplorerApp) async throws {
        for _ in 0..<8 {
            guard try await app.state().focusedWindow?.sidebarCollapsed == true else { return }
            try await app.menu(["View", "Show Sidebar"])
            let back = try? await app.waitUntil(timeout: 0.6, "the sidebar is back") { $0.focusedWindow?.sidebarCollapsed == false }
            if back != nil { return }
        }
        try await app.waitUntil("the sidebar is back") { $0.focusedWindow?.sidebarCollapsed == false }
    }

    static func text(_ app: SuperExplorerApp, _ identifier: String) async throws -> String? {
        try await app.element(identifier: identifier)?.text
    }

    // MARK: layouts

    @Test("Split Right, Down and Four Panes from the toolbar, the View ▸ Split menu and ⌃⌘1–4; a new pane copies the active one")
    func layoutsAndNewPanes() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            #expect(try await Self.split(app)["layout"].string == "single")
            #expect(try await app.element(identifier: "split.close:1") == nil, "a single pane has no pane strip")
            #expect(try await app.element(identifier: "status.panes") == nil, "…and the status bar says nothing about panes")

            // set the (only) pane up: biggest first, hidden files shown, icons — then split: the new pane is a copy of all of it
            try await app.click(identifier: "column:size")
            try await app.waitUntil("sorted by size") { $0.pane.sortKey == "size" }
            try await app.key("cmd+shift+.")
            try await app.waitUntil("hidden files shown") { $0.pane.showHidden }
            try await app.key("cmd+1")
            try await app.waitUntil("the pane shows icons") { $0.pane.viewMode == "icon" }

            // the toolbar's layout switch
            try await app.chooseLayout("Split Right")
            try await Self.waitForLayout(app, "right", panes: 2)
            var panes = try await Self.panes(app)
            #expect(panes.count == 2)
            let copy = panes[1]
            #expect(copy.path == fx.path && copy.viewMode == "icon" && copy.showHidden, "the new pane: \(copy.json)")
            #expect(copy.sortKey == "size" && !copy.sortAscending)
            #expect(!copy.canGoBack && copy.selection.isEmpty, "…but it starts its own life: no history, no selection")
            #expect(try await Self.activeNumber(app) == 1, "splitting does not move the keyboard")
            #expect(try await Self.split(app)["activeMarkVisible"].bool == true)

            // the shortcuts: ⌃⌘4 four panes, ⌃⌘3 down (two of them stay), ⌃⌘2 right, ⌃⌘1 single
            try await app.key("ctrl+cmd+4")
            try await Self.waitForLayout(app, "quad", panes: 4)
            panes = try await Self.panes(app)
            #expect(panes.allSatisfy { $0.path == fx.path && $0.viewMode == "icon" })
            try await app.key("ctrl+cmd+3")
            try await Self.waitForLayout(app, "down", panes: 2)
            try await app.key("ctrl+cmd+2")
            try await Self.waitForLayout(app, "right", panes: 2)
            try await app.key("ctrl+cmd+1")
            try await Self.waitForLayout(app, "single", panes: 1)
            #expect(try await app.element(identifier: "split.close:1") == nil)

            // View ▸ Split ▸ …
            for (title, layout, count) in [("Four Panes", "quad", 4), ("Split Down", "down", 2), ("Split Right", "right", 2), ("Single Pane", "single", 1)] {
                try await app.menu(["View", "Split", title])
                try await Self.waitForLayout(app, layout, panes: count)
            }
            // the toolbar's switch shows the layout the keyboard chose
            try await app.key("ctrl+cmd+4")
            try await Self.waitForLayout(app, "quad", panes: 4)
            let checked = try await app.state().feature("view-layout")["checkedLayouts"].strings
            #expect(checked == ["Four Panes"], "the toolbar's View and layout menu follows the keyboard: \(checked)")
        }
    }

    @Test("back to Single keeps the pane you were in; closing a pane activates its neighbour and an inactive pane's ✕ keeps the active one")
    func singleAndClosing() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.key("ctrl+cmd+4")
            try await Self.waitForLayout(app, "quad", panes: 4)
            // pane 3 goes into Alpha, and is the pane we are in
            try await Self.click(app, fx.path("Alpha"), inPane: 3, count: 2)
            try await app.waitUntil("pane 3 is in Alpha and active") { $0.feature("split")["active"].int == 3 && $0.pane.path == fx.path("Alpha") }
            try await app.chooseLayout("Single Pane")
            try await Self.waitForLayout(app, "single", panes: 1)
            #expect(try await Self.panes(app).map(\.path) == [fx.path("Alpha")], "the pane we were in is the one that is left")

            // closing: four panes (all in Alpha now), pane 3 goes into Deep and is the active one
            try await app.key("ctrl+cmd+4")
            try await Self.waitForLayout(app, "quad", panes: 4)
            try await Self.click(app, fx.path("Alpha/Deep"), inPane: 3, count: 2)
            try await app.waitUntil("pane 3 is active, in Deep") { $0.feature("split")["active"].int == 3 && $0.pane.path == fx.path("Alpha/Deep") }

            // ✕ of pane 2, which is not the active one: three panes in a grid, pane 3 (now number 2) still active
            try await app.click(identifier: "split.close:2")
            try await Self.waitForLayout(app, "quad", panes: 3)
            #expect(try await Self.split(app)["active"].int == 2, "the same pane (now the second) is still the active one")
            #expect(try await app.state().pane.path == fx.path("Alpha/Deep"))
            // the last pane of the grid spans the bottom
            let three = try await Self.split(app)["panes"].array.map(Self.frame)
            let windowWidth = try #require(try await app.state().focusedWindow?.width)
            #expect(three[2].minX == 0 && abs(three[2].width - windowWidth) < 2, "the third pane spans the whole bottom: \(three)")
            // Four Panes again brings the fourth pane back (a copy of the active one), from the toolbar too, whose switch already
            // shows it as the chosen one; its ✕ makes it a grid of three again
            try await app.chooseLayout("Four Panes")
            try await Self.waitForLayout(app, "quad", panes: 4)
            #expect(try await Self.panes(app).last?.path == fx.path("Alpha/Deep"), "the new pane copies the active one")
            #expect(try await Self.split(app)["active"].int == 2)
            try await app.click(identifier: "split.close:4")
            try await Self.waitForLayout(app, "quad", panes: 3)
            #expect(try await Self.split(app)["active"].int == 2)

            // ✕ of the active pane: the pane before it takes over
            try await app.click(identifier: "split.close:2")
            try await app.waitUntil("two panes left") { $0.feature("split")["paneCount"].int == 2 }
            #expect(try await Self.split(app)["active"].int == 1, "the neighbour before it")
            #expect(try await app.state().pane.path == fx.path("Alpha"))
            // a grid of three that lost a bottom pane is a split down / right, as in Hap
            let layout = try await Self.split(app)["layout"].string
            #expect(layout == "down" || layout == "right")
            try await app.click(identifier: "split.close:1")
            try await Self.waitForLayout(app, "single", panes: 1)
            #expect(try await app.element(identifier: "split.close:1") == nil, "the last pane has no ✕")
        }
    }

    // MARK: each pane is a browser

    @Test("each pane navigates on its own: its folder, history and Back button; the window follows the active pane")
    func eachPaneNavigatesOnItsOwn() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.key("ctrl+cmd+2")
            try await Self.waitForLayout(app, "right", panes: 2)

            try await Self.click(app, fx.path("Alpha"), inPane: 2, count: 2)
            try await app.waitUntil("pane 2 is in Alpha") { $0.focusedWindow!.activeTab!.panes[1].path == fx.path("Alpha") }
            var panes = try await Self.panes(app)
            #expect(panes[0].path == fx.path, "pane 1 did not move")
            #expect(panes[1].canGoBack && !panes[0].canGoBack, "history is per pane")
            #expect(try await Self.activeNumber(app) == 2, "a click in a pane makes it the active one")
            #expect(try await app.state().focusedWindow?.title == "Alpha", "the window title follows the active pane")

            try await Self.click(app, fx.path("Beta"), inPane: 1, count: 2)
            try await app.waitUntil("pane 1 is in Beta") { $0.focusedWindow!.activeTab!.panes[0].path == fx.path("Beta") }
            panes = try await Self.panes(app)
            #expect(panes[1].path == fx.path("Alpha"))
            #expect(try await Self.activeNumber(app) == 1)
            #expect(try await app.state().focusedWindow?.title == "Beta")

            // pane 2's own Back button (on its strip) goes back in pane 2 only
            try await app.click(identifier: "split.back:2")
            try await app.waitUntil("pane 2 went back") { $0.focusedWindow!.activeTab!.panes[1].path == fx.path }
            panes = try await Self.panes(app)
            #expect(panes[0].path == fx.path("Beta") && !panes[1].canGoBack && panes[1].canGoForward)
            // the strip reads "parent › folder" and how many items the pane holds
            let crumbs = try await app.elements().filter { $0.identifier == "split.crumbs" }.sorted { $0.frame.minX < $1.frame.minX }
            #expect(crumbs.count == 2 && crumbs[0].text.hasSuffix("› Beta") && crumbs[1].text.hasSuffix("› \(fx.name)"), "\(crumbs.map(\.text))")
        }
    }

    @Test("a click activates a pane, so do Tab, ⇧Tab, ⌥⌘1–4 and ⌥⌘←/→; the arrow keys then act on that pane only")
    func activatingByClickAndKeyboard() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // Tab means nothing in a single pane (it stays the key-view key)
            try await app.key("tab")
            #expect(try await Self.split(app)["layout"].string == "single")

            try await app.key("ctrl+cmd+4")
            try await Self.waitForLayout(app, "quad", panes: 4)
            #expect(try await Self.activeNumber(app) == 1)

            // by click: a row, then the strip of another pane (nothing there takes the keyboard — the pane gets it)
            try await Self.click(app, fx.path("notes.md"), inPane: 2)
            try await Self.waitForActive(app, 2)
            let strips = try await app.elements().filter { $0.identifier == "split.crumbs" }.sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
            try await app.click(x: strips[2].frame.midX, y: strips[2].frame.midY)
            try await Self.waitForActive(app, 3)

            // by keyboard
            try await app.key("tab")
            try await Self.waitForActive(app, 4)
            try await app.key("tab")
            try await Self.waitForActive(app, 1)  // wraps
            try await app.key("shift+tab")
            try await Self.waitForActive(app, 4)  // …both ways
            try await app.key("cmd+opt+2")
            try await Self.waitForActive(app, 2)
            try await app.key("cmd+opt+right")
            try await Self.waitForActive(app, 3)
            try await app.key("cmd+opt+left")
            try await Self.waitForActive(app, 2)
            try await app.menu(["View", "Split", "Go to Pane 4"])
            try await Self.waitForActive(app, 4)

            // the keyboard went with the pane: an arrow key selects in pane 4 and nowhere else
            try await app.key("down")
            try await app.waitUntil("pane 4 selected a row") { $0.focusedWindow!.activeTab!.panes[3].selectionCount == 1 }
            let panes = try await Self.panes(app)
            #expect(panes[0].selectionCount == 0 && panes[2].selectionCount == 0, "the others did not move: \(panes.map(\.selectionCount))")
            #expect(panes[1].selectionCount == 1, "…pane 2 keeps what the click selected")

            // Tab while the path field is being typed in is the field's (completion), not "next pane"
            try await app.key("cmd+l")
            try await app.key("tab")
            #expect(try await Self.activeNumber(app) == 4)
            try await app.key("escape")
        }
    }

    @Test("Tab stays the key of a text field — the rename field, the search field — and of Full Keyboard Access; the pane the keyboard walks into is the active one")
    func tabBelongsToTextFieldsAndFullKeyboardAccess() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            try await app.key("ctrl+cmd+2")
            try await Self.waitForLayout(app, "right", panes: 2)
            // the new pane did not take the keyboard from the one the user is in
            #expect(try await Self.split(app)["keyboardPane"].int == 1)
            #expect(try await Self.activeNumber(app) == 1)

            // the rename field: Tab is the field's (AppKit ends the editing, keeping the name), never "next pane"
            try await Self.click(app, fx.path("notes.md"), inPane: 1)
            try await app.key("return")
            try await app.waitUntil("the rename field is up") { $0.feature("fileops")["rename"]["path"].string == fx.path("notes.md") }
            try await app.type("minutes")
            #expect(try await app.key("tab") != "router")
            try await app.waitUntil("the name was kept") { $0.feature("fileops")["rename"].isNull && FileManager.default.fileExists(atPath: fx.path("minutes.md")) }
            #expect(try await Self.activeNumber(app) == 1, "Tab in the rename field did not change pane")

            // the search field
            try await Self.click(app, fx.path("report.txt"), inPane: 1)
            try await app.key("cmd+f")
            try await app.waitUntil("the search field has the keyboard") { $0.feature("search")["fieldHasKeyboard"].bool == true }
            #expect(try await app.key("tab") != "router")
            #expect(try await Self.activeNumber(app) == 1, "Tab in the search field did not change pane")
            try await app.key("escape")

            // back in the list, Tab is "next pane"
            try await Self.click(app, fx.path("report.txt"), inPane: 1)
            #expect(try await app.key("tab") == "router")
            try await Self.waitForActive(app, 2)

            // Full Keyboard Access: Tab walks the controls, so the panes leave it alone; ⌥⌘→ still changes pane
            #expect(try await app.command("split.e2e-full-keyboard-access"))
            #expect(try await Self.split(app)["fullKeyboardAccess"].bool == true)
            #expect(try await app.key("tab") != "router")
            #expect(try await app.key("shift+tab") != "router")
            #expect(try await Self.activeNumber(app) == 2, "Tab is not a pane key with Full Keyboard Access")
            try await app.key("cmd+opt+right")
            try await Self.waitForActive(app, 1)
            // …and when its Tab walks the keyboard into another pane, that pane is the active one (commands follow the keyboard)
            #expect(try await app.command("split.e2e-keyboard-to-next-pane"))
            try await app.waitUntil("the pane with the keyboard is the active one") {
                $0.feature("split")["keyboardPane"].int == 2 && $0.feature("split")["active"].int == 2
            }
            #expect(try await app.command("split.e2e-full-keyboard-access"))
            let before = try await Self.split(app)
            let route = try await app.key("tab")
            #expect(route == "router", "\(route) took the key: \(ClickMapTests.describe(before)), Full Keyboard Access \(before["fullKeyboardAccess"])")
            try await Self.waitForActive(app, 1)
        }
    }

    @Test("a name being typed is kept when the layout changes or its pane is closed; the panes that come never take the keyboard")
    func renameSurvivesALayoutChange() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.key("ctrl+cmd+2")
            try await Self.waitForLayout(app, "right", panes: 2)
            try await Self.click(app, fx.path("report.txt"), inPane: 1)
            try await app.key("return")
            try await app.waitUntil("the rename field is up") { $0.feature("fileops")["rename"]["path"].string == fx.path("report.txt") }
            try await app.type("summary")
            try await app.key("ctrl+cmd+4")
            try await Self.waitForLayout(app, "quad", panes: 4)
            try await app.waitUntil("the typed name was kept") { $0.feature("fileops")["rename"].isNull && FileManager.default.fileExists(atPath: fx.path("summary.txt")) }
            try await app.waitUntil("pane 1 is still the active one and has the keyboard") {
                $0.feature("split")["active"].int == 1 && $0.feature("split")["keyboardPane"].int == 1
            }

            // the same when the pane is closed under the field
            try await Self.click(app, fx.path("notes.md"), inPane: 2)
            try await Self.waitForActive(app, 2)
            try await app.key("return")
            try await app.waitUntil("the rename field is up in pane 2") { $0.feature("fileops")["rename"]["path"].string == fx.path("notes.md") }
            try await app.type("ideas")
            try await app.click(identifier: "split.close:2")
            try await app.waitUntil("three panes") { $0.feature("split")["paneCount"].int == 3 }
            try await app.waitUntil("the typed name was kept") { _ in FileManager.default.fileExists(atPath: fx.path("ideas.md")) }
            try await app.waitUntil("the keyboard is with the active pane") {
                $0.feature("split")["active"].int == 1 && $0.feature("split")["keyboardPane"].int == 1
            }
        }
    }

    // MARK: dividers

    @Test("the dividers are stock split dividers: drag, minimum width, double-click equalises, keys and menu move them")
    func dividers() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.key("ctrl+cmd+2")
            try await Self.waitForLayout(app, "right", panes: 2)
            // the system's own dividers are in the accessibility tree
            // (1400 pt window, 210 pt sidebar, 300 pt preview pane: the panes show 210…1100, 890 pt, the middle is 655)
            let splitters = try await app.elements().filter { $0.role == "AXSplitter" }
            #expect(
                splitters.count == 3 && splitters.contains { abs($0.frame.midX - 655.5) < 2 },
                "the sidebar's, the panes' and the preview pane's divider: \(splitters.map(\.frame))")

            func divider() async throws -> (x: Double, y: Double, share: Double) {
                let d = try await Self.split(app)["dividers"].array[0]
                return (d["x"].double ?? 0, d["yFromTop"].double ?? 0, try await Self.split(app)["sizes"]["col"].double ?? 0)
            }
            var d = try await divider()
            #expect(abs(d.share - 0.5) < 0.001)

            // drag: the divider goes where the pointer went, and the tab remembers the share
            try await app.drag(fromX: d.x, fromY: d.y, toX: d.x + 120, toY: d.y)
            try await app.waitUntil("the share grew") { ($0.feature("split")["sizes"]["col"].double ?? 0) > 0.55 }
            d = try await divider()
            // usable width: 1100 (the preview pane's edge) − 210 (the sidebar) = 890; the divider is at 210 + share × 889
            #expect(abs((210 + d.share * 889) - (d.x - 0.5)) < 2, "the divider is where the share says: \(d)")
            #expect(abs(d.x - 775.5) < 3, "…and where the pointer left it: \(d)")

            // no pane gets narrower than 240 pt
            try await app.drag(fromX: d.x, fromY: d.y, toX: 215, toY: d.y)
            try await app.waitUntil("the left pane is at its minimum") { abs(Self.visibleWidth(Self.frame($0.feature("split")["panes"].array[0])) - 240) < 2 }
            d = try await divider()
            try await app.drag(fromX: d.x, fromY: d.y, toX: 1095, toY: d.y)
            try await app.waitUntil("the right pane is at its minimum") {
                abs(Self.visibleWidth(Self.frame($0.feature("split")["panes"].array[1]), trailingEdge: Self.trailingEdge($0)) - 240) < 2
            }

            // double-click goes back to the middle
            d = try await divider()
            try await app.click(x: d.x, y: d.y, count: 2)
            try await app.waitUntil("the divider is in the middle again") { abs(($0.feature("split")["sizes"]["col"].double ?? 0) - 0.5) < 0.001 }

            // keys (and the same lines in View ▸ Split): 2 % of the space a step
            try await app.key("ctrl+opt+cmd+right")
            try await app.waitUntil("2 % more") { abs(($0.feature("split")["sizes"]["col"].double ?? 0) - 0.52) < 0.001 }
            try await app.key("ctrl+opt+cmd+left")
            try await app.key("ctrl+opt+cmd+left")
            try await app.waitUntil("2 % less than the middle") { abs(($0.feature("split")["sizes"]["col"].double ?? 0) - 0.48) < 0.001 }
            try await app.menu(["View", "Split", "Move Divider Right"])
            try await app.waitUntil("back at 50 %") { abs(($0.feature("split")["sizes"]["col"].double ?? 0) - 0.5) < 0.001 }
            // a split right has no row divider: those lines are dim and do nothing
            try await app.key("ctrl+opt+cmd+down")
            #expect(abs((try await Self.split(app)["sizes"]["row"].double ?? 0) - 0.5) < 0.0001)
            try await app.key("ctrl+opt+cmd+right")
            try await app.menu(["View", "Split", "Equalize Panes"])
            try await app.waitUntil("equalized") { abs(($0.feature("split")["sizes"]["col"].double ?? 0) - 0.5) < 0.001 }

            // VoiceOver moves a divider by setting the splitter's value: the tab keeps that, as it keeps a drag
            #expect(try await app.command("split.e2e-accessibility-divider"))
            try await app.waitUntil("the share follows the splitter") { abs(($0.feature("split")["sizes"]["col"].double ?? 0) - 0.6125) < 0.005 }
            d = try await divider()
            #expect(abs(d.x - 755.5) < 3, "…and the divider stays where VoiceOver put it: \(d)")
        }
    }

    @Test("in a grid the vertical divider is one line through both rows; the horizontal one moves the rows")
    func gridDividers() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.key("ctrl+cmd+4")
            try await Self.waitForLayout(app, "quad", panes: 4)
            var dividers = try await Self.split(app)["dividers"].array
            let columns = dividers.filter { $0["axis"].string == "column" }
            let row = try #require(dividers.first { $0["axis"].string == "row" })
            #expect(columns.count == 2)

            // drag the upper vertical divider: the lower one follows
            try await app.drag(fromX: columns[0]["x"].double ?? 0, fromY: columns[0]["yFromTop"].double ?? 0, toX: 500, toY: columns[0]["yFromTop"].double ?? 0)
            try await app.waitUntil("both vertical dividers moved") { ($0.feature("split")["sizes"]["col"].double ?? 1) < 0.4 }
            dividers = try await Self.split(app)["dividers"].array.filter { $0["axis"].string == "column" }
            #expect(abs((dividers[0]["x"].double ?? 0) - (dividers[1]["x"].double ?? -1)) <= 1, "one line: \(dividers)")
            let panes = try await Self.split(app)["panes"].array.map(Self.frame)
            #expect(abs(panes[0].width - panes[2].width) <= 1 && abs(panes[1].width - panes[3].width) <= 1, "\(panes)")

            // drag the horizontal divider down
            try await app.drag(fromX: 700, fromY: row["yFromTop"].double ?? 0, toX: 700, toY: (row["yFromTop"].double ?? 0) + 100)
            try await app.waitUntil("the rows moved") { ($0.feature("split")["sizes"]["row"].double ?? 0.5) > 0.6 }
            let moved = try await Self.split(app)["panes"].array.map(Self.frame)
            #expect(moved[0].height > moved[2].height + 100, "the top row is taller: \(moved)")
            // double-click it: the rows are equal again (and the columns keep their share)
            let now = try await Self.split(app)["dividers"].array.first { $0["axis"].string == "row" }
            try await app.click(x: 700, y: now?["yFromTop"].double ?? 0, count: 2)
            try await app.waitUntil("the rows are equal") { abs(($0.feature("split")["sizes"]["row"].double ?? 0) - 0.5) < 0.001 }
            #expect(try await Self.split(app)["sizes"]["col"].double ?? 1 < 0.4)
        }
    }

    @Test("a narrow window: panes keep 240 pt, the window's minimum grows with the layout and a layout that does not fit grows the window")
    func narrowWindow() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            #expect(try await Self.split(app)["windowMinSize"]["width"].double == 640)
            let screen = try #require(try await app.state().screens.first)
            // a small window, then four panes: the window grows to what they need
            _ = try await app.setFrame(CGRect(x: screen.minX + 60, y: screen.minY + 60, width: 660, height: 440))
            try await app.waitUntil("the window is small") { $0.windows[0].width < 700 }
            try await app.key("ctrl+cmd+4")
            try await Self.waitForLayout(app, "quad", panes: 4)
            let split = try await Self.split(app)
            let minimum = split["windowMinSize"]["width"].double ?? 0
            #expect(minimum >= 691, "the minimum covers the sidebar and two 240 pt columns: \(minimum)")
            let window = try #require(try await app.state().focusedWindow)
            #expect(window.width >= minimum - 0.5, "the window grew to fit: \(window.width) vs \(minimum)")
            let edge = Self.trailingEdge(try await app.state())
            for pane in split["panes"].array {
                #expect(Self.visibleWidth(Self.frame(pane), trailingEdge: edge) >= 239, "every pane keeps its width: \(pane)")
            }

            // …and back to one pane, the app's own minimum is back
            try await app.key("ctrl+cmd+1")
            try await Self.waitForLayout(app, "single", panes: 1)
            try await app.waitUntil("the minimum is the app's again") { $0.feature("split")["windowMinSize"]["width"].double == 640 }
        }
    }

    @Test("a window made too small for a split tab — by code, or behind another tab of the window — grows back to what its panes need")
    func tooSmallWindowGrowsBack() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let screen = try #require(try await app.state().screens.first)
            let small = CGRect(x: screen.minX + 60, y: screen.minY + 60, width: 650, height: 410)
            try await app.key("ctrl+cmd+4")
            try await Self.waitForLayout(app, "quad", panes: 4)
            let minimum = try await Self.split(app)["windowMinSize"]
            let (minWidth, minHeight) = (minimum["width"].double ?? 0, minimum["height"].double ?? 0)
            #expect(minWidth >= 691 && minHeight >= 437, "four panes need \(minWidth) × \(minHeight)")

            let fits: @Sendable (AppState) -> Bool = { state in
                guard let window = state.focusedWindow else { return false }
                return window.width >= minWidth - 0.5 && window.height >= minHeight - 0.5
            }
            func everyPaneHasItsMinimum() async throws {
                let edge = Self.trailingEdge(try await app.state())
                for pane in try await Self.split(app)["panes"].array {
                    let frame = Self.frame(pane)
                    #expect(Self.visibleWidth(frame, trailingEdge: edge) >= 239 && frame.height >= 159, "a pane under its minimum: \(pane)")
                }
            }

            // a frame the user's drag could never make (the minimum stops it), set by code: not kept
            _ = try await app.setFrame(small)
            try await app.waitUntil("the window is big enough for four panes again", fits)
            try await everyPaneHasItsMinimum()

            // a second tab with one pane may be that small; coming back to the split tab grows the window
            try await app.key("cmd+t")
            try await app.waitUntil("a second tab shows") { $0.focusedWindow?.tabs.count == 2 && $0.focusedWindow?.activeTab?.index == 1 }
            try await app.key("ctrl+cmd+1")
            try await Self.waitForLayout(app, "single", panes: 1)
            _ = try await app.setFrame(small)
            try await app.waitUntil("the single-pane tab keeps the small window") { ($0.focusedWindow?.width ?? 0) < 660 }
            try await app.key("ctrl+tab")
            try await app.waitUntil("the split tab shows") { $0.focusedWindow?.activeTab?.index == 0 }
            try await Self.waitForLayout(app, "quad", panes: 4)
            try await app.waitUntil("the window grew for the split tab", fits)
            try await everyPaneHasItsMinimum()
        }
    }

    @Test("resizing the window keeps every divider's line in the gap between its panes — no line is left across a pane")
    func dividerLinesFollowAResize() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.key("ctrl+cmd+4")
            try await Self.waitForLayout(app, "quad", panes: 4)
            let frame = try #require(try await app.state().focusedWindow?.frame)
            // the split view draws a divider's line as a layer of its own; `lineOffset` is how far that line is from the gap
            let lines = try await Self.split(app)["dividers"].array.map { $0["lineOffset"].double }
            #expect(lines.count == 3 && lines.allSatisfy { $0 != nil }, "the probe sees the three lines: \(lines)")
            func linesAreInPlace(_ what: String) async throws {
                try await app.waitUntil("\(what): the lines are between the panes") { state in
                    let dividers = state.feature("split")["dividers"].array
                    return dividers.count == 3 && dividers.allSatisfy { ($0["lineOffset"].double ?? 99) < 1 && abs(($0["share"].double ?? 0) - 0.5) < 0.01 }
                }
            }
            try await linesAreInPlace("at first")
            // narrower (down to the minimum), wider, lower: the split view resizes its panes in proportion and the grid puts them back
            // at the tab's share — of the visible area, so the proportional place is never the right one
            for (width, height) in [(820.0, frame.height), (640, frame.height), (1000, frame.height - 120), (frame.width, frame.height)] {
                let set = try await app.setFrame(CGRect(x: frame.minX, y: frame.minY, width: width, height: height))
                try await app.waitUntil("the window is \(width) wide (or its minimum)") { abs(($0.focusedWindow?.width ?? 0) - max(width, 691)) < 2 }
                try await linesAreInPlace("at \(set.width) × \(set.height)")
            }
            try await app.menu(["View", "Hide Sidebar"])
            try await app.waitUntil("the sidebar is hidden") { $0.focusedWindow?.sidebarCollapsed == true }
            try await linesAreInPlace("without the sidebar")
        }
    }

    @Test("hiding the sidebar gives the panes its room back; the shares stay")
    func sidebarToggle() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.key("ctrl+cmd+2")
            try await Self.waitForLayout(app, "right", panes: 2)
            let before = try await Self.paneFrame(app, 2)
            try await app.menu(["View", "Hide Sidebar"])
            try await app.waitUntil("the sidebar is hidden") { $0.focusedWindow?.sidebarCollapsed == true }
            try await app.waitUntil("the divider is in the middle of the whole window") {
                abs(($0.feature("split")["dividers"].array.first?["x"].double ?? 0) - 550) < 4
            }
            let after = try await Self.paneFrame(app, 2)
            #expect(after.width > before.width + 100, "pane 2 grew: \(before) → \(after)")
            #expect(try await Self.split(app)["sizes"]["col"].double == 0.5, "the share is the tab's and did not change")
            try await Self.showSidebar(app)
            try await app.waitUntil("the divider is back") { abs(($0.feature("split")["dividers"].array.first?["x"].double ?? 0) - 655.5) < 4 }
        }
    }

    // MARK: the preview pane (P1)

    @Test("the preview pane shows the active pane's selection, gives the panes its room back when it closes and steps aside when they need it")
    func previewFollowsTheActivePane() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let shows: @Sendable (String) -> @Sendable (AppState) -> Bool = { title in { $0.feature("preview")["title"].string == title } }
            let divider: @Sendable (AppState) -> Double = { $0.feature("split")["dividers"].array.first?["x"].double ?? 0 }
            try await app.waitUntil("the preview pane is open") { $0.feature("preview")["shown"].bool == true }
            try await app.key("ctrl+cmd+2")
            try await Self.waitForLayout(app, "right", panes: 2)

            // each pane its own selection; the preview is the active pane's — also when a key activates a pane and selects nothing
            try await Self.click(app, fx.path("notes.md"), inPane: 1)
            try await app.waitUntil("the preview shows pane 1's notes.md", shows("notes.md"))
            try await Self.click(app, fx.path("report.txt"), inPane: 2)
            try await app.waitUntil("the preview shows pane 2's report.txt", shows("report.txt"))
            try await app.key("cmd+alt+1")
            try await Self.waitForActive(app, 1)
            try await app.waitUntil("⌥⌘1: the preview is pane 1's again", shows("notes.md"))
            try await app.key("tab")
            try await Self.waitForActive(app, 2)
            try await app.waitUntil("Tab: the preview is pane 2's again", shows("report.txt"))

            // the shares are of what the panes show: the preview closing and opening moves the divider (1400 pt window, 210 pt sidebar,
            // 300 pt preview: the middle of 210…1100 is 655; without the preview, of 210…1400 it is 805)
            try await app.waitUntil("the divider is in the middle beside the preview") { abs(divider($0) - 655.5) < 4 }
            try await app.key("cmd+shift+p")
            try await app.waitUntil("the preview is closed") { $0.feature("preview")["shown"].bool == false }
            try await app.waitUntil("the panes took its room") { abs(divider($0) - 805.5) < 4 }
            try await app.key("cmd+shift+p")
            try await app.waitUntil("the preview is open again", shows("report.txt"))
            try await app.waitUntil("the panes gave its room back") { abs(divider($0) - 655.5) < 4 }

            // a window with no room for two 240 pt columns beside the preview: it steps aside (the user's wish stays), not over a pane
            let screen = try #require(try await app.state().screens.first)
            _ = try await app.setFrame(CGRect(x: screen.minX + 60, y: screen.minY + 60, width: 800, height: 580))
            try await app.waitUntil("the preview stepped aside for the panes") {
                $0.feature("preview")["shown"].bool == false && $0.feature("preview")["userWants"].bool == true
            }
            let edge = Self.trailingEdge(try await app.state())
            for pane in try await Self.split(app)["panes"].array {
                #expect(Self.visibleWidth(Self.frame(pane), trailingEdge: edge) >= 239, "every pane keeps its width: \(pane)")
            }
            try await app.key("ctrl+cmd+1")
            try await Self.waitForLayout(app, "single", panes: 1)
            try await app.waitUntil("one pane has room for the preview again") { $0.feature("preview")["shown"].bool == true }

            // four panes in a window made as small as they allow and then wider: the preview comes back (compact, 260 pt) and the
            // sidebar keeps its width — AppKit swings the sidebar out for a moment while the preview opens, which is not the user's width
            try await app.key("ctrl+cmd+4")
            try await Self.waitForLayout(app, "quad", panes: 4)
            _ = try await app.setFrame(CGRect(x: screen.minX + 60, y: screen.minY + 60, width: 650, height: 410))
            try await app.waitUntil("the window is as small as four panes allow, the preview away") {
                ($0.focusedWindow?.width ?? 0) < 700 && $0.feature("preview")["shown"].bool == false
            }
            _ = try await app.setFrame(CGRect(x: screen.minX + 60, y: screen.minY + 60, width: 1000, height: 580))
            try await app.waitUntil("the preview is back beside four panes") { $0.feature("preview")["shown"].bool == true }
            try await Task.sleep(for: .milliseconds(800))  // past the moment AppKit settles the sidebar
            let state = try await app.state()
            #expect(state.feature("preview")["shown"].bool == true, "the preview stays: \(state.feature("preview"))")
            #expect(state.feature("preview")["width"].double == 260, "four panes: the compact width")
            // the sidebar's edge is the leftmost vertical splitter (the grid's row divider is a horizontal one at x = 0)
            let sidebar = try await app.elements().filter { $0.role == "AXSplitter" && $0.frame.height > $0.frame.width }.map(\.frame.minX).min() ?? 0
            #expect(abs(sidebar - 209.5) < 2, "the sidebar keeps its width: its edge is at \(sidebar)")
            #expect((state.feature("split")["windowMinSize"]["width"].double ?? 0) < 700, "the minimum is still sidebar + two columns")
        }
    }

    // MARK: files between panes

    static func dropJob(_ userData: Fixture, urls: [String], pane: String, modifiers: [String] = [], entry: String? = nil) throws {
        var target: [String: Any] = ["background": true]
        if let entry { target = ["entry": entry] }
        let job: [String: Any] = ["urls": urls, "source": "own", "modifiers": modifiers, "phase": "drop", "target": target, "pane": pane]
        try JSONSerialization.data(withJSONObject: job).write(to: URL(fileURLWithPath: userData.path("e2e-drop.json")))
    }

    @Test("dragging files from one pane onto another moves them into that pane's folder (⌥ copies), onto a folder row goes into it")
    func dropBetweenPanes() async throws {
        let fx = try Fixture.make([
            "Left/one.txt": "1", "Left/two.txt": "2", "Left/three.txt": "3", "Right/existing.txt": "e", "Right/Sub/inner.txt": "i",
        ])
        let userData = try Fixture.make([:], prefix: "se-fixture-userdata")
        defer { fx.delete(); userData.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            try await app.key("ctrl+cmd+2")
            try await Self.waitForLayout(app, "right", panes: 2)
            try await Self.click(app, fx.path("Left"), inPane: 1, count: 2)
            try await Self.click(app, fx.path("Right"), inPane: 2, count: 2)
            try await app.waitUntil("one pane in Left, one in Right") {
                let p = $0.focusedWindow?.activeTab?.panes ?? []
                return p.count == 2 && p[0].path == fx.path("Left") && p[1].path == fx.path("Right")
            }
            let right = try await Self.split(app)["panes"].array[1]["id"].string ?? ""
            let left = try await Self.split(app)["panes"].array[0]["id"].string ?? ""

            // drop on pane 2's empty space: into Right, and the file leaves Left
            try Self.dropJob(userData, urls: [fx.path("Left/one.txt")], pane: right)
            #expect(try await app.command("dragdrop.e2e-drop"))
            try await app.waitUntil("one.txt moved to Right") { _ in
                FileManager.default.fileExists(atPath: fx.path("Right/one.txt")) && !FileManager.default.fileExists(atPath: fx.path("Left/one.txt"))
            }
            try await app.waitUntil("both panes list the change") {
                let p = $0.focusedWindow?.activeTab?.panes ?? []
                return p.count == 2 && !p[0].visibleNames.contains("one.txt") && p[1].visibleNames.contains("one.txt")
            }

            // ⌥ copies
            try Self.dropJob(userData, urls: [fx.path("Left/two.txt")], pane: right, modifiers: ["opt"])
            #expect(try await app.command("dragdrop.e2e-drop"))
            try await app.waitUntil("two.txt copied") { _ in FileManager.default.fileExists(atPath: fx.path("Right/two.txt")) }
            #expect(FileManager.default.fileExists(atPath: fx.path("Left/two.txt")), "a copy leaves the original")

            // onto a folder row of the other pane: into that folder
            try Self.dropJob(userData, urls: [fx.path("Left/three.txt")], pane: right, entry: fx.path("Right/Sub"))
            #expect(try await app.command("dragdrop.e2e-drop"))
            try await app.waitUntil("three.txt is in Sub") { _ in FileManager.default.fileExists(atPath: fx.path("Right/Sub/three.txt")) }

            // and back the other way
            try Self.dropJob(userData, urls: [fx.path("Right/existing.txt")], pane: left)
            #expect(try await app.command("dragdrop.e2e-drop"))
            try await app.waitUntil("existing.txt moved to Left") { _ in FileManager.default.fileExists(atPath: fx.path("Left/existing.txt")) }
        }
    }

    @Test("copy in one pane, paste into the other: ⌘C ⌘V go to the active pane's folder")
    func pasteIntoTheOtherPane() async throws {
        let fx = try Fixture.make(["Left/one.txt": "1", "Left/two.txt": "2", "Right/existing.txt": "e"])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.key("ctrl+cmd+2")
            try await Self.waitForLayout(app, "right", panes: 2)
            try await Self.click(app, fx.path("Left"), inPane: 1, count: 2)
            try await Self.click(app, fx.path("Right"), inPane: 2, count: 2)
            try await app.waitUntil("panes are in place") { ($0.focusedWindow?.activeTab?.panes.map(\.path)) == [fx.path("Left"), fx.path("Right")] }

            try await Self.click(app, fx.path("Left/one.txt"), inPane: 1)
            try await app.waitUntil("pane 1 is active with one.txt") { $0.feature("split")["active"].int == 1 && $0.pane.selectedNames == ["one.txt"] }
            try await app.key("cmd+c")
            // go to the other pane by keyboard and paste
            try await app.key("tab")
            try await Self.waitForActive(app, 2)
            try await app.key("cmd+v")
            try await app.waitUntil("one.txt arrived in Right") { _ in FileManager.default.fileExists(atPath: fx.path("Right/one.txt")) }
            #expect(FileManager.default.fileExists(atPath: fx.path("Left/one.txt")), "a copy: the original stays")
            try await app.waitUntil("pane 2 lists it") { ($0.focusedWindow?.activeTab?.panes[1].visibleNames ?? []).contains("one.txt") }
            #expect(!(try await Self.panes(app))[0].visibleNames.contains("existing.txt"))
        }
    }

    // MARK: the window acts on the active pane

    @Test("the status bar, New Folder, Select All and the view switch act on the active pane; each strip says its own count")
    func commandsActOnTheActivePane() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.key("ctrl+cmd+2")
            try await Self.waitForLayout(app, "right", panes: 2)
            try await Self.click(app, fx.path("Beta"), inPane: 2, count: 2)
            try await app.waitUntil("pane 2 is in Beta") { ($0.focusedWindow?.activeTab?.panes[1].path) == fx.path("Beta") }

            // pane 1 (root: Alpha, Beta, Gamma, notes.md, report.txt = 5 items): select two rows
            try await Self.click(app, fx.path("notes.md"), inPane: 1)
            try await Self.click(app, fx.path("report.txt"), inPane: 1, modifiers: [.cmd])
            try await app.waitUntil("two selected in pane 1") { $0.feature("split")["active"].int == 1 && $0.pane.selectionCount == 2 }
            try await app.waitForText(identifier: "status.item-count", equals: "5 items")
            try await app.waitForText(identifier: "status.selection", equals: "2 selected")
            #expect(try await app.element(identifier: "status.panes") == nil, "the bar has no line about the panes (the owner had it removed): the frame and the header mark the active one")

            // the other pane, with the keyboard: the bar tells about it (3 items, nothing selected)
            try await app.key("tab")
            try await Self.waitForActive(app, 2)
            try await app.waitForText(identifier: "status.item-count", equals: "3 items")
            #expect(try await app.element(identifier: "status.selection") == nil, "pane 2 has nothing selected")
            // …while each strip keeps saying its own: "5 items · 2 selected" / "3 items"
            let counts = try await app.elements().filter { $0.identifier == "split.count" }.sorted { $0.frame.minX < $1.frame.minX }.map(\.text)
            #expect(counts == ["5 items · 2 selected", "3 items"], "\(counts)")

            // ⌘A selects in the active pane only
            try await app.key("cmd+a")
            try await app.waitUntil("pane 2 selected all") { ($0.focusedWindow?.activeTab?.panes[1].selectionCount) == 3 }
            #expect(try await Self.panes(app)[0].selectionCount == 2)

            // the view switch (⌘1) changes the active pane's view only
            try await app.key("cmd+1")
            try await app.waitUntil("pane 2 shows icons") { ($0.focusedWindow?.activeTab?.panes[1].viewMode) == "icon" }
            #expect(try await Self.panes(app)[0].viewMode == "list")

            // ⇧⌘N makes the folder where the active pane is
            try await app.key("cmd+shift+n")
            try await app.waitUntil("a new folder in Beta") { _ in
                ((try? FileManager.default.contentsOfDirectory(atPath: fx.path("Beta"))) ?? []).contains { $0.hasPrefix("untitled folder") }
            }
            let root = (try? FileManager.default.contentsOfDirectory(atPath: fx.path)) ?? []
            #expect(!root.contains { $0.hasPrefix("untitled folder") }, "not in pane 1's folder: \(root)")
            try await app.key("return")
        }
    }

    @Test("undo in a split window: a folder renamed in one pane takes the other pane along, ⌘Z brings both back; what ⌘Z moves back is selected in the pane that shows it")
    func undoInASplitWindow() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            func paths() async throws -> [String] { try await Self.panes(app).map(\.path) }
            try await app.key("ctrl+cmd+2")
            try await Self.waitForLayout(app, "right", panes: 2)
            try await Self.click(app, fx.path("Alpha"), inPane: 2, count: 2)
            try await app.waitUntil("pane 2 is in Alpha") { ($0.focusedWindow?.activeTab?.panes.map(\.path)) == [fx.path, fx.path("Alpha")] }

            // pane 1 renames the folder pane 2 is in: pane 2 follows, and ⌘Z takes both back
            try await Self.click(app, fx.path("Alpha"), inPane: 1)
            try await Self.waitForActive(app, 1)
            try await app.key("return")
            try await app.waitUntil("the rename field is up") { $0.feature("fileops")["rename"]["path"].string == fx.path("Alpha") }
            try await app.type("Omega")
            try await app.key("return")
            try await app.waitUntil("pane 2 followed the rename") { ($0.focusedWindow?.activeTab?.panes.map(\.path)) == [fx.path, fx.path("Omega")] }
            try await app.key("cmd+z")
            try await app.waitUntil("⌘Z: the folder and pane 2 are back") {
                ($0.focusedWindow?.activeTab?.panes.map(\.path)) == [fx.path, fx.path("Alpha")] && FileManager.default.fileExists(atPath: fx.path("Alpha/a1.txt"))
            }
            #expect(try await Self.split(app)["paneCount"].int == 2)

            // move a file from pane 1's folder into pane 2's; undo it from pane 2: it is back — and selected — in pane 1
            try await Self.click(app, fx.path("report.txt"), inPane: 1)
            try await app.key("cmd+c")
            try await Self.click(app, fx.path("Alpha/a1.txt"), inPane: 2)
            try await Self.waitForActive(app, 2)
            try await app.key("cmd+opt+v")
            try await app.waitUntil("moved into pane 2's folder") { _ in
                FileManager.default.fileExists(atPath: fx.path("Alpha/report.txt")) && !FileManager.default.fileExists(atPath: fx.path("report.txt"))
            }
            // pane 1 selects something else meanwhile (its old selection must not pass for the one undo makes), then back to pane 2
            try await Self.click(app, fx.path("notes.md"), inPane: 1)
            try await app.waitUntil("pane 1 has another selection") { ($0.focusedWindow?.activeTab?.panes.first?.selectedNames) == ["notes.md"] }
            try await Self.click(app, fx.path("Alpha/a1.txt"), inPane: 2)
            try await Self.waitForActive(app, 2)
            try await app.key("cmd+z")
            try await app.waitUntil("⌘Z from pane 2: back in pane 1's folder, selected there") {
                FileManager.default.fileExists(atPath: fx.path("report.txt")) && ($0.focusedWindow?.activeTab?.panes.first?.selectedNames) == ["report.txt"]
            }
            #expect(try await Self.activeNumber(app) == 2, "undo does not change the pane the user is in")
        }
    }

    @Test("selecting never lays the pane grid out again, with one pane or with several (a layout of it for every click doubled the click in a big folder)")
    func selectingDoesNotLayTheGridOut() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            func passes() async throws -> Int { try #require(try await Self.split(app)["layoutPasses"].int) }
            func selectAround(_ pane: Int, _ what: String) async throws {
                let before = try await passes()
                try await Self.click(app, fx.path("notes.md"), inPane: pane)
                try await app.waitUntil("notes.md is selected") { $0.pane.selectedNames == ["notes.md"] }
                try await app.key("cmd+a")
                try await app.waitUntil("everything is selected") { $0.pane.selectionCount == $0.pane.visibleCount }
                try await Self.click(app, fx.path("report.txt"), inPane: pane)
                try await app.waitUntil("report.txt is selected") { $0.pane.selectedNames == ["report.txt"] }
                #expect(try await passes() == before, "\(what): a selection is none of the grid's business")
            }
            try await selectAround(1, "one pane")

            let single = try await passes()
            try await app.key("ctrl+cmd+2")
            try await Self.waitForLayout(app, "right", panes: 2)
            #expect(try await passes() > single, "a layout change does lay the grid out")
            try await selectAround(1, "two panes")
            let split = try await passes()
            try await app.key("cmd+opt+2")
            try await Self.waitForActive(app, 2)
            #expect(try await passes() == split, "neither is changing the active pane")
        }
    }

    @Test("the Drop Stack (DS1) in a split window: it collects the active pane's selection, and what Move all to… brings is listed and selected in the pane that shows the folder; ⌘Z takes it back to the other pane")
    func dropStackInASplitWindow() async throws {
        let world = try DS1_DropStackTests.World()
        defer { world.delete() }
        try await world.run { app in
            try await app.key("ctrl+cmd+2")
            try await Self.waitForLayout(app, "right", panes: 2)
            try await Self.click(app, world.path("A"), inPane: 1, count: 2)
            try await Self.click(app, world.path("Dest"), inPane: 2, count: 2)
            try await app.waitUntil("pane 1 in A, pane 2 in Dest") { ($0.focusedWindow?.activeTab?.panes.map(\.path)) == [world.path("A"), world.path("Dest")] }

            // pane 1 selects two files and is the active pane: File ▸ Add to Drop Stack takes ITS selection
            try await Self.click(app, world.path("A/one.txt"), inPane: 1)
            try await Self.click(app, world.path("A/two.txt"), inPane: 1, modifiers: [.cmd])
            try await app.waitUntil("two selected in pane 1") { $0.feature("split")["active"].int == 1 && $0.pane.selectionCount == 2 }
            #expect(try await app.command("dropstack.add"))
            try await DS1_DropStackTests.waitForStack(app, [world.path("A/one.txt"), world.path("A/two.txt")])
            // the other pane, with nothing selected: there is nothing to add from it
            try await app.key("cmd+opt+2")
            try await Self.waitForActive(app, 2)
            #expect(try await app.menu(["File", "Add to Drop Stack"], perform: false).enabled == false, "pane 2 has no selection")

            // Move all to… the folder pane 2 shows: the files leave pane 1's list, arrive in pane 2's and are selected there
            try world.answerPicker(with: world.path("Dest"))
            try await DS1_DropStackTests.pressButton(app, "dropstack.move-all")
            try await DS1_DropStackTests.waitForStack(app, [])
            #expect(world.exists("Dest/one.txt") && world.exists("Dest/two.txt") && !world.exists("A/one.txt") && !world.exists("A/two.txt"))
            try await app.waitUntil("pane 2 lists and selects what arrived; pane 1 no longer lists it") {
                let panes = $0.focusedWindow?.activeTab?.panes ?? []
                return panes.count == 2 && panes[1].selectedNames.sorted() == ["one.txt", "two.txt"]
                    && !panes[0].visibleNames.contains("one.txt") && !panes[0].visibleNames.contains("two.txt")
            }
            #expect(try await Self.activeNumber(app) == 2, "the move does not change the pane the user is in")
            #expect(try await app.state().feature("split")["paneCount"].int == 2)

            // ⌘Z: back in A — listed and selected in pane 1, which shows that folder
            try await Self.click(app, world.path("Dest/one.txt"), inPane: 2)
            try await app.key("cmd+z")
            try await app.waitUntil("⌘Z: the files are back in A, selected in pane 1") {
                world.exists("A/one.txt") && world.exists("A/two.txt")
                    && ($0.focusedWindow?.activeTab?.panes.first?.selectedNames.sorted()) == ["one.txt", "two.txt"]
            }
            #expect(!world.exists("Dest/one.txt") && !world.exists("Dest/two.txt"))
        }
    }

    @Test("⌘F searches the active pane only; the other pane keeps its list; Esc brings the folder back")
    func searchActsOnTheActivePane() async throws {
        let fx = try Fixture.make([
            "Left/auth-notes.txt": "x", "Left/readme.md": "x", "Left/sub/auth.ts": "x",
            "Right/other.txt": "x", "Right/auth-right.txt": "x", "Right/more.txt": "x",
        ])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            try await app.key("ctrl+cmd+2")
            try await Self.waitForLayout(app, "right", panes: 2)
            try await Self.click(app, fx.path("Left"), inPane: 1, count: 2)
            try await Self.click(app, fx.path("Right"), inPane: 2, count: 2)
            try await app.waitUntil("panes are in place") { ($0.focusedWindow?.activeTab?.panes.map(\.path)) == [fx.path("Left"), fx.path("Right")] }
            try await Self.waitForActive(app, 2)

            try await app.searchFor("auth")
            let search = try await app.search()
            #expect(search["results"].strings.map { ($0 as NSString).lastPathComponent } == ["auth-right.txt"], "pane 2 searched its own folder: \(search["results"])")
            // pane 1 still lists its folder; the search results are pane 2's
            let panes = try await Self.panes(app)
            #expect(panes[0].path == fx.path("Left") && panes[0].visibleNames.sorted() == ["auth-notes.txt", "readme.md", "sub"])
            #expect(try await Self.activeNumber(app) == 2)

            try await app.key("escape")
            try await app.waitUntil("pane 2 lists its folder again") { ($0.focusedWindow?.activeTab?.panes[1].visibleNames.sorted()) == ["auth-right.txt", "more.txt", "other.txt"] }
        }
    }

    // MARK: remembered

    @Test("the layout, the divider sizes, each pane's folder and the active pane come back after a relaunch — per tab")
    func rememberedAcrossARelaunch() async throws {
        let fx = try Fixture.make(Self.tree)
        let elsewhere = try Fixture.make(["Other/o.txt": "o"])
        let home = try Fixture.makeHome()
        let userData = try N2_TabsAndWindowsTests.makeUserData()
        defer { fx.delete(); elsewhere.delete(); home.delete(); try? FileManager.default.removeItem(at: userData) }

        var share = (col: 0.0, row: 0.0)
        let first = try await SuperExplorerApp.launch(startPath: fx.path, home: home.path, userData: userData.path)
        do {
            try await first.key("ctrl+cmd+4")
            try await Self.waitForLayout(first, "quad", panes: 4)
            try await Self.click(first, fx.path("Alpha"), inPane: 2, count: 2)
            try await first.waitUntil("pane 2 in Alpha") { ($0.focusedWindow?.activeTab?.panes[1].path) == fx.path("Alpha") }
            // dividers: the vertical one by mouse, the horizontal one by keys
            let columns = try await Self.split(first)["dividers"].array.filter { $0["axis"].string == "column" }
            try await first.drag(fromX: columns[0]["x"].double ?? 0, fromY: columns[0]["yFromTop"].double ?? 0, toX: 500, toY: columns[0]["yFromTop"].double ?? 0)
            try await first.waitUntil("the columns moved") { ($0.feature("split")["sizes"]["col"].double ?? 1) < 0.4 }
            for _ in 0..<3 { try await first.key("ctrl+opt+cmd+down") }
            try await first.waitUntil("the rows moved") { abs(($0.feature("split")["sizes"]["row"].double ?? 0) - 0.56) < 0.001 }
            try await Self.click(first, fx.path("Beta"), inPane: 3, count: 2)
            try await first.waitUntil("pane 3 is active in Beta") { $0.feature("split")["active"].int == 3 && $0.pane.path == fx.path("Beta") }

            // a second tab keeps its own layout: split right there
            try await first.key("cmd+t")
            try await first.waitUntil("a second tab") { $0.focusedWindow?.tabs.count == 2 }
            try await first.key("ctrl+cmd+3")
            try await Self.waitForLayout(first, "down", panes: 2)
            try await first.key("cmd+shift+[")
            try await first.waitUntil("back on tab 0, still four panes") { $0.focusedWindow?.activeTab?.index == 0 && $0.feature("split")["layout"].string == "quad" }
            let sizes = try await Self.split(first)["sizes"]
            share = (sizes["col"].double ?? 0, sizes["row"].double ?? 0)

            try await N2_TabsAndWindowsTests.waitForSession(userData, "the tab's layout and dividers are saved") { file in
                let tabs = N2_TabsAndWindowsTests.sessionWindows(file).first.map(N2_TabsAndWindowsTests.sessionTabs) ?? []
                guard tabs.count == 2 else { return false }
                let split = tabs[0]["split"] as? [String: Any]
                return tabs[0]["layout"] as? String == "quad" && tabs[1]["layout"] as? String == "down"
                    && abs((split?["col"] as? Double ?? 0) - share.col) < 0.0001 && abs((split?["row"] as? Double ?? 0) - share.row) < 0.0001
            }
        } catch {
            await first.quit()
            throw error
        }
        await first.quit()
        #expect(share.col < 0.4 && abs(share.row - 0.56) < 0.001)

        // a different start folder: the saved session wins
        let second = try await SuperExplorerApp.launch(startPath: elsewhere.path, home: home.path, userData: userData.path)
        do {
            let state = try await second.state()
            let tabs = state.windows.first?.tabs ?? []
            #expect(tabs.count == 2, "both tabs are back")
            let quad = try #require(tabs.first { $0.panes.count == 4 })
            #expect(quad.panes.map(\.path) == [fx.path, fx.path("Alpha"), fx.path("Beta"), fx.path], "each pane's folder: \(quad.panes.map(\.path))")
            #expect(quad.panes.map { $0.json["active"].bool == true } == [false, false, true, false], "the active pane is the same")
            let down = try #require(tabs.first { $0.panes.count == 2 })
            #expect(down.panes.count == 2)
            // the tab that shows is tab 0 (the quad): the sizes are the ones that were dragged
            try await Self.waitForLayout(second, "quad", panes: 4)
            let split = try await Self.split(second)
            #expect(abs((split["sizes"]["col"].double ?? 0) - share.col) < 0.0001 && abs((split["sizes"]["row"].double ?? 0) - share.row) < 0.0001)
            let dividers = split["dividers"].array
            let col = try #require(dividers.first { $0["axis"].string == "column" })
            let row = try #require(dividers.first { $0["axis"].string == "row" })
            // the dividers are where the shares say: 210 + share × (usable − 1) across — four panes: the compact 260 pt preview pane, so
            // 1400 − 210 − 260 = 930 — and 52 (the toolbar) + share × (usable − 1) down
            let usable = Self.trailingEdge(try await second.state()) - 210
            #expect(abs(usable - 930) < 1, "the panes show 210…1140: \(usable)")
            #expect(abs((col["x"].double ?? 0) - (210 + share.col * (usable - 1) + 0.5)) < 3, "\(col)")
            #expect(abs((col["share"].double ?? 0) - share.col) < 0.003 && abs((row["share"].double ?? 0) - share.row) < 0.003)
            // and the other tab is a split down
            try await second.key("cmd+shift+]")
            try await Self.waitForLayout(second, "down", panes: 2)
        } catch {
            await second.quit()
            throw error
        }
        await second.quit()
    }

    // MARK: how it looks

    @Test("screenshots: a split right and four panes, light and dark", .needsAwakeDisplay)
    func screenshots() async throws {
        let fx = try Fixture.make([
            "Projects/Atlas/readme.md": "# Atlas", "Projects/Atlas/main.swift": "print(1)", "Projects/Beacon/notes.txt": "n",
            "Projects/Notes.md": "# notes", "Projects/Roadmap.pdf": "pdf", "Projects/budget.csv": "a,b",
            "Documents/Letter.txt": "dear", "Documents/Invoice.pdf": "pdf", "Documents/Contracts/lease.pdf": "x",
            "Downloads/archive.zip": "zip", "Downloads/photo.jpg": "jpg", "Downloads/setup.dmg": "dmg",
            "Pictures/holiday.png": "png", "Pictures/Trip/a.png": "a",
        ])
        defer { fx.delete() }
        for (appearance, suffix) in [(Appearance.light, "light"), (Appearance.dark, "dark")] {
            try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), appearance: appearance) { app in
                try await app.key("ctrl+cmd+2")
                try await Self.waitForLayout(app, "right", panes: 2)
                // pane 2 goes to Documents (via its own path: up, then into Documents)
                try await app.key("tab")
                try await Self.waitForActive(app, 2)
                try await app.key("cmd+up")
                try await app.waitUntil("pane 2 is up") { ($0.focusedWindow?.activeTab?.panes[1].path) == fx.path }
                try await Self.click(app, fx.path("Documents"), inPane: 2, count: 2)
                try await app.waitUntil("pane 2 is in Documents") { ($0.focusedWindow?.activeTab?.panes[1].path) == fx.path("Documents") }
                try await Self.click(app, fx.path("Documents/Invoice.pdf"), inPane: 2)
                // a click this soon after the double-click that opened the folder is selected half a second late (the table's own
                // click recognizers; on main as well): the picture waits for it
                try await app.waitUntil("Invoice.pdf is selected in pane 2") { ($0.focusedWindow?.activeTab?.panes[1].selectedNames) == ["Invoice.pdf"] }
                try await app.waitUntil("the preview shows it") { $0.feature("preview")["title"].string == "Invoice.pdf" }
                try await Self.shot(app, "SP1-split-right-\(suffix)")

                try await app.key("ctrl+cmd+4")
                try await Self.waitForLayout(app, "quad", panes: 4)
                // the new panes are copies of the active one (Documents): pane 3 goes into Contracts, pane 4 up and into icons
                try await Self.click(app, fx.path("Documents/Contracts"), inPane: 3, count: 2)
                try await app.waitUntil("pane 3 is in Contracts") { ($0.focusedWindow?.activeTab?.panes[2].path) == fx.path("Documents/Contracts") }
                try await app.key("tab")
                try await Self.waitForActive(app, 4)
                try await app.key("cmd+up")
                try await app.key("cmd+1")
                try await app.waitUntil("pane 4 shows icons in the folder above") {
                    let p = $0.focusedWindow?.activeTab?.panes[3]
                    return p?.viewMode == "icon" && p?.path == fx.path
                }
                try await Self.click(app, fx.path("Pictures"), inPane: 4)
                try await app.waitUntil("Pictures is selected in pane 4") { ($0.focusedWindow?.activeTab?.panes[3].selectedNames) == ["Pictures"] }
                try await app.waitUntil("the preview shows it") { $0.feature("preview")["title"].string == "Pictures" }
                try await Self.shot(app, "SP1-split-four-\(suffix)")
            }
        }
    }
}
