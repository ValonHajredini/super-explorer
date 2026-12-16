import E2EKit
import Foundation
import Testing

/// N1 — the path bar: an `NSPathControl` at the bottom of the window, like Finder's.
@Suite("N1 · The path bar")
struct N1_PathBarTests {
    static let tree: [String: Fixture.Node] = ["Alpha/Inner/deep.txt": "d", "Alpha/x.txt": "x", "Beta": .folder, "notes.md": "n"]

    /// The crumb with this name (the sidebar, whose disk card also says "Macintosh HD", starts below the toolbar); a crumb says its name as its value. A hidden path
    /// bar slides out below the window's bottom edge: such a crumb is not on screen (`windowHeight` tells where the edge is).
    /// The crumbs are in the toolbar (the address bar), the strip at the top of the window.
    /// The title bar: the tab strip's row and the toolbar's under it (TB1), with Finder-sized buttons (X21).
    static let toolbarHeight: Double = 76

    static func isCrumb(_ e: UIElement, _ name: String) -> Bool {
        e.role == "AXStaticText" && e.text == name && e.frame.maxY <= toolbarHeight
    }

    /// Wait until the crumb is on screen and answer it.
    static func crumb(_ app: SuperExplorerApp, _ name: String) async throws -> UIElement {
        try await app.waitForElement("the “\(name)” crumb") { isCrumb($0, name) }
        return try #require(try await app.elements().first { isCrumb($0, name) })
    }

    @Test("It shows the path as crumbs; clicking one goes there and Back comes back")
    func crumbsNavigate() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Alpha/Inner")) { app in
            var state = try await app.state()
            let crumbs = state.feature("pathbar")["crumbs"].strings
            #expect(crumbs.first == "Macintosh HD" && crumbs.suffix(3) == [fx.name, "Alpha", "Inner"], "\(crumbs)")
            #expect(state.feature("pathbar")["visible"].bool == true, "shown by default: Hap always showed the path")

            let alpha = try await Self.crumb(app, "Alpha")
            try await app.click(x: alpha.frame.midX, y: alpha.frame.midY)
            try await app.waitUntil("a click on a crumb goes there") { $0.pane.path == fx.path("Alpha") }
            state = try await app.state()
            #expect(state.feature("pathbar")["url"].string == fx.path("Alpha"), "the bar follows the folder")

            try await app.key("cmd+[")
            try await app.waitUntil("Back returns to where the crumb was clicked") { $0.pane.path == fx.path("Alpha/Inner") }

            // the volume crumb goes to the root of the disk
            let root = try await Self.crumb(app, "Macintosh HD")
            try await app.click(x: root.frame.midX, y: root.frame.midY)
            try await app.waitUntil("the first crumb is the disk") { $0.pane.path == "/" }
        }
    }

    @Test("Right-click on a crumb offers that folder's menu: Open, Open in New Tab / Window, Copy Path")
    func crumbMenu() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Alpha/Inner")) { app in
            let alpha = try await Self.crumb(app, "Alpha")
            let lines = try await app.contextMenu(x: alpha.frame.midX, y: alpha.frame.midY)
            #expect(lines == ["Open", "Open in New Tab", "Open in New Window", "-", "Open Terminal Here", "Copy Path"], "\(String(describing: lines))")

            // Copy Path puts the CRUMB's folder (not the current one) on the pasteboard — recorded under e2e, never the real one
            try await app.contextMenu(x: alpha.frame.midX, y: alpha.frame.midY, pick: 5)
            #expect(try await app.state().feature("pathbar")["copied"].strings == [fx.path("Alpha")])

            // Open in New Tab: a native tab right after this one, on the crumb's folder; this tab stays where it was
            try await app.contextMenu(x: alpha.frame.midX, y: alpha.frame.midY, pick: 1)
            try await app.waitUntil("a second tab") { $0.focusedWindow?.tabs.count == 2 }
            let window = try #require(try await app.state().focusedWindow)
            #expect(window.tabs.map { $0.activePane?.path } == [fx.path("Alpha/Inner"), fx.path("Alpha")], "\(window.tabs.map(\.title))")
            try await app.key("cmd+w")
            try await app.waitUntil("back to one tab") { $0.focusedWindow?.tabs.count == 1 && $0.pane.path == fx.path("Alpha/Inner") }

            // Open goes there
            let again = try await Self.crumb(app, "Alpha")
            try await app.contextMenu(x: again.frame.midX, y: again.frame.midY, pick: 0)
            try await app.waitUntil("Open went to the crumb's folder") { $0.pane.path == fx.path("Alpha") }
        }
    }

    @Test("View ▸ Show Path Bar (⌥⌘P) hides and shows it, and the choice is remembered")
    func showPathBarSetting() async throws {
        let fx = try Fixture.make(Self.tree)
        let userData = URL(fileURLWithPath: "/private/tmp/se-ud-n1-\(UUID().uuidString.lowercased().prefix(8))")
        try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)
        defer {
            fx.delete()
            try? FileManager.default.removeItem(at: userData)
        }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            let shown = try await app.menu(["View", "Show Path Bar"], perform: false)
            #expect(shown.found && shown.checked && shown.enabled, "the menu line is ticked while the bar is shown")
            _ = try await Self.crumb(app, "Macintosh HD")

            #expect(try await app.key("cmd+opt+p") == "menu")
            try await app.waitUntil("hidden") { $0.feature("pathbar")["visible"].bool == false }
            // the system slides the accessory out below the window's edge: give it a moment
            let height = try await app.state().focusedWindow?.height ?? 700
            var hidden = try await app.elements()
            for _ in 0..<60 where hidden.contains(where: { Self.isCrumb($0, "Macintosh HD") }) {
                try await Task.sleep(for: .milliseconds(50))
                hidden = try await app.elements()
            }
            #expect(
                !hidden.contains { Self.isCrumb($0, "Macintosh HD") },
                "no crumbs on screen: \(hidden.filter { $0.text == "Macintosh HD" }.map { "\($0.role) \($0.identifier) \($0.frame)" }) window \(height)")
            // the bar takes no room: the status bar moved down to the bottom edge of the window
            let status = try #require(hidden.with(identifier: "statusbar"))
            #expect(status.frame.maxY > height - 25, "the status bar reaches the bottom: \(status.frame) in a window \(height) high")
            let unticked = try await app.menu(["View", "Show Path Bar"], perform: false)
            #expect(!unticked.checked)
        }
        // relaunch with the same settings folder: it stays hidden …
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            #expect(try await app.state().feature("pathbar")["visible"].bool == false, "remembered across launches")
            try await app.menu(["View", "Show Path Bar"])
            try await app.waitUntil("shown again") { $0.feature("pathbar")["visible"].bool == true }
            _ = try await Self.crumb(app, "Macintosh HD")
        }
    }

    @Test("The path bar and the window look like Finder's (light and dark)")
    func screenshots() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        for appearance in [Appearance.light, .dark] {
            try await SuperExplorerApp.withApp(startPath: fx.path("Alpha/Inner"), home: home.path, appearance: appearance) { app in
                _ = try await Self.crumb(app, "Alpha")
                try await app.screenshot(appearance == .light ? "N1-path-bar" : "N1-path-bar-dark")
            }
        }
    }
}
