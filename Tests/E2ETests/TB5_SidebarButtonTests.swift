import E2EKit
import Foundation
import Testing

/// TB5 — The toolbar's sidebar button stands right in front of the address bar, at the sidebar's right edge, and follows it.
@Suite("TB5 · The sidebar button is next to the address bar", .serialized)
struct TB5_SidebarButtonTests {
    static let id = "toolbar.sidebar.toggle"

    /// The round button itself (its accessibility element is the whole toolbar item, gap included).
    static func frame(_ app: SuperExplorerApp) async throws -> CGRect? {
        let b = try await app.state().feature("sidebar")["button"]
        guard let x = b["x"].double, let y = b["y"].double, let w = b["width"].double, let h = b["height"].double else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    static func press(_ app: SuperExplorerApp) async throws {
        let button = try #require(try await frame(app))
        try await app.click(x: button.midX, y: button.midY)
    }

    /// The button ends 8 points (the toolbar's own spacing) before the address bar, and the bar is where the first tab is.
    @discardableResult
    static func waitBesideTheBar(_ app: SuperExplorerApp, _ what: String) async throws -> CGRect {
        try await TB3_AddressBarAfterSidebarTests.waitAligned(app, what)
        let deadline = Date().addingTimeInterval(6)
        while true {
            let els = try await app.elements()
            let button = try await frame(app), bar = els.first { $0.identifier == "pathbar" }?.frame
            if let button, let bar, abs(bar.minX - button.maxX - 8) <= 1.5 { return button }
            if Date() > deadline { throw E2EError.timeout("\(what): button \(String(describing: button)), bar \(String(describing: bar))") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test("a new window, a divider drag, a click that hides the sidebar and one that shows it, the path bar hidden and shown")
    func followsTheBar() async throws {
        let fx = try Fixture.make(TB2_TabsAfterSidebarTests.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            let start = try await Self.waitBesideTheBar(app, "a new window")
            let up = try #require(try await app.element(identifier: "toolbar.go.enclosing")).frame
            #expect(start.minX > up.maxX + 20, "the room is before the button: Up \(up), button \(start)")
            #expect(abs(start.width - 36) <= 1 && abs(start.height - 36) <= 1 && abs(start.midY - up.midY) <= 1, "\(start) \(up)")

            let divider = try await TB2_TabsAfterSidebarTests.divider(app)
            try await app.drag(fromX: divider.frame.midX, fromY: 400, toX: divider.frame.midX + 70, toY: 400)
            let wide = try await Self.waitBesideTheBar(app, "a wider sidebar")
            #expect(wide.minX > start.minX + 40)

            try await Self.press(app)
            try await app.waitUntil("the sidebar is hidden") { $0.focusedWindow?.sidebarCollapsed == true }
            try await Task.sleep(for: .milliseconds(600))  // the slide: AppKit drops a toggle that comes as it ends
            let hidden = try await Self.waitBesideTheBar(app, "the sidebar hidden")
            #expect(hidden.minX < start.minX && hidden.minX < up.maxX + 20, "right behind the buttons: \(up) \(hidden)")
            try await Self.press(app)
            try await app.waitUntil("the sidebar is back") { $0.focusedWindow?.sidebarCollapsed == false }
            try await Self.waitBesideTheBar(app, "the sidebar shown again")

            try await app.menu(["View", "Show Path Bar"])
            try await app.waitUntil("the bar is hidden") { $0.feature("pathbar")["visible"].bool == false }
            _ = try #require(try await app.element(identifier: Self.id))
            try await app.menu(["View", "Show Path Bar"])
            try await app.waitForElement("the bar again") { $0.identifier == "pathbar" }
            try await Self.waitBesideTheBar(app, "the bar shown again")

            let frame = try #require(try await app.state().focusedWindow).frame
            _ = try await app.setFrame(CGRect(x: frame.minX, y: frame.minY, width: 900, height: frame.height))
            try await Self.waitBesideTheBar(app, "a window of 900 points")
        }
    }

    @Test("pictures: light and dark", arguments: [Appearance.light, .dark])
    func screenshot(_ appearance: Appearance) async throws {
        let fx = try Fixture.make(["maya/Projects": .folder, "maya/Downloads": .folder, "maya/notes.md": "# notes"])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("maya"), home: home.path, appearance: appearance) { app in
            try await Self.waitBesideTheBar(app, "a new window")
            try await app.screenshot(appearance == .dark ? "TB5-sidebar-button-dark" : "TB5-sidebar-button")
        }
    }
}

/// TB6 — Taller tabs that can be clicked anywhere, icon and name in the middle of their height.
@Suite("TB6 · Taller tabs, clickable all over", .serialized)
struct TB6_TallerTabsTests {
    @Test("a click at the top, at the bottom edge above the toolbar, at the far right and between two tabs shows a tab")
    func clickableAllOver() async throws {
        let fx = try Fixture.make(["Alpha": .folder])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            try await app.click(identifier: "tab.new-button")
            try await TB1_TitleTabsTests.waitForStrip(app, [fx.name, fx.name], active: 1, "two tabs")
            try await TB3_AddressBarAfterSidebarTests.waitAligned(app, "settled")
            let els = try await app.elements()
            let tabs = try [0, 1].map { i in try #require(els.first { $0.identifier == "tab:\(i)" }).frame }
            #expect(tabs[0].height == 26 && tabs[0].minY >= 0 && tabs[0].maxY <= 28, "\(tabs)")
            // (tab, point): each click must bring that tab forward; the row is 32 points tall
            let clicks: [(Int, CGPoint)] = [
                (0, CGPoint(x: tabs[0].midX, y: tabs[0].minY + 3)), (1, CGPoint(x: tabs[1].midX, y: 30)),
                (0, CGPoint(x: tabs[0].maxX + 1, y: 14)), (1, CGPoint(x: tabs[1].minX - 1, y: 14)),
                (0, CGPoint(x: tabs[0].minX + 1, y: tabs[0].maxY - 1)), (1, CGPoint(x: tabs[1].maxX - 30, y: 14)),
            ]
            for (tab, point) in clicks {
                try await app.click(x: point.x, y: point.y)
                try await TB1_TitleTabsTests.waitForStrip(app, [fx.name, fx.name], active: tab, "a click at \(point)")
            }
        }
    }
}
