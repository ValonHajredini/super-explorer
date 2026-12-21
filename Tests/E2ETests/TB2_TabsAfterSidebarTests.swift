import E2EKit
import Foundation
import Testing

/// TB2 — The tabs in the title bar start where the sidebar ends (the content area's left edge), not under the window's close /
/// minimise / zoom buttons. They follow the sidebar live (divider drag, ⌃⌘S, window resize); with the sidebar hidden they keep clear
/// of the buttons. "+", tab dragging, file drops on tabs, the title bar's capsules and the empty part of the row work as in TB1.
@Suite("TB2 · Tabs start after the sidebar", .serialized)
struct TB2_TabsAfterSidebarTests {
    static let tree: [String: Fixture.Node] = ["Alpha/a.txt": "a", "Beta": .folder, "Gamma": .folder, "notes.md": "# notes"]

    static func strip(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("tabs")["strip"] }

    /// The sidebar's divider as the user sees it (the first splitter of the window), and the first tab.
    static func divider(_ app: SuperExplorerApp) async throws -> UIElement {
        try #require(try await app.elements().filter { $0.role == "AXSplitter" }.min { $0.frame.minX < $1.frame.minX })
    }

    static func firstTab(_ app: SuperExplorerApp) async throws -> UIElement {
        try #require(try await app.elements().first { $0.identifier == "tab:0" })
    }

