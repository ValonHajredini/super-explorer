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
        try await app.waitUntil("\(what): \(name) is selected") { $0.pane.selectedNames == [name] }
        var frame: CGRect?, area = CGRect.zero
        for _ in 0..<40 {
            area = try await ClickMapTests.visibleArea(app, 1)
            frame = try await app.elements().first { $0.identifier == "entry:\(fx.path(name))" && $0.frame.width > 0 }?.frame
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
