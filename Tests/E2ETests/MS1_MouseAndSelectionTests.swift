import E2EKit
import Foundation
import Testing

/// MS1 · The mouse's Back / Forward buttons always work, and a selection rectangle is easy to start.
///
/// The mouse can report its two thumb buttons in two ways and the app answers both: as buttons 3 / 4 (no driver), or — Logi
/// Options+ and friends — as the navigation swipe a three-finger trackpad swipe makes (left = Back). Both are sent here as real
/// events through the app's own queue.
@Suite("MS1 · Mouse buttons everywhere, and a rectangle starts anywhere but the icon and name", .serialized)
struct MS1_MouseAndSelectionTests {
    static let tree: [String: Fixture.Node] = [
        "Alpha/inner.txt": "x", "Alpha/Deeper/leaf.txt": "x", "Beta/b.txt": "b", "Gamma/g.txt": "g",
        "a.txt": "a", "b.txt": "bb", "c.txt": "ccc", "d.txt": "dddd", "e.txt": "eeeee", "f.txt": "f", "g.txt": "g", "h.txt": "h",
        "notes.md": "# n", "report.pdf": "%PDF-1.4",
    ]

    static func entry(_ fx: Fixture, _ name: String) -> String { "entry:\(fx.path(name))" }

    enum Gesture { case buttons, swipe }

    static func press(_ app: SuperExplorerApp, _ how: Gesture, back: Bool, x: Double, y: Double) async throws {
        switch how {
        case .buttons: try await app.click(x: x, y: y, button: back ? .back : .forward)
        case .swipe: try await app.swipe(back ? .left : .right, x: x, y: y)
        }
    }

    /// Back, then Forward, with the pointer at `point`: the pane goes from Alpha to the fixture's root and back again.
    static func backAndForward(_ app: SuperExplorerApp, _ fx: Fixture, _ how: Gesture, at point: CGPoint, _ place: String) async throws {
        try await press(app, how, back: true, x: point.x, y: point.y)
        try await app.waitUntil("\(how) Back over \(place)") { $0.pane.path == fx.path }
        try await press(app, how, back: false, x: point.x, y: point.y)
        try await app.waitUntil("\(how) Forward over \(place)") { $0.pane.path == fx.path("Alpha") }
    }

    static func mouseLog(_ app: SuperExplorerApp) async throws -> [JSONValue] {
        try await app.state().feature("navigation")["mouse"]["log"].array
    }

    static func centre(_ frame: CGRect) -> CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

    // MARK: Back / Forward

    @Test("Back and Forward work from a swipe and from buttons 3 / 4, wherever the pointer is")
    func backAndForwardEverywhere() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.doubleClick(identifier: Self.entry(fx, "Alpha"))
            try await app.waitUntil("in Alpha") { $0.pane.path == fx.path("Alpha") }

            // the empty part of the view, in each of the four views
            let blank = CGPoint(x: 900, y: 500)
            for (command, mode) in [("view.as-list", "list"), ("view.as-icons", "icon"), ("view.as-columns", "column"), ("view.as-gallery", "gallery")] {
                try await app.command(command)
                try await app.waitUntil("\(mode) view") { $0.pane.viewMode == mode }
                for how in [Gesture.swipe, .buttons] {
                    try await Self.backAndForward(app, fx, how, at: blank, "the \(mode) view")
                    // the view survives the trip (a folder remembers its own)
                    try await app.command(command)
                    try await app.waitUntil("\(mode) view again") { $0.pane.viewMode == mode }
                }
            }
            try await app.command("view.as-list")
            try await app.waitUntil("list view") { $0.pane.viewMode == "list" }

            // the chrome around the files: toolbar, sidebar row, path bar, status bar, and the preview pane
            let home = try await app.waitForElement("the home row of the sidebar") { $0.identifier.hasPrefix("sidebar:") }
            let status = try await app.waitForElement("the status bar") { $0.identifier == "status.item-count" }
            let pathbar = try await app.waitForElement("the path bar") { $0.identifier.hasPrefix("pathbar") }
            if try await app.element(identifier: "preview.pane") == nil { try await app.command("preview.toggle") }
            let preview = try await app.waitForElement("the preview pane") { $0.identifier == "preview.pane" }
            let places = [
                ("the sidebar", Self.centre(home.frame)), ("the toolbar", CGPoint(x: 330, y: 50)), ("the status bar", Self.centre(status.frame)),
                ("the path bar", Self.centre(pathbar.frame)), ("the preview pane", Self.centre(preview.frame)),
            ]
            for (name, point) in places {
                for how in [Gesture.swipe, .buttons] { try await Self.backAndForward(app, fx, how, at: point, name) }
            }

