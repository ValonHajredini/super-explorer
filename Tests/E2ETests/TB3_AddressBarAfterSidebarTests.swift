import E2EKit
import Foundation
import Testing

/// TB3 — The address bar starts at the same x as the first tab (the sidebar's right edge) and follows it.
@Suite("TB3 · The address bar starts where the tabs start", .serialized)
struct TB3_AddressBarAfterSidebarTests {
    static func bar(_ app: SuperExplorerApp) async throws -> UIElement {
        try #require(try await app.elements().first { $0.identifier == "pathbar" })
    }

    static func waitAligned(_ app: SuperExplorerApp, _ what: String) async throws {
        let deadline = Date().addingTimeInterval(6)
        while true {
            let els = try await app.elements()
            let bar = els.first { $0.identifier == "pathbar" }?.frame, tab = els.first { $0.identifier == "tab:0" }?.frame
            let item = try await app.state().feature("pathbar")["item"]
            #expect(item["systemCapsule"].bool != true, "a second capsule that covers the gap: \(item)")
            let glass = item["glassX"].double  // the capsule the user sees, not only our view
            if let bar, let tab, let glass, abs(bar.minX - tab.minX) <= 1, abs(glass - tab.minX) <= 1 { return }
            if Date() > deadline {
                let row = els.filter { $0.identifier.hasPrefix("toolbar.") || $0.identifier == "search.field" }.map { "\($0.identifier) \($0.frame)" }
                throw E2EError.timeout("\(what): bar \(String(describing: bar)), first tab \(String(describing: tab)); \(row); \(try await app.state().feature("pathbar")["item"])")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test("new window, divider drag, window resize, sidebar hidden and shown, path bar hidden and shown, a new tab")
    func followsTheTabs() async throws {
        let fx = try Fixture.make(TB2_TabsAfterSidebarTests.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            try await Self.waitAligned(app, "a new window")
            try await app.click(identifier: "tab.new-button")
            try await TB1_TitleTabsTests.waitForStrip(app, [fx.name, fx.name], active: 1, "two tabs")
            try await Self.waitAligned(app, "a new tab")

            let start = try await Self.bar(app).frame.minX
            let divider = try await TB2_TabsAfterSidebarTests.divider(app)
            try await app.drag(fromX: divider.frame.midX, fromY: 400, toX: divider.frame.midX + 70, toY: 400)
            try await Self.waitAligned(app, "a wider sidebar")
            #expect(try await Self.bar(app).frame.minX > start + 40)
            let wide = try await TB2_TabsAfterSidebarTests.divider(app)
            try await app.drag(fromX: wide.frame.midX, fromY: 400, toX: wide.frame.midX - 70, toY: 400)
            try await Self.waitAligned(app, "the sidebar as it was")

            let frame = try #require(try await app.state().focusedWindow).frame
            _ = try await app.setFrame(CGRect(x: frame.minX, y: frame.minY, width: 900, height: frame.height))
            try await Self.waitAligned(app, "a window of 900 points")
            _ = try await app.setFrame(frame)
            try await Self.waitAligned(app, "the window as it was")

            // with the sidebar hidden the bar is right behind the toolbar's buttons, and the tabs start there too
            try await app.menu(["View", "Hide Sidebar"])
            try await app.waitUntil("the sidebar is hidden") { $0.focusedWindow?.sidebarCollapsed == true }
            let deadline = Date().addingTimeInterval(6)
            while try await Self.bar(app).frame.minX > start - 10, Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
            let up = try #require(try await app.element(identifier: "toolbar.go.enclosing"))
            let hidden = try await Self.bar(app).frame.minX
            #expect(hidden < start - 10 && hidden > up.frame.maxX, "bar at \(hidden), buttons end at \(up.frame.maxX)")
            try await Self.waitAligned(app, "the sidebar hidden")
            try await SplitViewTests.showSidebar(app)
            try await Self.waitAligned(app, "the sidebar shown again")

            try await app.menu(["View", "Show Path Bar"])
            try await app.waitUntil("the bar is hidden") { $0.feature("pathbar")["visible"].bool == false }
            try await app.menu(["View", "Show Path Bar"])
            try await app.waitForElement("the bar again") { $0.identifier == "pathbar" }
            try await Self.waitAligned(app, "the bar shown again")
        }
    }

    @Test("pictures: light and dark", arguments: [Appearance.light, .dark])
    func screenshot(_ appearance: Appearance) async throws {
        let fx = try Fixture.make(["maya/Projects": .folder, "maya/Downloads": .folder, "maya/notes.md": "# notes"])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("maya"), home: home.path, appearance: appearance) { app in
            try await app.click(identifier: "tab.new-button")
            try await app.click(identifier: "tab:0")
            try await Self.waitAligned(app, "two tabs")
            try await app.screenshot(appearance == .dark ? "TB3-address-bar-after-sidebar-dark" : "TB3-address-bar-after-sidebar")
        }
    }
}
