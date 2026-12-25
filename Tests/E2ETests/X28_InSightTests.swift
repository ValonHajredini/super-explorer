import E2EKit
import Foundation
import Testing

/// What the app selects for the user is where they can see it (X28). In the icon view it was not: `NSCollectionView`'s own "scroll to the nearest
/// edge" does nothing on macOS 27.2, so a typed name, a new folder, a paste and the folder ⌘↑ comes from were selected out of sight.
@Suite("X28 · What gets selected is in sight", .serialized)
struct InSightTests {
    private static let last = "zz-last"

    private static func makeFixture() throws -> Fixture {
        var tree: [String: Fixture.Node] = ["\(last)/inner.txt": "x", "aa-first.txt": "a"]
        for i in 0..<150 { tree["many-\(String(format: "%03d", i)).txt"] = .file("\(i)") }
        return try Fixture.make(tree)
    }

    /// Waits until the only selected item is `name` and its row or tile lies between the toolbar and the bars below.
    private static func expectInSight(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String, _ what: String) async throws {
        try await app.waitUntil("\(what): \(name) is selected") { $0.pane.selectedNames == [(name as NSString).lastPathComponent] }
        var frame: CGRect?, area = CGRect.zero
        for _ in 0..<40 {
            area = try await ClickMapTests.visibleArea(app, 1)
            let elements = try await app.elements()
            // …below the "Open here" bar and the list's header
            let bars = elements.filter { ($0.identifier == "launcher.bar" || $0.identifier.hasPrefix("column:")) && $0.frame.width > 0 && $0.frame.minX < area.maxX }
            if let top = bars.map(\.frame.maxY).max(), top > area.minY { area = CGRect(x: area.minX, y: top, width: area.width, height: area.maxY - top) }
            frame = elements.first { $0.identifier == "entry:\(fx.path(name))" && $0.frame.width > 0 }?.frame
            if let frame, frame.minY >= area.minY - 1, frame.maxY <= area.maxY + 1 { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("\(what): \(name) is selected out of sight: \(frame.map { "\($0)" } ?? "no tile"), the files show in \(area)")
    }

    @Test("a name that is typed, the folder ⌘↑ comes from, a paste, a new folder: the grid, the list and the columns go there", arguments: ["Icons", "List", "Columns", "Gallery"])
    func whatIsSelectedShows(view: String) async throws {
        let fx = try Self.makeFixture()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            if view != "List" { try await app.chooseView(view) }
            try await app.waitUntil("the files are listed in \(view)") { ($0.pane.visibleNames.count) >= 150 }
            try await Task.sleep(for: .milliseconds(500))
            func type(_ text: String, _ name: String, _ what: String) async throws {
                try await app.type(text)
                try await Self.expectInSight(app, fx, name, "\(view), \(what)")
                try await Task.sleep(for: .milliseconds(1100))  // the word is over
            }
            try await type("many-140", "many-140.txt", "a name far down")
            try await type("aa", "aa-first.txt", "a name at the top")
            try await type("many-075", "many-075.txt", "half way")
            try await type(Self.last, Self.last, "the last one")
            // its folder and back up
            try await app.key("cmd+down")
            try await app.waitUntil("in the folder") { $0.pane.path == fx.path(Self.last) }
            try await app.key("cmd+up")
            try await app.waitUntil("back up") { $0.pane.path == fx.path }
            try await Self.expectInSight(app, fx, Self.last, "\(view), ⌘↑")
            // a file copied from the top, pasted while the end shows
            try await type("aa", "aa-first.txt", "a name at the top")
            try await app.key("cmd+c")
            try await type("many-149", "many-149.txt", "near the end")
            try await app.key("cmd+v")
            try await Self.expectInSight(app, fx, "aa-first 2.txt", "\(view), a paste")
            // a new folder, far from what shows: its name can be typed at once
            try await app.key("shift+cmd+n")
            try await app.waitUntil("\(view): the new folder's name is being edited") {
                $0.feature("fileops")["rename"]["path"].string == fx.path("untitled folder")
            }
            try await Self.expectInSight(app, fx, "untitled folder", "\(view), a new folder")
            // the name it gets sorts to the other end
            try await app.type("ab new")
            try await app.key("return")
            try await Self.expectInSight(app, fx, "ab new", "\(view), a new name")
        }
    }

    /// In the list the renamed row was not highlighted any more, and the next ↓ went to the top of the list.
    @Test("a file that was renamed is still the selected one: highlighted, and the arrow keys go on from it", arguments: ["Icons", "List", "Columns", "Gallery"])
    func aRenamedFileStaysSelected(view: String) async throws {
        let fx = try Self.makeFixture()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            if view != "List" { try await app.chooseView(view) }
            try await app.waitUntil("the files are listed in \(view)") { $0.pane.visibleNames.count >= 150 }
            try await Task.sleep(for: .milliseconds(500))
            // stays where it is, moves on a little, only the case changes, goes to the end
            for (number, new, next) in [("010", "many-010b", "many-011.txt"), ("020", "many-023b", "many-024.txt"), ("030", "Many-030", "many-031.txt"), ("040", "many-148b", "many-149.txt")] {
                try await app.type("many-\(number)")
                try await app.waitUntil("many-\(number).txt is selected") { $0.pane.selectedNames == ["many-\(number).txt"] }
                try await app.key("return")
                try await app.waitUntil("its name is being edited") { !$0.feature("fileops")["rename"].isNull }
                try await app.type(new)
                try await app.key("return")
                try await Self.expectInSight(app, fx, "\(new).txt", "\(view), renamed")
                _ = try await app.waitForElement("\(view): \(new).txt, highlighted") {
                    $0.identifier == "entry:\(fx.path("\(new).txt"))" && $0.selected == true
                }
                try await app.key(view == "List" || view == "Columns" ? "down" : "right")
                try await app.waitUntil("\(view): the next file after \(new).txt") { $0.pane.selectedNames == [next] }
                try await Task.sleep(for: .milliseconds(1100))  // the word that is typed next is a new one
            }
        }
    }