            // ⌘[ and ⌘] are the menu's, as before
            try await app.key("cmd+[")
            try await app.waitUntil("⌘[ goes back") { $0.pane.path == fx.path }
            try await app.key("cmd+]")
            try await app.waitUntil("⌘] goes forward") { $0.pane.path == fx.path("Alpha") }

            // nothing ahead: Forward does nothing, and a button this app has no meaning for is only written down
            try await Self.press(app, .swipe, back: false, x: blank.x, y: blank.y)
            try await Self.press(app, .buttons, back: false, x: blank.x, y: blank.y)
            try await app.mouseButton(5, x: blank.x, y: blank.y)
            #expect(try await app.state().pane.path == fx.path("Alpha"))
        }
    }

    @Test("A button acts when it comes up; a swipe is the pair of events a mouse driver posts; both are logged")
    func theLogSaysWhatArrived() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.doubleClick(identifier: Self.entry(fx, "Alpha"))
            try await app.waitUntil("in Alpha") { $0.pane.path == fx.path("Alpha") }

            try await app.click(x: 900, y: 500, button: .back)
            try await app.waitUntil("button 3 goes back") { $0.pane.path == fx.path }
            var log = try await Self.mouseLog(app)
            let down = try #require(log.first { $0["event"].string == "otherMouseDown" })
            let up = try #require(log.first { $0["event"].string == "otherMouseUp" })
            #expect(down["button"].int == 3 && down["performed"].bool == false, "the press is taken, nothing happens yet: \(down)")
            #expect(up["button"].int == 3 && up["action"].string == "back" && up["performed"].bool == true, "\(up)")

            // exactly what Logi Options+ posts for its "Forward": the gesture begins with no direction, then says right
            let answer = try await app.swipe(.right, x: 900, y: 500)
            let posted = answer["posted"].array
            #expect(posted.count == 2 && posted.allSatisfy { $0["isSwipe"].bool == true }, "\(answer)")
            #expect(posted.last?["deltaX"].double == -1, "a swipe right: \(answer)")
            try await app.waitUntil("the swipe goes forward") { $0.pane.path == fx.path("Alpha") }
            log = try await Self.mouseLog(app)
            #expect(log.contains { $0["event"].string == "swipe" && $0["deltaX"].double == -1 && $0["action"].string == "forward" }, "\(log)")

            // and its "Back" is a swipe left, deltaX +1 (build 135 had this the other way round)
            let back = try await app.swipe(.left, x: 900, y: 500)
            #expect(back["posted"].array.last?["deltaX"].double == 1)
            try await app.waitUntil("the swipe goes back") { $0.pane.path == fx.path }

            try await app.mouseButton(5, x: 900, y: 500)
            log = try await Self.mouseLog(app)
            #expect(log.contains { $0["button"].int == 5 && $0["action"].string == "none" }, "a mouse that says 5 shows up: \(log)")
        }
    }

    @Test("In a split tab the pane under the pointer goes back and becomes the active one; elsewhere the active pane does")
    func splitPanes() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.key("ctrl+cmd+2")
            try await SplitViewTests.waitForLayout(app, "right", panes: 2)
            try await SplitViewTests.click(app, fx.path("Alpha"), inPane: 1, count: 2)
            try await app.waitUntil("pane 1 is in Alpha") { $0.focusedWindow?.activeTab?.panes[0].path == fx.path("Alpha") }
            try await app.key("tab")
            try await SplitViewTests.waitForActive(app, 2)
            try await SplitViewTests.click(app, fx.path("Gamma"), inPane: 2, count: 2)
            try await app.waitUntil("pane 2 is in Gamma") { $0.focusedWindow?.activeTab?.panes[1].path == fx.path("Gamma") }

            let first = try await SplitViewTests.paneFrame(app, 1)
            let second = try await SplitViewTests.paneFrame(app, 2)
            let overFirst = CGPoint(x: first.midX + 60, y: first.maxY - 120)
            let overSecond = CGPoint(x: second.midX, y: second.maxY - 120)

            // button 3 over the inactive pane 1
            try await app.click(x: overFirst.x, y: overFirst.y, button: .back)
            try await app.waitUntil("pane 1 went back and is active") {
                let panes = $0.focusedWindow?.activeTab?.panes ?? []
                return panes.first?.path == fx.path && panes.last?.path == fx.path("Gamma") && $0.feature("split")["active"].int == 1
            }
            // the keyboard came with it: an arrow key selects in pane 1
            try await app.key("down")
            try await app.waitUntil("pane 1 has the keyboard") { $0.focusedWindow?.activeTab?.panes[0].selectedNames.isEmpty == false }

            // the swipe over the inactive pane 2
            try await app.swipe(.left, x: overSecond.x, y: overSecond.y)
            try await app.waitUntil("pane 2 went back and is active") {
                let panes = $0.focusedWindow?.activeTab?.panes ?? []
                return panes.last?.path == fx.path && $0.feature("split")["active"].int == 2
            }

            // over the sidebar: no pane under the pointer, the active one (2) goes forward
            let row = try await app.waitForElement("a sidebar row") { $0.identifier.hasPrefix("sidebar:") }
            try await app.swipe(.right, x: row.frame.midX, y: row.frame.midY)
            try await app.waitUntil("the active pane went forward") { $0.focusedWindow?.activeTab?.panes[1].path == fx.path("Gamma") }
            #expect(try await app.state().focusedWindow?.activeTab?.panes[0].path == fx.path, "pane 1 stayed")
        }
    }

    // MARK: the selection rectangle

    /// The tile frames by name, in the order the grid shows them.
    static func tiles(_ app: SuperExplorerApp, _ fx: Fixture) async throws -> [(name: String, frame: CGRect)] {
        let names = try await app.state().pane.visibleNames
        let elements = try await app.elements()
        return try names.map { name in (name, try #require(elements.with(identifier: entry(fx, name)), "no tile for \(name)").frame) }
    }

    static func showIcons(_ app: SuperExplorerApp, _ fx: Fixture) async throws {
        try await app.command("view.as-icons")
        try await app.waitUntil("icons") { $0.pane.viewMode == "icon" }
        try await app.waitForElement("tiles") { $0.identifier == entry(fx, "a.txt") && $0.frame.height > 60 }
    }

    static func drags(_ app: SuperExplorerApp) async throws -> [JSONValue] {
        try await app.state().feature("dragdrop")["log"].array.filter { $0["event"].string == "began" }
    }

    @Test("Icon view: a rectangle starts in a tile's margin or beside its name, takes what it touches and drags no file")
    func iconRectangle() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.showIcons(app, fx)
            let tiles = try await Self.tiles(app, fx)
            let first = tiles[0].frame, second = tiles[1].frame, third = tiles[2].frame
            #expect(second.minX - first.maxX >= 12, "room between two tiles: \(first) \(second)")

            // from the left margin of the second tile to the middle of the fourth
            try await app.drag(fromX: second.minX + 3, fromY: second.midY - 20, toX: tiles[3].frame.midX, toY: second.midY - 20, steps: 20)
            let wanted = [tiles[1].name, tiles[2].name, tiles[3].name]
            try await app.waitUntil("the three tiles it crossed") { Set($0.pane.selectedNames) == Set(wanted) }
            #expect(try await Self.drags(app).isEmpty, "no file left its place")

            // a rectangle that only crosses margins takes nothing: not even the tile it began in
            try await app.drag(fromX: first.minX + 3, fromY: first.minY + 3, toX: first.minX + 8, toY: first.maxY - 3)
            try await app.waitUntil("nothing") { $0.pane.selectedNames.isEmpty }

            // ⌘ adds: from the space under the third tile's short name up over it
            try await app.click(x: first.midX, y: first.minY + 30)
            try await app.waitUntil("the first tile") { $0.pane.selectedNames == [tiles[0].name] }
            try await app.drag(fromX: third.minX + 4, fromY: third.minY + 82, toX: third.midX, toY: third.minY + 30, modifiers: [.cmd], steps: 12)
            try await app.waitUntil("first and third") { Set($0.pane.selectedNames) == [tiles[0].name, tiles[2].name] }
            #expect(try await Self.drags(app).isEmpty, "beside a short name is background")

            // a click there deselects, a double-click opens nothing
            try await app.click(x: second.minX + 3, y: second.midY)
            try await app.waitUntil("a click in the margin deselects") { $0.pane.selectedNames.isEmpty }
            let folder = try #require(tiles.first { $0.name == "Alpha" }).frame
            try await app.click(x: folder.minX + 3, y: folder.midY, count: 2)
            try await app.click(x: folder.midX, y: folder.minY + 30)
            try await app.waitUntil("Alpha is selected, not opened") { $0.pane.selectedNames == ["Alpha"] && $0.pane.path == fx.path }

            // a right-click in a margin is a right-click on the background
            let popups = try await app.state().feature("contextmenu")["popups"].int ?? 0
            try await app.click(x: folder.minX + 3, y: folder.midY, button: .right)
            try await app.waitUntil("a menu was built") { ($0.feature("contextmenu")["popups"].int ?? 0) > popups }
            let menu = try await app.state().feature("contextmenu")["lastOutline"].strings
            #expect(menu.contains { $0.hasPrefix("New Folder") } && !menu.contains("Open"), "\(menu)")
            #expect(try await app.state().pane.selectedNames.isEmpty, "and it drops the selection, as in Finder")

            // the icon still drags its file (last: a drag session is real and lasts until the app quits)
            try await app.drag(fromX: first.midX, fromY: first.minY + 30, toX: first.midX + 60, toY: first.minY + 90)
            try await app.waitUntil("a file drag began") { $0.feature("dragdrop")["log"].array.contains { $0["event"].string == "began" } }
        }
    }

    @Test("Icon view: the name drags its file")
    func iconNameDrags() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.showIcons(app, fx)
            let tile = try await Self.tiles(app, fx)[0].frame
            try await app.drag(fromX: tile.midX, fromY: tile.minY + 82, toX: tile.midX + 80, toY: tile.minY + 140)
            try await app.waitUntil("a file drag began from the name") { $0.feature("dragdrop")["log"].array.contains { $0["event"].string == "began" } }
        }
    }

    @Test("List view: a drag from the empty rest of the name column draws a rectangle; click and double-click there still work")
    func listRectangle() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.command("view.as-list")
            try await app.waitUntil("list") { $0.pane.viewMode == "list" }
            let header = try await app.waitForElement("the Name column") { $0.identifier == "column:name" }
            let names = try await app.state().pane.visibleNames
            let elements = try await app.elements()
            func row(_ i: Int) throws -> CGRect { try #require(elements.with(identifier: Self.entry(fx, names[i]))).frame }
            let blankX = header.frame.maxX - 20

            try await app.drag(fromX: blankX, fromY: try row(1).midY, toX: blankX - 10, toY: try row(3).midY, steps: 12)
            try await app.waitUntil("rows 2 to 4") { Set($0.pane.selectedNames) == Set(names[1...3]) }
            #expect(try await Self.drags(app).isEmpty, "no file left its place")

            try await app.click(x: blankX, y: try row(5).midY)
            try await app.waitUntil("a click there selects the row") { $0.pane.selectedNames == [names[5]] }
            let alpha = try #require(names.firstIndex(of: "Alpha"))
            try await app.click(x: blankX, y: try row(alpha).midY, count: 2)
            try await app.waitUntil("a double-click there opens it") { $0.pane.path == fx.path("Alpha") }
            try await app.key("cmd+[")
            try await app.waitUntil("back") { $0.pane.path == fx.path }

            // the name drags its file (last: the session is real)
            try await app.waitForElement("the rows again") { $0.identifier == Self.entry(fx, "a.txt") }
            let a = try #require(try await app.element(identifier: Self.entry(fx, "a.txt"))).frame
            try await app.drag(fromX: header.frame.minX + 30, fromY: a.midY, toX: header.frame.minX + 30, toY: a.midY + 90)
            try await app.waitUntil("a file drag began from the name") { $0.feature("dragdrop")["log"].array.contains { $0["event"].string == "began" } }
        }
    }

    @Test("List view: the icon drags its file")
    func listIconDrags() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.command("view.as-list")
            try await app.waitUntil("list") { $0.pane.viewMode == "list" }
            let header = try await app.waitForElement("the Name column") { $0.identifier == "column:name" }
            let a = try #require(try await app.element(identifier: Self.entry(fx, "a.txt"))).frame
            // the icon is 16 pt wide, a few points into the column
            try await app.drag(fromX: header.frame.minX + 12, fromY: a.midY, toX: header.frame.minX + 12, toY: a.midY + 90)
            try await app.waitUntil("a file drag began from the icon") { $0.feature("dragdrop")["log"].array.contains { $0["event"].string == "began" } }
        }
    }

    @Test("Column view: a drag from the empty rest of a row selects rows and drags no file; the name drags")
    func columnSelection() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.command("view.as-columns")
            try await app.waitUntil("columns") { $0.pane.viewMode == "column" }
            let a = try await app.waitForElement("a.txt") { $0.identifier == Self.entry(fx, "a.txt") }.frame
            let names = try await app.state().pane.visibleNames
            let third = try #require(try await app.element(identifier: Self.entry(fx, names[2]))).frame
            let start = names.firstIndex(of: "a.txt") ?? 0
            try #require(start == 0, "a.txt sorts first: \(names)")

            try await app.drag(fromX: a.maxX - 20, fromY: a.midY, toX: a.maxX - 20, toY: third.midY, steps: 40)
            try await app.waitUntil("the rows the pointer passed") { Set($0.pane.selectedNames) == Set(names[0...2]) }
            #expect(try await Self.drags(app).isEmpty, "no file left its place")

            try await app.drag(fromX: a.minX + 40, fromY: a.midY, toX: a.minX + 40, toY: third.midY + 60, steps: 20)
            try await app.waitUntil("a file drag began from the name") { $0.feature("dragdrop")["log"].array.contains { $0["event"].string == "began" } }
        }
    }

    @Test("Search results: the empty rest of the name column draws a rectangle too")
    func searchRectangle() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.command("view.as-list")
            try await app.key("cmd+f")
            try await app.type(".txt")
            try await app.waitUntil("results") { $0.feature("search")["total"].int ?? 0 >= 8 || $0.feature("search")["count"].int ?? 0 >= 8 }
            let header = try await app.waitForElement("the results' Name column") { $0.identifier == "column:name" }
            let rows = try await app.elements().filter { $0.identifier.hasPrefix("entry:") }.sorted { $0.frame.minY < $1.frame.minY }
            try #require(rows.count >= 4, "\(rows.map(\.identifier))")
            let x = header.frame.maxX - 16
            try await app.drag(fromX: x, fromY: rows[1].frame.midY, toX: x - 10, toY: rows[3].frame.midY, steps: 12)
            try await app.waitUntil("three results selected") { $0.pane.selection.count == 3 }
            #expect(try await Self.drags(app).isEmpty, "no file left its place")
        }
    }

    // MARK: screenshots

    @Test("screenshots: the icon grid with a rectangle started between two tiles, light and dark", .needsAwakeDisplay)
    func screenshots() async throws {
        let fx = try Fixture.make([
            "Contracts/lease.pdf": "x", "Invoices/a.pdf": "x", "Photos/trip.txt": "x",
            "budget.csv": "a,b", "letter to the landlord about the heating.txt": "dear", "notes.md": "# n", "plan.md": "# p",
            "report.pdf": "%PDF-1.4", "setup.dmg": "d", "summary.txt": "s", "todo.txt": "t", "readme.md": "# r", "data.json": "{}",
            "archive.zip": "z", "main.swift": "print(1)",
        ])
        defer { fx.delete() }
        for (appearance, suffix) in [(Appearance.light, "light"), (Appearance.dark, "dark")] {
            try await SuperExplorerApp.withApp(startPath: fx.path, appearance: appearance) { app in
                try await app.command("view.as-icons")
                try await app.waitUntil("icons") { $0.pane.viewMode == "icon" }
                try await app.waitForElement("tiles") { $0.identifier == Self.entry(fx, "budget.csv") && $0.frame.height > 60 }
                let tiles = try await Self.tiles(app, fx)
                let from = tiles[1].frame, to = tiles[4].frame
                try await app.drag(
                    from: .point(x: from.minX - 6, y: from.minY + 4), to: .point(x: to.midX, y: to.minY + 46), steps: 16,
                    screenshotWhileDown: "MS1-icon-rectangle-\(suffix)")
                try await app.waitUntil("the tiles it crossed") { $0.pane.selectedNames.count >= 3 }
                try await app.screenshot("MS1-icon-grid-\(suffix)")
            }
        }
    }
}

