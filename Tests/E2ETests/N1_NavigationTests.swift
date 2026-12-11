import E2EKit
import Foundation
import Testing

/// N1 — Back, forward, up and the path bar: the navigation half. Every test launches the real bundle on a fixture and drives it
/// with real clicks, keys, mouse buttons and the real menu bar.
@Suite("N1 · Back, forward and up")
struct N1_NavigationTests {
    static func entry(_ fx: Fixture, _ rel: String) -> String { "entry:\(fx.path(rel))" }

    /// A little tree: Alpha ⊃ Inner ⊃ deep.txt, Beta, notes.md.
    static let tree: [String: Fixture.Node] = [
        "Alpha/Inner/deep.txt": "d", "Alpha/x.txt": "x", "Alpha/y.txt": "y", "Beta": .folder, "notes.md": "n",
    ]

    // MARK: buttons, shortcuts, menu

    @Test("Back, Forward and Up walk the history with the toolbar, ⌘[ ⌘] ⌘↑ and the Go menu — and dim when there is nowhere to go")
    func walkTheHistory() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            var els = try await app.elements()
            #expect(els.with(identifier: "toolbar.go.back")?.enabled == false, "a fresh pane has nothing to go back to")
            #expect(els.with(identifier: "toolbar.go.forward")?.enabled == false)
            #expect(els.with(identifier: "toolbar.go.enclosing")?.enabled == true)

            // dive in: Alpha, then Alpha/Inner
            try await app.doubleClick(identifier: Self.entry(fx, "Alpha"))
            try await app.waitUntil("in Alpha") { $0.pane.path == fx.path("Alpha") }
            try await app.doubleClick(identifier: Self.entry(fx, "Alpha/Inner"))
            try await app.waitUntil("in Inner") { $0.pane.path == fx.path("Alpha/Inner") }
            els = try await app.elements()
            #expect(els.with(identifier: "toolbar.go.back")?.enabled == true)
            #expect(els.with(identifier: "toolbar.go.forward")?.enabled == false)

            // the toolbar's Back button, a real click
            try await app.click(identifier: "toolbar.go.back")
            try await app.waitUntil("back in Alpha") { $0.pane.path == fx.path("Alpha") }
            els = try await app.elements()
            #expect(els.with(identifier: "toolbar.go.forward")?.enabled == true)

            // ⌘[ and ⌘] (menu key equivalents)
            #expect(try await app.key("cmd+[") == "menu")
            try await app.waitUntil("back at the start") { $0.pane.path == fx.path }
            #expect(try await app.state().pane.canGoBack == false)
            #expect(try await app.key("cmd+]") == "menu")
            try await app.waitUntil("forward to Alpha") { $0.pane.path == fx.path("Alpha") }

            // the Go menu has them with Finder's keys
            let back = try await app.menu(["Go", "Back"], perform: false)
            #expect(back.found && back.enabled)
            try await app.menu(["Go", "Forward"])
            try await app.waitUntil("forward to Inner") { $0.pane.path == fx.path("Alpha/Inner") }
            let forward = try await app.menu(["Go", "Forward"], perform: false)
            #expect(forward.found && !forward.enabled, "nothing ahead: the menu line is dimmed")