    /// Wait until the first tab's left edge is `x` (±1 pt).
    static func waitFirstTab(_ app: SuperExplorerApp, at x: @escaping @Sendable () async throws -> Double, _ what: String) async throws {
        let deadline = Date().addingTimeInterval(6)
        while true {
            let tab = try await firstTab(app).frame.minX, want = try await x()
            if abs(tab - want) <= 1 { return }
            if Date() > deadline { throw E2EError.timeout("\(what): the first tab starts at \(tab), expected \(want)") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test("with the sidebar shown the first tab starts at the sidebar's right edge, beyond the window's buttons")
    func startsAtTheSidebarEdge() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            try await app.click(identifier: "tab.new-button")
            try await TB1_TitleTabsTests.waitForStrip(app, [fx.name, fx.name], active: 1, "two tabs")
            try await Self.waitFirstTab(app, at: { try await Self.divider(app).frame.midX }, "a new window settles")
            let first = try await Self.firstTab(app)
            let divider = try await Self.divider(app)
            let strip = try await Self.strip(app)
            // the sidebar's divider is the edge the user sees: where the content area begins
            #expect(abs(first.frame.minX - divider.frame.midX) <= 1, "first tab \(first.frame), sidebar divider \(divider.frame), \(strip)")
            #expect(strip["leading"].double ?? 0 > (strip["clearOfWindowButtons"].double ?? 0) + 40, "\(strip)")
            #expect(abs((strip["sidebarEdge"].double ?? -1) - first.frame.minX) <= 1, "\(strip) \(first.frame)")
            // the buttons have the title bar's left corner to themselves
            let buttons = try await app.elements().filter { $0.frame.minY < 12 && $0.frame.maxX < 90 && $0.role == "AXButton" }
            #expect(buttons.count == 3 && (buttons.map(\.frame.maxX).max() ?? 999) + 40 < first.frame.minX, "\(buttons.map(\.frame))")
        }
    }

    @Test("dragging the sidebar's divider moves the start of the tabs with it, the window's width changes nothing about it")
    func followsTheDivider() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            try await app.click(identifier: "tab.new-button")
            try await TB1_TitleTabsTests.waitForStrip(app, [fx.name, fx.name], active: 1, "two tabs")
            let before = try await Self.firstTab(app).frame.minX
            let divider = try await Self.divider(app)
            try await app.drag(fromX: divider.frame.midX, fromY: 400, toX: divider.frame.midX + 70, toY: 400)
            try await Self.waitFirstTab(app, at: { try await Self.divider(app).frame.midX }, "after widening the sidebar")
            let wider = try await Self.firstTab(app).frame.minX
            #expect(wider > before + 40, "the tabs moved right with the divider: \(before) → \(wider)")
            let narrower = try await Self.divider(app)
            try await app.drag(fromX: narrower.frame.midX, fromY: 400, toX: narrower.frame.midX - 60, toY: 400)
            try await Self.waitFirstTab(app, at: { try await Self.divider(app).frame.midX }, "after narrowing the sidebar")
            #expect(try await Self.firstTab(app).frame.minX < wider - 30)

            // a resize of the window keeps the tabs at the sidebar's edge
            let frame = try #require(try await app.state().focusedWindow).frame
            _ = try await app.setFrame(CGRect(x: frame.minX, y: frame.minY, width: 900, height: frame.height))
            try await Self.waitFirstTab(app, at: { try await Self.divider(app).frame.midX }, "after narrowing the window")
        }
    }

    @Test("View ▸ Hide Sidebar: the tabs keep clear of the window's buttons; Show Sidebar brings them back to the sidebar's edge")
    func hidingTheSidebar() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            try await app.click(identifier: "tab.new-button")
            try await TB1_TitleTabsTests.waitForStrip(app, [fx.name, fx.name], active: 1, "two tabs")
            let shown = try await Self.firstTab(app).frame.minX
            try await app.menu(["View", "Hide Sidebar"])
            try await app.waitUntil("the sidebar is hidden") { $0.focusedWindow?.sidebarCollapsed == true }
            try await Self.waitFirstTab(app, at: { try await app.state().feature("pathbar")["item"]["earliestX"].double ?? -1 }, "sidebar hidden: at the address bar (TB3)")
            // it followed the sidebar's slide, step by step (the strip lays out at every frame of it), never jumping
            let trail = try await Self.strip(app)["trail"].array.compactMap(\.double)
            let slide = try #require(trail.lastIndex(of: shown))
            let steps = Array(trail[slide...])
            #expect(steps.count >= 2 && steps == steps.sorted(by: >), "the tabs slid left with the sidebar: \(steps)")
            let hidden = try await Self.firstTab(app)
            let buttons = try await app.elements().filter { $0.frame.minY < 12 && $0.frame.maxX < 90 && $0.role == "AXButton" }
            let zoom = try #require(buttons.max { $0.frame.maxX < $1.frame.maxX })
            #expect(hidden.frame.minX >= zoom.frame.maxX + 8, "tab \(hidden.frame) is clear of the zoom button \(zoom.frame)")
            #expect(hidden.frame.minX < shown - 10)
            try await app.screenshot("TB2-sidebar-hidden")

            try await SplitViewTests.showSidebar(app)
            try await Self.waitFirstTab(app, at: { shown }, "sidebar shown again")
            let back = try await Self.strip(app)["trail"].array.compactMap(\.double)
            let rise = Array(back[try #require(back.lastIndex(of: hidden.frame.minX))...])
            #expect(rise.count >= 2 && rise == rise.sorted(), "the tabs slid right with the sidebar: \(rise)")
        }
    }

    @Test("+ opens a tab, a tab can be dragged along the strip, a file dropped on a tab goes into its folder")
    func stillWorks() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        let userData = try Fixture.make([:], prefix: "se-userdata")
        defer { fx.delete(); home.delete(); userData.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData.path) { app in
            try await app.click(identifier: "tab.new-button")
            try await app.doubleClick(identifier: "entry:\(fx.path("Gamma"))")
            try await app.click(identifier: "tab.new-button")
            try await app.key("cmd+up")
            try await app.doubleClick(identifier: "entry:\(fx.path("Beta"))")
            try await TB1_TitleTabsTests.waitForStrip(app, [fx.name, "Gamma", "Beta"], active: 2, "three tabs")

            // drag the first tab past the last
            let elements = try await app.elements()
            let first = try #require(elements.first { $0.identifier == "tab:0" })
            let last = try #require(elements.first { $0.identifier == "tab:2" })
            try await app.drag(fromX: first.frame.midX, fromY: first.frame.midY, toX: last.frame.maxX + 10, toY: first.frame.midY)
            try await TB1_TitleTabsTests.waitForStrip(app, ["Gamma", "Beta", fx.name], active: 2, "the dragged tab is last")
            try await Self.waitFirstTab(app, at: { try await Self.divider(app).frame.midX }, "the strip still starts at the sidebar")

            // a file dropped on the Gamma tab (now first) goes into Gamma
            try await app.click(identifier: "tab:0")
            try await TB1_TitleTabsTests.waitForStrip(app, ["Gamma", "Beta", fx.name], active: 0, "Gamma shows")
            try await app.click(identifier: "tab:2")
            try await TB1_TitleTabsTests.waitForStrip(app, ["Gamma", "Beta", fx.name], active: 2, "the fixture folder shows")
            let gamma = try await Self.firstTab(app)
            let job: [String: Any] = [
                "urls": [fx.path("notes.md")], "source": "own", "phase": "drop",
                "target": ["point": [gamma.frame.midX, gamma.frame.midY]],
            ]
            try JSONSerialization.data(withJSONObject: job).write(to: URL(fileURLWithPath: userData.path("e2e-drop.json")))
            #expect(try await app.command("dragdrop.e2e-drop"))
            let outcome = try await app.state().feature("dragdrop")["e2e"]
            #expect(outcome["error"].string == nil && outcome["operation"].string == "move", "\(outcome)")
            try await app.waitUntil("notes.md left the folder") { !$0.pane.visibleNames.contains("notes.md") }
            #expect(FileManager.default.fileExists(atPath: fx.path("Gamma/notes.md")))
        }
    }

    @Test("the empty row to the left of the first tab is the title bar's: a click there changes nothing, and nothing takes a drop")
    func emptyPartIsTheTitleBars() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            try await app.click(identifier: "tab.new-button")
            try await TB1_TitleTabsTests.waitForStrip(app, [fx.name, fx.name], active: 1, "two tabs")
            let strip = try await Self.strip(app)
            #expect(strip["emptyLeadDragsWindow"].bool == true, "the strip lets the window be dragged by its empty part")
            #expect(strip["registeredForDrops"].bool == false)
            let first = try await Self.firstTab(app)
            try await app.click(x: first.frame.minX - 20, y: 12)
            try await Task.sleep(for: .milliseconds(300))
            #expect(try await app.state().focusedWindow?.activeTab?.index == 1, "no tab was chosen by a click on the empty row")
        }
    }

    @Test("a narrow window: the tabs shrink, \"+\" and the capsules stay inside the window and clear of the tabs")
    func narrowWindow() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            for _ in 0..<5 { try await app.key("cmd+t") }
            try await app.waitUntil("six tabs") { $0.focusedWindow?.tabs.count == 6 }
            let frame = try #require(try await app.state().focusedWindow).frame
            let narrow = try await app.setFrame(CGRect(x: frame.minX, y: frame.minY, width: 700, height: frame.height))
            let deadline = Date().addingTimeInterval(6)
            while true {
                let plus = try await app.elements().first { $0.identifier == "tab.new-button" }
                let strip = try await Self.strip(app)
                let firstX = strip["firstTabX"].double ?? 0
                if let plus, plus.frame.maxX <= narrow.width, firstX > (strip["clearOfWindowButtons"].double ?? 0) { break }
                if Date() > deadline { throw E2EError.timeout("+ stays inside the window: \(String(describing: plus?.frame)), \(strip)") }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    // MARK: the capsules

    @Test("the green Update capsule at the right end of the row still shows and stays clear of the tabs")
    func updateCapsule() async throws {
        let bench = try X19_UpdatesTests.makeBench(copyApp: false)
        defer { bench.delete() }
        let server = try await LoopbackServer.start()
        defer { server.stop() }
        server.set("feed", X19_UpdatesTests.feed(version: "99.0.0", image: server.url("image.dmg")))
        try await SuperExplorerApp.withApp(startPath: bench.start.path, env: X19_UpdatesTests.env(server, bench: bench)) { app in
            try await app.waitUntil(timeout: 20, "the capsule shows") { X19_UpdatesTests.updates($0)["buttonVisible"].bool == true }
            try await app.click(identifier: "tab.new-button")
            try await app.click(identifier: "tab.new-button")
            let capsule = try #require(try await X19_UpdatesTests.capsule(app))
            let plus = try #require(try await app.element(identifier: "tab.new-button"))
            let first = try await Self.firstTab(app)
            #expect(abs(first.frame.minX - (try await Self.divider(app)).frame.midX) <= 1)
            #expect(plus.frame.maxX <= capsule.frame.minX, "+ \(plus.frame) ends before the capsule \(capsule.frame)")
            try await app.click(identifier: "updates.button")  // it is a button the strip lets through
        }
    }

    @Test("the Getting Started capsule still shows, right of the tabs")
    func gettingStartedCapsule() async throws {
        try await ON2_GettingStartedTests.run { app, _, _ in
            try await ON2_GettingStartedTests.started(app)
            try await app.click(identifier: "tab.new-button")
            let button = try #require(try await app.element(identifier: "gettingstarted.button"))
            let plus = try #require(try await app.element(identifier: "tab.new-button"))
            let first = try await Self.firstTab(app)
            #expect(abs(first.frame.minX - (try await Self.divider(app)).frame.midX) <= 1)
            #expect(plus.frame.maxX <= button.frame.minX, "+ \(plus.frame), capsule \(button.frame)")
        }
    }

    // MARK: pictures

    @Test("light: the tabs begin where the sidebar ends")
    func lightScreenshot() async throws { try await screenshot(.light, "TB2-tabs-after-sidebar") }

    @Test("dark: the tabs begin where the sidebar ends")
    func darkScreenshot() async throws { try await screenshot(.dark, "TB2-tabs-after-sidebar-dark") }

    private func screenshot(_ appearance: Appearance, _ name: String) async throws {
        let fx = try Fixture.make(["maya/Projects": .folder, "maya/Downloads": .folder, "maya/notes.md": "# notes"])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("maya"), home: home.path, appearance: appearance) { app in
            try await app.click(identifier: "tab.new-button")
            try await app.doubleClick(identifier: "entry:\(fx.path("maya/Projects"))")
            try await app.click(identifier: "tab.new-button")
            try await app.key("cmd+up")
            try await app.doubleClick(identifier: "entry:\(fx.path("maya/Downloads"))")
            try await app.click(identifier: "tab:0")
            try await TB1_TitleTabsTests.waitForStrip(app, ["maya", "Projects", "Downloads"], active: 0, "three tabs")
            let file = try await app.screenshot(name)
            #expect((try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0 > 20_000)
        }
    }
}