// MARK: - review: what is up over the files

extension MS1_MouseAndSelectionTests {
    @Test("A button pressed while a name is being typed keeps the name, then goes back")
    func backDuringRename() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.command("view.as-list")
            try await app.doubleClick(identifier: Self.entry(fx, "Alpha"))
            try await app.waitUntil("in Alpha") { $0.pane.path == fx.path("Alpha") }
            try await app.click(identifier: Self.entry(fx, "Alpha/inner.txt"))
            try await app.key("return")
            try await app.waitForElement("the rename field") { $0.identifier == "rename.field" }
            try await app.type("typed")

            try await app.click(x: 900, y: 500, button: .back)
            try await app.waitUntil("back in the root") { $0.pane.path == fx.path }
            try await app.waitUntil("the typed name was kept") { _ in
                FileManager.default.fileExists(atPath: fx.path("Alpha/typed.txt"))
            }
            // the keyboard is the pane's again: an arrow key selects
            try await app.key("down")
            try await app.waitUntil("the list has the keyboard") { !$0.pane.selectedNames.isEmpty }
        }
    }

    @Test("Behind a sheet a button moves nothing: not the folder, not which split pane is active")
    func nothingBehindASheet() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.key("ctrl+cmd+2")
            try await SplitViewTests.waitForLayout(app, "right", panes: 2)
            try await SplitViewTests.click(app, fx.path("Alpha"), inPane: 1, count: 2)
            try await app.waitUntil("pane 1 is in Alpha") { $0.focusedWindow?.activeTab?.panes[0].path == fx.path("Alpha") }
            try await app.key("tab")
            try await SplitViewTests.waitForActive(app, 2)
            let first = try await SplitViewTests.paneFrame(app, 1)
            try await app.command("go.to-folder")
            try await app.waitUntil("the sheet is up") { $0.feature("navigation")["goToFolderOpen"].bool == true }

            // the sheet sits in the middle at the top; the bottom left of pane 1 is beside it
            let point = CGPoint(x: first.minX + 30, y: first.maxY - 40)
            try await app.swipe(.left, x: point.x, y: point.y)
            try await app.click(x: point.x, y: point.y, button: .back)
            let state = try await app.state()
            #expect(state.feature("split")["active"].int == 2, "pane 2 stayed the active one")
            #expect(state.focusedWindow?.activeTab?.panes[0].path == fx.path("Alpha"), "pane 1 stayed where it was")
            let log = try await Self.mouseLog(app)
            #expect(log.contains { $0["action"].string == "back" }, "the buttons did arrive at the app: \(log)")
            #expect(!log.contains { $0["performed"].bool == true }, "\(log)")
        }
    }

    @Test("Icon view: a tile a rectangle only grazes is not left looking selected")
    func grazedTilesDoNotLookSelected() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.showIcons(app, fx)
            let tiles = try await Self.tiles(app, fx)
            let first = tiles[0].frame, second = tiles[1].frame
            // over the whole of the first tile and into the second one's left margin only
            try await app.drag(fromX: first.minX + 3, fromY: first.minY + 3, toX: second.minX + 8, toY: first.maxY - 3, steps: 12)
            try await app.waitUntil("only the first") { $0.pane.selectedNames == [tiles[0].name] }
            let looks = try await app.elements()
            #expect(looks.with(identifier: Self.entry(fx, tiles[0].name))?.selected == true)
            #expect(looks.with(identifier: Self.entry(fx, tiles[1].name))?.selected == false, "grazed, not selected")
            // a click elsewhere on the background clears it all
            try await app.click(x: second.minX + 3, y: second.midY)
            try await app.waitUntil("nothing") { $0.pane.selectedNames.isEmpty }
            let after = try await app.elements()
            #expect(tiles.allSatisfy { after.with(identifier: Self.entry(fx, $0.name))?.selected == false })
        }
    }
}