            // Up is a navigation of its own: it drops what lay ahead
            try await app.key("cmd+up")
            try await app.waitUntil("up to Alpha") { $0.pane.path == fx.path("Alpha") }
            try await app.click(identifier: "toolbar.go.enclosing")
            try await app.waitUntil("up to the start") { $0.pane.path == fx.path }
            #expect(try await app.state().pane.canGoForward == false)
        }
    }

    @Test("Up selects the folder you came from; Back and Forward bring a folder back with its selection")
    func upAndHistoryRestoreTheSelection() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // select Beta, then walk into Alpha and select y.txt
            try await app.click(identifier: Self.entry(fx, "Beta"))
            try await app.waitUntil("Beta selected") { $0.pane.selectedNames == ["Beta"] }
            try await app.doubleClick(identifier: Self.entry(fx, "Alpha"))
            try await app.waitUntil("in Alpha") { $0.pane.path == fx.path("Alpha") }
            #expect(try await app.state().pane.selection.isEmpty, "a folder you walk into starts with nothing selected")
            try await app.click(identifier: Self.entry(fx, "Alpha/y.txt"))
            try await app.waitUntil("y.txt selected") { $0.pane.selectedNames == ["y.txt"] }

            // Back: the start folder comes back with Alpha selected — what the double-click selected before it opened it
            try await app.key("cmd+[")
            try await app.waitUntil("back, selection restored") { $0.pane.path == fx.path && $0.pane.selectedNames == ["Alpha"] }
            // Forward: Alpha with y.txt still selected
            try await app.key("cmd+]")
            try await app.waitUntil("forward, selection restored") { $0.pane.path == fx.path("Alpha") && $0.pane.selectedNames == ["y.txt"] }

            // Up: the start folder with the folder we came from selected
            try await app.key("cmd+up")
            try await app.waitUntil("up selects Alpha") { $0.pane.path == fx.path && $0.pane.selectedNames == ["Alpha"] }
            try await app.waitForElement("the row is selected") { $0.identifier == Self.entry(fx, "Alpha") && $0.selected }
        }
    }

    // MARK: history menus

    @Test("Holding Back or Forward lists the history, nearest first; picking a line walks straight there")
    func historyMenus() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.doubleClick(identifier: Self.entry(fx, "Alpha"))
            try await app.waitUntil("in Alpha") { $0.pane.path == fx.path("Alpha") }
            try await app.doubleClick(identifier: Self.entry(fx, "Alpha/Inner"))
            try await app.waitUntil("in Inner") { $0.pane.path == fx.path("Alpha/Inner") }

            // press and hold on the Back button, like Finder: the history opens and the click does not go back
            let before = try await app.state().feature("navigation")["backMenuOpened"].int ?? 0
            try await app.click(identifier: "toolbar.go.back", hold: 1_200)
            let state = try await app.state()
            #expect((state.feature("navigation")["backMenuOpened"].int ?? 0) == before + 1, "holding the button down opens its menu")
            #expect(state.pane.path == fx.path("Alpha/Inner"), "…and that is not a click: nothing went back")

            let back = try await app.toolbarMenu("go.back")
            #expect(back == ["Alpha", URL(fileURLWithPath: fx.path).lastPathComponent], "nearest folder first: \(back)")

            // a right-click on the button asks for the same history (recorded under e2e: a context menu is modal); on Forward,
            // which has nothing to show, the click stays the toolbar's own
            try await app.click(identifier: "toolbar.go.back", button: .right)
            try await app.click(identifier: "toolbar.go.forward", button: .right)
            try await app.click(identifier: "toolbar.go.enclosing", button: .right)
            let asked = try await app.state().feature("navigation")["rightClickMenus"].array.map { $0.strings }
            #expect(asked == [back], "one history menu, Back's: \(asked)")
            #expect(try await app.state().pane.path == fx.path("Alpha/Inner"), "…and a right-click goes nowhere")
            #expect(try await app.toolbarMenu("go.forward").isEmpty, "nothing ahead yet")

            // pick the oldest line: straight back to the start, the two folders in between are now ahead
            try await app.toolbarMenu("go.back", pick: 1)
            try await app.waitUntil("walked back to the start") { $0.pane.path == fx.path }
            let forward = try await app.toolbarMenu("go.forward")
            #expect(forward == ["Alpha", "Inner"], "everything skipped is still ahead, nearest first: \(forward)")
            try await app.toolbarMenu("go.forward", pick: 1)
            try await app.waitUntil("walked forward to Inner") { $0.pane.path == fx.path("Alpha/Inner") }
            #expect(try await app.state().pane.canGoBack)
        }
    }

    @Test("At the root of the disk there is no folder above: Up and ⌘↑ are dimmed and the path bar shows only the disk")
    func upStopsAtTheRoot() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: "/") { app in
            try await app.waitUntil("listed") { $0.pane.loadState == "loaded" }
            let els = try await app.elements()
            #expect(els.with(identifier: "toolbar.go.enclosing")?.enabled == false)
            let up = try await app.menu(["Go", "Enclosing Folder"], perform: false)
            #expect(up.found && !up.enabled)
            try await app.key("cmd+up")  // a no-op, not an error
            #expect(try await app.state().pane.path == "/")
            #expect(try await app.state().feature("pathbar")["crumbs"].strings == ["Macintosh HD"])
            #expect(try await app.state().focusedWindow?.title == "Macintosh HD")
        }
        // and climbing from a fixture ends there (/private is a hidden folder, so nothing shows as "came from" at the root)
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            for _ in 0..<2 { try await app.key("cmd+up") }
            try await app.waitUntil("at /private") { $0.pane.path == "/private" && $0.pane.selectedNames == ["tmp"] }
            try await app.key("cmd+up")
            try await app.waitUntil("at the root") { $0.pane.path == "/" }
            #expect(try await app.state().pane.canGoUp == false)
        }
    }

    // MARK: scroll position

    static let manyFiles: [String: Fixture.Node] = {
        var tree: [String: Fixture.Node] = ["Aaa-big/seed": .folder, "Beta": .folder]
        for i in 0..<200 { tree["Aaa-big/file-\(String(format: "%03d", i)).txt"] = "x" }
        return tree
    }()

    /// The first row the list shows and how far below the window's top its top edge is.
    static func topRow(_ els: [UIElement]) -> (id: String, y: Double)? {
        let rows = els.filter { $0.identifier.hasPrefix("entry:") && $0.frame.maxY > 80 }.sorted { $0.frame.minY < $1.frame.minY }
        return rows.first.map { ($0.identifier, $0.frame.minY) }
    }

    @Test("Back and Forward bring a long folder back at the place it was left; a folder you walk into starts at the top")
    func scrollPositionComesBack() async throws {
        let fx = try Fixture.make(Self.manyFiles)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.doubleClick(identifier: Self.entry(fx, "Aaa-big"))
            try await app.waitUntil("in Aaa-big") { $0.pane.path == fx.path("Aaa-big") && $0.pane.visibleNames.count == 201 }
            try await app.waitForElement("the first row") { $0.identifier == Self.entry(fx, "Aaa-big/file-000.txt") }
            let atTop = try #require(Self.topRow(try await app.elements()))
            #expect(atTop.id == Self.entry(fx, "Aaa-big/file-000.txt"), "a folder you walk into starts at the top")

            // walk down the list with the arrow keys until it has scrolled well away from the top
            try await app.click(identifier: Self.entry(fx, "Aaa-big/file-000.txt"))
            for _ in 0..<60 { try await app.key("down") }
            try await app.waitUntil("file-060 selected") { $0.pane.selectedNames == ["file-060.txt"] }
            let scrolled = try #require(Self.topRow(try await app.elements()))
            #expect(scrolled.id != atTop.id, "the list scrolled: \(scrolled.id)")

            // leave (Beta), come Back: the same row is at the same height
            try await app.key("cmd+up")
            try await app.waitUntil("up to the start") { $0.pane.path == fx.path }
            try await app.doubleClick(identifier: Self.entry(fx, "Beta"))
            try await app.waitUntil("in Beta") { $0.pane.path == fx.path("Beta") }
            try await app.key("cmd+[")
            try await app.key("cmd+[")
            try await app.waitUntil("back in Aaa-big") { $0.pane.path == fx.path("Aaa-big") }
            try await app.waitForElement("the list is back") { $0.identifier.hasPrefix("entry:") }
            var back = try #require(Self.topRow(try await app.elements()))
            var tries = 0
            while back.id != scrolled.id && tries < 20 {  // the restore lands a moment after the rows
                try await Task.sleep(for: .milliseconds(50))
                back = try #require(Self.topRow(try await app.elements()))
                tries += 1
            }
            #expect(back.id == scrolled.id && abs(back.y - scrolled.y) < 1.5, "back at \(back), left at \(scrolled)")
            #expect(try await app.state().pane.selectedNames == ["file-060.txt"], "…with the selection it had")

            // a folder walked into again (a fresh navigation) starts at the top
            try await app.key("cmd+up")
            try await app.waitUntil("up again") { $0.pane.path == fx.path }
            try await app.doubleClick(identifier: Self.entry(fx, "Aaa-big"))
            try await app.waitUntil("in Aaa-big again") { $0.pane.path == fx.path("Aaa-big") }
            try await app.waitForElement("the first row again") { $0.identifier == Self.entry(fx, "Aaa-big/file-000.txt") }
        }
    }

    @Test("The icon view comes back at the place it was left too, with its selection")
    func iconViewScrollPositionComesBack() async throws {
        let fx = try Fixture.make(Self.manyFiles)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            func grid() async throws -> JSONValue { try await app.state().feature("icon-view") }
            /// How far the grid is scrolled from its top (0 = at the top; the content starts under the toolbar's inset).
            func scrolled() async throws -> Double {
                let g = try await grid()
                return (g["scrollY"].double ?? 0) + (g["insetTop"].double ?? 0)
            }
            try await app.doubleClick(identifier: Self.entry(fx, "Aaa-big"))
            try await app.waitUntil("in Aaa-big") { $0.pane.path == fx.path("Aaa-big") && $0.pane.visibleNames.count == 201 }
            #expect(try await app.command("view.as-icons"))
            try await app.waitUntil("as icons") { $0.pane.viewMode == "icon" }
            try await app.waitForElement("the first tile") { $0.identifier == Self.entry(fx, "Aaa-big/file-000.txt") }
            #expect(abs(try await scrolled()) < 1, "a folder starts at the top")

            // walk down the grid with the arrow keys until it has scrolled well away from the top, but not to its end
            try await app.click(identifier: Self.entry(fx, "Aaa-big/file-000.txt"))
            for _ in 0..<9 { try await app.key("down") }
            try await app.waitUntil("a tile further down is selected") { $0.pane.selectedNames.count == 1 && $0.pane.selectedNames != ["file-000.txt"] }
            let selected = try await app.state().pane.selectedNames
            let left = try await scrolled()
            let g = try await grid()
            let end = (g["contentHeight"].double ?? 0) + (g["insetBottom"].double ?? 0) - (g["viewportHeight"].double ?? 0) + (g["insetTop"].double ?? 0)
            #expect(left > 100 && left < end - 100, "scrolled into the middle of the folder: \(left) of \(end)")

            // leave (Beta), come Back: the grid is where it was left
            try await app.key("cmd+up")
            try await app.waitUntil("up to the start") { $0.pane.path == fx.path }
            try await app.doubleClick(identifier: Self.entry(fx, "Beta"))
            try await app.waitUntil("in Beta") { $0.pane.path == fx.path("Beta") }
            try await app.key("cmd+[")
            try await app.key("cmd+[")
            try await app.waitUntil("back in Aaa-big, as icons") { $0.pane.path == fx.path("Aaa-big") && $0.pane.viewMode == "icon" && $0.pane.visibleNames.count == 201 }
            var back = try await scrolled()
            var tries = 0
            while abs(back - left) > 1.5 && tries < 40 {  // the restore lands a moment after the tiles
                try await Task.sleep(for: .milliseconds(50))
                back = try await scrolled()
                tries += 1
            }
            #expect(abs(back - left) < 1.5, "back at \(back), left at \(left)")
            #expect(try await app.state().pane.selectedNames == selected, "…with the selection it had")

            // a folder walked into again (a fresh navigation) starts at the top
            try await app.key("cmd+up")
            try await app.waitUntil("up again") { $0.pane.path == fx.path }
            try await app.doubleClick(identifier: Self.entry(fx, "Aaa-big"))
            try await app.waitUntil("in Aaa-big again") { $0.pane.path == fx.path("Aaa-big") && $0.pane.viewMode == "icon" && $0.pane.visibleNames.count == 201 }
            try await app.waitForElement("the first tile again") { $0.identifier == Self.entry(fx, "Aaa-big/file-000.txt") }
            var top = try await scrolled()
            tries = 0
            while abs(top) > 1 && tries < 40 {
                try await Task.sleep(for: .milliseconds(50))
                top = try await scrolled()
                tries += 1
            }
            #expect(abs(top) < 1, "a fresh visit starts at the top, not where Back left it: \(top)")
        }
    }

    @Test("Up shows the folder you came from, even deep in a long list")
    func upShowsTheFolderYouCameFrom() async throws {
        var tree: [String: Fixture.Node] = [:]
        for i in 0..<150 { tree["dir-\(String(format: "%03d", i))/x"] = .folder }
        let fx = try Fixture.make(tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("dir-140")) { app in
            try await app.key("cmd+up")
            try await app.waitUntil("up selects dir-140") { $0.pane.path == fx.path && $0.pane.selectedNames == ["dir-140"] }
            let target = Self.entry(fx, "dir-140")
            try await app.waitForElement("dir-140 is in view and selected") { $0.identifier == target && $0.selected && $0.frame.minY > 40 && $0.frame.maxY < 690 }
            // and the list did not stay at the top
            #expect(try await app.element(identifier: Self.entry(fx, "dir-000")) == nil, "dir-000 is far above: the list scrolled")
        }
    }

    // MARK: mouse buttons, title

    @Test("The mouse's back and forward buttons navigate")
    func mouseButtons() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.doubleClick(identifier: Self.entry(fx, "Alpha"))
            try await app.waitUntil("in Alpha") { $0.pane.path == fx.path("Alpha") }
            // anywhere in the window: the empty part of the list
            try await app.click(x: 700, y: 500, button: .back)
            try await app.waitUntil("mouse button 3 goes back") { $0.pane.path == fx.path }
            try await app.click(x: 700, y: 500, button: .forward)
            try await app.waitUntil("mouse button 4 goes forward") { $0.pane.path == fx.path("Alpha") }
            try await app.click(x: 700, y: 500, button: .forward)  // nothing ahead: nothing happens
            #expect(try await app.state().pane.path == fx.path("Alpha"))
        }
    }

    @Test("The window's title and proxy icon follow the folder")
    func titleAndProxyIcon() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            var state = try await app.state()
            #expect(state.focusedWindow?.title == fx.name)
            #expect(state.feature("navigation")["representedURL"].string == fx.path, "the proxy icon stands for the folder")
            try await app.doubleClick(identifier: Self.entry(fx, "Alpha"))
            try await app.waitUntil("in Alpha") { $0.pane.path == fx.path("Alpha") }
            state = try await app.state()
            #expect(state.focusedWindow?.title == "Alpha")
            #expect(state.feature("navigation")["representedURL"].string == fx.path("Alpha"))
        }
    }

    @Test("A swipe between pages is wired to the pane: horizontal gestures are wanted, direction is Finder's")
    func swipeIsWired() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let state = try await app.state()
            let swipe = state.feature("navigation")["swipe"]
            #expect(swipe["wantsHorizontalScroll"].bool == true, "the pane asks AppKit to forward sideways gestures")
            #expect(swipe["wantsVerticalScroll"].bool == false, "…and leaves vertical scrolling alone")
        }
    }
}