    /// The view is made anew each time, and filled before it has a size: the icon view then stood at the top. The gallery that came back
    /// after a search sometimes found the hits still listed and nothing selected, and selected the first hit.
    @Test("the other views, a search, a folder with another view — and back: the file is still selected, and in sight", arguments: ["Icons", "List", "Columns", "Gallery"])
    func aDetour(view: String) async throws {
        let fx = try Self.makeFixture()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            if view != "List" { try await app.chooseView(view) }
            try await app.waitUntil("the files are listed in \(view)") { $0.pane.visibleNames.count >= 150 }
            try await Task.sleep(for: .milliseconds(500))
            func search(_ what: String) async throws {
                try await app.key("cmd+f")
                try await app.type("many-04")
                try await app.waitUntil("the hits show") { $0.feature("search")["count"].int == 10 }
                try await app.key("escape")
                try await app.waitUntil("\(what): the search is over") { $0.feature("search")["active"].bool == false && $0.pane.visibleNames.count >= 150 }
                try await Task.sleep(for: .milliseconds(200))
            }
            if view == "Icons" || view == "List" {
                // scrolled to the end, with nothing selected: that is where the files are afterwards
                #expect(try await app.command(view == "List" ? "list.debug.reveal-last" : "icon-view.scroll-to-end"))
                try await Task.sleep(for: .milliseconds(200))
                let place = try await Self.firstShown(app, fx)
                try await search("\(view), nothing selected")
                #expect(try await Self.firstShown(app, fx) == place, "\(view), nothing selected: a search")
                try await app.chooseView("Columns")
                try await app.waitUntil("the columns show") { $0.pane.viewMode == "column" }
                try await app.chooseView(view)
                try await Task.sleep(for: .milliseconds(400))
                #expect(try await Self.firstShown(app, fx) == place, "\(view), nothing selected: the columns and back")
            }
            let file = "many-075.txt"
            try await app.type("many-075")
            try await Self.expectInSight(app, fx, file, "\(view), typed")
            for other in ["Icons", "List", "Columns", "Gallery"] where other != view {
                try await app.chooseView(other)
                try await Self.expectInSight(app, fx, file, "\(view) → \(other)")
                try await app.chooseView(view)
                try await Self.expectInSight(app, fx, file, "\(view) → \(other) → \(view)")
            }
            for round in 1...6 {
                try await search("\(view), round \(round)")
                try await Self.expectInSight(app, fx, file, "\(view), search \(round) and Esc")
            }
            // Back into the folder from one that has another view
            let top = try await Self.firstShown(app, fx)
            try await app.key("shift+cmd+h")
            try await app.waitUntil("at home") { $0.pane.path != fx.path }
            try await app.chooseView(view == "List" ? "Icons" : "List")
            try await app.key("cmd+[")
            try await app.waitUntil("back") { $0.pane.path == fx.path && $0.pane.visibleNames.count >= 150 }
            try await Self.expectInSight(app, fx, file, "\(view), Back")
            #expect(try await Self.firstShown(app, fx) == top, "\(view): Back brings the files back where they were")
            // …which is not where a search ends later: something else is selected by then
            try await app.type("many-140")
            try await Self.expectInSight(app, fx, "many-140.txt", "\(view), another file after Back")
            try await search("\(view), after Back")
            try await Self.expectInSight(app, fx, "many-140.txt", "\(view), a search after Back")
        }
    }

    /// The pane follows the folder to its new name (R1, U1); its files were let go of on the way, and Back into it knew nothing of what was selected.
    @Test("the folder gets another name, or is away for a moment, or is renamed while the user is elsewhere: the file is still selected, and in sight", arguments: ["Icons", "List", "Columns", "Gallery"])
    func theFolderGetsAnotherName(view: String) async throws {
        var tree: [String: Fixture.Node] = ["elsewhere/other.txt": "x"]
        for i in 0..<150 { tree["work/many-\(String(format: "%03d", i)).txt"] = .file("\(i)") }
        let fx = try Fixture.make(tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("work"), env: ["SE_VANISHED_SETTLE_MS": "900"]) { app in
            if view != "List" { try await app.chooseView(view) }
            try await app.waitUntil("the files are listed in \(view)") { $0.pane.visibleNames.count >= 150 }
            try await Task.sleep(for: .milliseconds(500))
            try await app.type("many-075")
            let file = "many-075.txt"
            try await Self.expectInSight(app, fx, "work/\(file)", "\(view), typed")
            // (the columns are made anew when the folder reads again: there the file is in sight, not at the same height)
            let keepsPlace = view == "Icons" || view == "List"
            let place = keepsPlace ? try await Self.firstShown(app, fx, "work") : ""

            // renamed from outside while the pane shows it
            try await Task.sleep(for: .milliseconds(900))
            try fx.rename("work", to: "work-2")
            try await app.waitUntil(timeout: 10, "\(view): the pane follows the new name") { $0.pane.path == fx.path("work-2") && $0.pane.visibleNames.count >= 150 }
            try await Self.expectInSight(app, fx, "work-2/\(file)", "\(view), renamed from outside")
            if keepsPlace { #expect(try await Self.firstShown(app, fx, "work-2") == place, "\(view), renamed from outside") }

            // away for a moment (a `git checkout`): the very folder comes back
            try fx.rename("work-2", to: ".away")
            try await app.waitUntil("\(view): the folder is gone") { $0.feature("access")["screens"].array.count == 1 }
            try fx.rename(".away", to: "work-2")
            try await app.waitUntil(timeout: 10, "\(view): the files are back") { $0.feature("access")["screens"].array.isEmpty && $0.pane.visibleNames.count >= 150 }
            try await Self.expectInSight(app, fx, "work-2/\(file)", "\(view), away and back")
            if keepsPlace { #expect(try await Self.firstShown(app, fx, "work-2") == place, "\(view), away and back") }

            // renamed in the app while the user is elsewhere, and Back: the folder's place in the history has its new name, and its files' too
            try await app.key("shift+cmd+g")
            try await app.type(fx.path("elsewhere"))
            try await app.key("return")
            try await app.waitUntil("elsewhere") { $0.pane.path == fx.path("elsewhere") }
            try await app.key("cmd+up")
            try await app.waitUntil("in the folder above") { $0.pane.path == fx.path && $0.pane.visibleNames == ["elsewhere", "work-2"] }
            try await Task.sleep(for: .milliseconds(500))
            try await app.type("work-2")
            try await app.waitUntil("the folder is selected") { $0.pane.selectedNames == ["work-2"] }
            try await app.key("return")
            try await app.waitUntil("its name is being edited") { !$0.feature("fileops")["rename"].isNull }
            try await app.type("work-3")
            try await app.key("return")
            try await app.waitUntil("it has its new name") { $0.pane.selectedNames == ["work-3"] }
            try await app.key("cmd+[")
            try await app.waitUntil("Back once") { $0.pane.path == fx.path("elsewhere") }
            try await app.key("cmd+[")
            try await app.waitUntil("\(view): Back into the folder with its new name") { $0.pane.path == fx.path("work-3") && $0.pane.visibleNames.count >= 150 }
            try await Self.expectInSight(app, fx, "work-3/\(file)", "\(view), Back after a rename")
            if keepsPlace { #expect(try await Self.firstShown(app, fx, "work-3") == place, "\(view), Back after a rename") }
        }
    }

    /// The first file whose row or tile shows whole, and where.
    private static func firstShown(_ app: SuperExplorerApp, _ fx: Fixture, _ folder: String? = nil) async throws -> String {
        let area = try await ClickMapTests.visibleArea(app, 1)
        let shown = try await app.elements().filter {
            $0.identifier.hasPrefix("entry:\(folder.map { fx.path($0) } ?? fx.path)/") && $0.frame.width > 0 && $0.frame.minY >= area.minY + 30 && $0.frame.minX < area.maxX
        }
        let first = shown.min { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
        return first.map { "\(($0.identifier as NSString).lastPathComponent) at \(Int($0.frame.minY))" } ?? "nothing"
    }

    /// Fewer columns put every tile on another row, and the selected one was gone from what the user sees.
    @Test("the icons flow into other rows — a second pane, a narrow window, no sidebar, bigger icons — and the selected file stays in sight")
    func theTilesFlow() async throws {
        let fx = try Self.makeFixture()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.chooseView("Icons")
            try await app.waitUntil("the tiles are there") { ($0.feature("icon-view")["entries"].int ?? 0) >= 150 }
            try await Task.sleep(for: .milliseconds(500))
            let frame = try #require(try await app.state().windows.first?.frame)
            for (typed, file) in [("many-120", "many-120.txt"), ("many-020", "many-020.txt")] {
                try await app.type(typed)
                try await Self.expectInSight(app, fx, file, "typed")
                func after(_ what: String) async throws {
                    try await Task.sleep(for: .milliseconds(400))  // (the sidebar slides, the preview comes and goes)
                    try await Self.expectInSight(app, fx, file, "\(file), \(what)")
                }
                try await app.key("ctrl+cmd+2")
                try await after("beside another pane")
                try await app.key("ctrl+cmd+1")
                try await after("alone again")
                try await app.key("shift+cmd+p")
                try await after("⇧⌘P")
                try await app.key("shift+cmd+p")
                try await after("⇧⌘P again")
                _ = try await app.setFrame(CGRect(x: frame.minX, y: frame.minY, width: 800, height: frame.height))
                try await after("in a narrow window")
                _ = try await app.setFrame(frame)
                try await after("in a wide one")
                for line in ["Hide Sidebar", "Show Sidebar"] {
                    try await app.menu(["View", line])
                    try await after(line)
                }
                for command in ["icon-view.icons-bigger", "icon-view.icons-smaller"] {
                    try await app.command(command.replacingOccurrences(of: "icon-view.", with: "view."))
                    try await after(command)
                }
            }
            // whoever scrolled away from the selected file stays where they are
            #expect(try await app.command("icon-view.scroll-to-end"))
            try await app.key("ctrl+cmd+2")
            try await Task.sleep(for: .milliseconds(600))
            let shown = try await app.elements().contains { $0.identifier == "entry:\(fx.path("many-020.txt"))" && $0.frame.width > 0 && $0.selected == true }
            #expect(!shown, "the grid went back to a file the user had scrolled away from")
        }
    }

    @Test("⇧↓ in the icon view goes on past the bottom edge, and Return edits a name that was out of sight")
    func keysGoOn() async throws {
        let fx = try Self.makeFixture()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.chooseView("Icons")
            try await app.waitUntil("the tiles are there") { ($0.feature("icon-view")["entries"].int ?? 0) >= 150 }
            try await app.type("aa")
            try await app.waitUntil("the first file is selected") { $0.pane.selectedNames == ["aa-first.txt"] }
            for _ in 0..<7 { try await app.key("shift+down") }
            try await app.waitUntil("the grid went along") { ($0.feature("icon-view")["scrollY"].double ?? 0) > 200 }
            // scrolled away from the selected file by hand: Return brings it back
            try await Task.sleep(for: .milliseconds(1100))
            try await app.type("many-149")
            try await app.waitUntil("the last file is selected") { $0.pane.selectedNames == ["many-149.txt"] }
            #expect(try await app.command("icon-view.scroll-to-start"))
            try await app.waitUntil("at the top") { ($0.feature("icon-view")["scrollY"].double ?? 1) <= 0 }
            try await Task.sleep(for: .milliseconds(1100))
            try await app.key("return")
            try await app.waitUntil("its name is being edited") { $0.feature("fileops")["rename"]["path"].string == fx.path("many-149.txt") }
            try await app.key("escape")
        }
    }

    /// What an agent does to a file the user selected a while ago must not pull the grid back from where they are looking now.
    @Test("one of the selected files goes away after the user scrolled on: the icons and the list stay where they are", arguments: ["Icons", "List"])
    func aFileThatGoesDoesNotScroll(view: String) async throws {
        let fx = try Self.makeFixture()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            if view != "List" { try await app.chooseView(view) }
            try await app.waitUntil("the files are listed") { $0.pane.visibleNames.count >= 150 }
            try await Task.sleep(for: .milliseconds(500))
            try await app.click(identifier: "entry:\(fx.path("aa-first.txt"))")
            for name in ["many-000.txt", "many-001.txt"] { try await app.click(identifier: "entry:\(fx.path(name))", modifiers: [.cmd]) }
            try await app.waitUntil("three files are selected") { $0.pane.selectedNames.count == 3 }
            if view == "Icons" {
                #expect(try await app.command("icon-view.scroll-to-end"))
            } else {
                #expect(try await app.command("list.debug.reveal-last"))
            }
            func position() async throws -> Double? {
                let state = try await app.state()
                return view == "Icons" ? state.feature("icon-view")["scrollY"].double : state.feature("list")["visibleRange"]["first"].int.map(Double.init)
            }
            try await Task.sleep(for: .milliseconds(300))
            let before = try #require(try await position())
            #expect(before > 50, "scrolled away from the selection: \(before)")
            try fx.write("many-150.txt", "new")  // after the end: nothing above moves
            try await app.waitUntil("the new file is listed") { $0.pane.visibleNames.contains("many-150.txt") }
            #expect(try await position() == before, "\(view): a new file scrolled the files")
            try fx.remove("many-001.txt")
            try await app.waitUntil("two are left") { $0.pane.selectedNames.count == 2 }
            try await Task.sleep(for: .milliseconds(300))
            let after = try #require(try await position())
            #expect(abs(after - before) <= (view == "Icons" ? 0 : 1), "\(view): the files went from \(before) to \(after)")
        }
    }
}