// MARK: - review: the previews that have views of their own (P4)

extension MS1_MouseAndSelectionTests {
    @Test("Back and Forward work with the pointer over an HTML preview and over a ZIP's listing")
    func backOverHTMLAndZipPreviews() async throws {
        var zip = ZipWriter()
        zip.folder("site")
        zip.file("site/index.html", "<h1>Hello</h1>\n")
        let fx = try Fixture.make(["Alpha/page.html": "<!doctype html><h1>Page</h1>", "Alpha/pack.zip": .data(zip.data())])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.command("view.as-list")
            try await app.doubleClick(identifier: Self.entry(fx, "Alpha"))
            try await app.waitUntil("in Alpha") { $0.pane.path == fx.path("Alpha") }
            if try await app.element(identifier: "preview.pane") == nil { try await app.command("preview.toggle") }

            for (file, view) in [("Alpha/page.html", "preview.html.page"), ("Alpha/pack.zip", "preview.archive.outline")] {
                for how in [Gesture.swipe, .buttons] {
                    try await app.click(identifier: Self.entry(fx, file))
                    let frame = try await app.waitForElement(timeout: 20, "the preview of \(file)") { $0.identifier == view }.frame
                    try await Self.backAndForward(app, fx, how, at: Self.centre(frame), view)
                }
            }
        }
    }
}
