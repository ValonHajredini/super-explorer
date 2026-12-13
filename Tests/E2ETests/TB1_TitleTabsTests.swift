import E2EKit
import Foundation
import Testing

/// TB1 — Browser-style tabs in the title bar: always there, the folder's icon and name, "+" after the last one, click / × / drag /
/// file drop. They are still the system's window tabs underneath (N2 covers ⌘T, ⌘W, the session).
@Suite("TB1 · Tabs in the title bar")
struct TB1_TitleTabsTests {
    static let tree: [String: Fixture.Node] = [
        "Alpha/a1.txt": "a1", "Beta/b.txt": "b", "Gamma": .folder, "notes.md": "# notes",
    ]

    static func strip(_ app: SuperExplorerApp) async throws -> [(title: String, active: Bool)] {
        try await app.elements()
            .filter { $0.identifier.hasPrefix("tab:") }
            .sorted { $0.identifier < $1.identifier }
            .map { ($0.label, $0.value == "1") }
    }

    static func waitForStrip(_ app: SuperExplorerApp, _ titles: [String], active: Int, _ what: String) async throws {
        let deadline = Date().addingTimeInterval(6)
        while true {
            let tabs = try await strip(app)
            if tabs.map(\.title) == titles && tabs.firstIndex(where: \.active) == active { return }
            if Date() > deadline { throw E2EError.timeout("\(what): the strip is \(tabs)") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test("one tab shows from the start; + opens another, a click switches, the folder's name follows")
    func stripShowsAndSwitches() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            try await Self.waitForStrip(app, [fx.name], active: 0, "a lone window has its tab")
            var window = try #require(try await app.state().focusedWindow)
            #expect(window.tabBarVisible && !window.systemTabBarVisible)

            try await app.click(identifier: "tab.new-button")
            try await Self.waitForStrip(app, [fx.name, fx.name], active: 1, "+ opened a tab")
            try await app.doubleClick(identifier: "entry:\(fx.path("Alpha"))")
            try await Self.waitForStrip(app, [fx.name, "Alpha"], active: 1, "the tab is named after its folder")

            try await app.click(identifier: "tab:0")
            try await app.waitUntil("tab 0 shows") { $0.focusedWindow?.activeTab?.index == 0 && $0.pane.path == fx.path }
            try await Self.waitForStrip(app, [fx.name, "Alpha"], active: 0, "the strip of the tab now showing")
            window = try #require(try await app.state().focusedWindow)
            #expect(!window.systemTabBarVisible, "AppKit's own bar stays away with two tabs")

            // the strip is in the title bar's row, above the toolbar: its tabs start right of the traffic lights, at the top
            let first = try #require(try await app.elements().first { $0.identifier == "tab:0" })
            let back = try #require(try await app.elements().first { $0.identifier == "toolbar.go.back" })
            #expect(first.frame.minX >= 70 && first.frame.maxY <= back.frame.minY, "tab \(first.frame), back \(back.frame)")
            #expect(back.frame.minY - first.frame.maxY >= 6, "the toolbar's buttons have room above them: \(first.frame), \(back.frame)")
        }
    }

    @Test("dragging a tab along the strip moves it; the close button of the menu closes it")
    func dragToReorder() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            try await app.click(identifier: "tab.new-button")
            try await app.doubleClick(identifier: "entry:\(fx.path("Alpha"))")
            try await app.click(identifier: "tab.new-button")
            try await app.key("cmd+up")
            try await app.doubleClick(identifier: "entry:\(fx.path("Beta"))")
            try await Self.waitForStrip(app, [fx.name, "Alpha", "Beta"], active: 2, "three tabs")

            // the first tab is carried past the last one's middle
            let elements = try await app.elements()
            let first = try #require(elements.first { $0.identifier == "tab:0" })
            let last = try #require(elements.first { $0.identifier == "tab:2" })
            try await app.drag(fromX: first.frame.midX, fromY: first.frame.midY, toX: last.frame.maxX + 10, toY: first.frame.midY)
            try await Self.waitForStrip(app, ["Alpha", "Beta", fx.name], active: 2, "the dragged tab is last, and showing")
            #expect(try await app.state().focusedWindow?.tabTitles == ["Alpha", "Beta", fx.name])

            // ⌘W closes the showing tab: the strip follows
            try await app.key("cmd+w")
            try await app.waitUntil("two tabs") { $0.focusedWindow?.tabs.count == 2 }
            let left = try #require(try await app.state().focusedWindow)
            try await Self.waitForStrip(app, left.tabTitles, active: left.activeTab?.index ?? -1, "after ⌘W")
        }
    }

    @Test("a file dropped on a tab goes into that tab's folder; the strip never widens the window")
    func dropOnATab() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        let userData = try Fixture.make([:], prefix: "se-userdata")
        defer { fx.delete(); home.delete(); userData.delete() }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData.path) { app in
            try await app.click(identifier: "tab.new-button")
            try await app.doubleClick(identifier: "entry:\(fx.path("Gamma"))")
            try await app.click(identifier: "tab:0")
            try await Self.waitForStrip(app, [fx.name, "Gamma"], active: 0, "two tabs, the first showing")

            let gamma = try #require(try await app.elements().first { $0.identifier == "tab:1" })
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

            // a narrow window: the tabs shrink, the window does not grow to fit them
            let frame = try #require(try await app.state().focusedWindow).frame
            for _ in 0..<6 { try await app.key("cmd+t") }
            try await app.waitUntil("eight tabs") { $0.focusedWindow?.tabs.count == 8 }
            let narrow = try await app.setFrame(CGRect(x: frame.minX, y: frame.minY, width: 700, height: frame.height))
            #expect(narrow.width < frame.width, "the window went narrower: \(narrow)")
            let deadline = Date().addingTimeInterval(6)
            while true {
                let plus = try await app.elements().first { $0.identifier == "tab.new-button" }
                if let plus, plus.frame.maxX <= narrow.width { break }
                if Date() > deadline { throw E2EError.timeout("+ stays inside the window: \(String(describing: plus?.frame))") }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    @Test("light: the tabs as the user sees them")
    func lightScreenshot() async throws { try await screenshot(.light, "TB1-title-tabs") }

    @Test("dark: the tabs as the user sees them")
    func darkScreenshot() async throws { try await screenshot(.dark, "TB1-title-tabs-dark") }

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
            try await Self.waitForStrip(app, ["maya", "Projects", "Downloads"], active: 0, "three tabs")
            let file = try await app.screenshot(name)
            #expect((try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0 > 20_000)
        }
    }
}
