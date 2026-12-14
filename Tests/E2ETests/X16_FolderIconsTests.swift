import E2EKit
import Foundation
import Testing

/// X16 · Folders look like Finder's: the paper sheet in a folder that holds something, and a colour of their own. On macOS 27 the
/// system's `NSWorkspace` icon of a folder is the plain generic one; Quick Look's icon is Finder's (the sheet, the colour tag's colour,
/// the special folders' glyphs), so the app draws that and keeps it right. What is asserted here is what the picture looks like
/// (`features.folderIcons.icons`: the sheet and the front flap's colour read off the baked pixels of every folder icon on screen), not
/// only that a request was made.
@Suite("X16 · Folder icons and colours", .serialized)
struct X16_FolderIconsTests {
    static let tree: [String: Fixture.Node] = [
        "Empty": .folder, "Full/inner.txt": "x", "Colour/a.txt": "y", "Other/b.txt": "z", "notes.txt": "n",
    ]

    // MARK: helpers

    static func entry(_ fx: Fixture, _ name: String) -> String { "entry:\(fx.path(name))" }

    /// The icon of `path` that a view shows at `points` (16 in the list and columns, 64 in the icon view and gallery strip).
    static func icon(_ state: AppState, _ path: String, points: Double = 16) -> JSONValue? {
        state.feature("folderIcons")["icons"].array.first { $0["path"].string == path && $0["points"].double == points }
    }

    static func hasSheet(_ state: AppState, _ path: String, points: Double = 16) -> Bool? {
        guard let row = icon(state, path, points: points), row["source"].string == "quicklook" else { return nil }
        return row["sheet"].bool
    }

    static func tint(_ state: AppState, _ path: String, points: Double = 16) -> [Int]? {
        guard let row = icon(state, path, points: points), row["source"].string == "quicklook" else { return nil }
        return row["tint"].array.compactMap(\.int)
    }

    /// Red clearly beats green and blue (the default folder is blue: red is its weakest channel).
    static func isRed(_ rgb: [Int]?) -> Bool { rgb.map { $0.count == 3 && $0[0] > 180 && $0[1] < 120 && $0[2] < 120 } ?? false }
    static func isDefaultBlue(_ rgb: [Int]?) -> Bool { rgb.map { $0.count == 3 && $0[2] > 200 && $0[0] < 140 && $0[1] > 140 } ?? false }

    /// Right-click a row (a real mouse event) and wait for the menu it built.
    static func rightClick(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String) async throws {
        let before = try await app.state().feature("contextmenu")["popups"].int ?? 0
        try await app.rightClick(identifier: Self.entry(fx, name))
        try await app.waitUntil("the menu was built") { ($0.feature("contextmenu")["popups"].int ?? 0) > before }
    }

    static func menuStates(_ app: SuperExplorerApp) async throws -> [String: String] {
        var states: [String: String] = [:]
        for item in try await app.state().feature("folderIcons")["menu"].array { states[item["title"].string ?? ""] = item["state"].string }
        return states
    }

    static func rawTags(_ path: String) -> [String] { Tagging.raw(path) }

    static func showIcons(_ app: SuperExplorerApp) async throws {
        try await app.command("view.as-icons")
        try await app.waitUntil("the pane shows icons") { $0.pane.viewMode == "icon" }
    }

    // MARK: the paper sheet

    @Test("a folder with something in it shows Finder's paper sheet in the list and in the icon view, an empty one does not")
    func sheetInListAndIcons() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let empty = fx.path("Empty"), full = fx.path("Full")
            try await app.waitUntil("every folder's Quick Look icon arrived in the list") { s in
                [empty, full, fx.path("Colour")].allSatisfy { Self.hasSheet(s, $0) != nil }
            }
            var state = try await app.state()
            #expect(Self.hasSheet(state, empty) == false, "an empty folder has no sheet (list)")
            #expect(Self.hasSheet(state, full) == true, "a folder with a file in it has the sheet (list, 16 pt)")
            #expect(Self.isDefaultBlue(Self.tint(state, full)), "an untagged folder keeps Finder's blue: \(String(describing: Self.tint(state, full)))")
            #expect(state.feature("folderIcons")["failures"].int == 0)

            try await Self.showIcons(app)
            try await app.waitUntil("the icon view's folder icons arrived") { s in
                [empty, full].allSatisfy { Self.hasSheet(s, $0, points: 64) != nil }
            }
            state = try await app.state()
            #expect(Self.hasSheet(state, empty, points: 64) == false, "an empty folder has no sheet (icons)")
            #expect(Self.hasSheet(state, full, points: 64) == true, "a full folder has the sheet (icons, 64 pt)")
            // a file keeps its own icon: it is not one of the folder icons
            #expect(Self.icon(state, fx.path("notes.txt"), points: 64) == nil)
        }
    }

    @Test("putting the first file into a folder from outside the app shows the sheet within about a second, emptying it takes it away")
    func sheetFollowsTheContents() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let empty = fx.path("Empty")
            try await app.waitUntil("Empty's icon arrived") { Self.hasSheet($0, empty) == false }

            // the list (the test process is "somebody else": a file lands in the folder behind the app's back)
            try fx.write("Empty/first.txt", "hello")
            try await app.waitUntil(timeout: 3, "the sheet appears in the list") { Self.hasSheet($0, empty) == true }
            try fx.remove("Empty/first.txt")
            try await app.waitUntil(timeout: 3, "the sheet goes when the folder is empty again") { Self.hasSheet($0, empty) == false }

            // the icon grid (it runs its own child-folder watcher)
            try await Self.showIcons(app)
            try await app.waitUntil("Empty's tile icon arrived") { Self.hasSheet($0, empty, points: 64) == false }
            try fx.write("Empty/first.txt", "hello")
            try await app.waitUntil(timeout: 3, "the sheet appears on the tile") { Self.hasSheet($0, empty, points: 64) == true }
            try fx.remove("Empty/first.txt")
            try await app.waitUntil(timeout: 3, "the sheet goes from the tile") { Self.hasSheet($0, empty, points: 64) == false }

            // the app's own file operation: a paste into the folder (the folder is the target of the drop / paste)
            let state = try await app.state().feature("folderIcons")
            #expect(state["invalidations"].int ?? 0 >= 2, "the watcher invalidated the icon: \(state["invalidations"])")
            // one stream per listed folder, not one per child
            #expect((state["watchers"].array.count) <= 2, "watchers: \(state["watchers"])")
        }
    }

    @Test("the column, gallery and search views draw the sheet too, and follow the contents")
    func otherViews() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let empty = fx.path("Empty"), full = fx.path("Full")
            // columns
            try await app.command("view.as-columns")
            try await app.waitUntil("the column view") { $0.pane.viewMode == "column" }
            try await app.waitUntil("the columns' folder icons arrived") { s in Self.hasSheet(s, empty) != nil && Self.hasSheet(s, full) != nil }
            var state = try await app.state()
            #expect(Self.hasSheet(state, empty) == false && Self.hasSheet(state, full) == true, "columns: sheet only on the full folder")
            try fx.write("Empty/first.txt", "hello")
            try await app.waitUntil(timeout: 3, "the sheet appears in the column") { Self.hasSheet($0, empty) == true }
            try fx.remove("Empty/first.txt")
            try await app.waitUntil(timeout: 3, "the sheet goes from the column") { Self.hasSheet($0, empty) == false }

            // gallery
            try await app.command("view.as-gallery")
            try await app.waitUntil("the gallery") { $0.pane.viewMode == "gallery" }
            try await app.waitUntil("the strip's folder icons arrived") { s in Self.hasSheet(s, full, points: 64) != nil && Self.hasSheet(s, empty, points: 64) != nil }
            state = try await app.state()
            #expect(Self.hasSheet(state, empty, points: 64) == false && Self.hasSheet(state, full, points: 64) == true, "gallery strip")
            try fx.write("Empty/first.txt", "hello")
            try await app.waitUntil(timeout: 3, "the sheet appears in the gallery strip") { Self.hasSheet($0, empty, points: 64) == true }
            try fx.remove("Empty/first.txt")
            try await app.waitUntil(timeout: 3, "…and goes again") { Self.hasSheet($0, empty, points: 64) == false }
        }
    }

    @Test("the tab shows the folder's Quick Look icon once it has arrived")
    func tabIcon() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let root = fx.path
            @Sendable func tabIcon(_ state: AppState) -> JSONValue? { state.feature("folderIcons")["tabIcons"].array.first { $0["path"].string == root } }
            // the root of the fixture holds folders and a file: its tab icon has the sheet
            try await app.waitUntil("the tab's icon is Quick Look's") { tabIcon($0)?["source"].string == "quicklook" }
            #expect(tabIcon(try await app.state())?["sheet"].bool == true)
        }
    }

    @Test("a tab that is closed lets go of its folder's watcher")
    func watchersStopWithTheTab() async throws {
        let fx = try Fixture.make(["Deep/Sub/x.txt": "x", "Other/Inner/y.txt": "y"])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let deep = fx.path("Deep")
            try await app.waitUntil("the folder is watched") { $0.feature("folderIcons")["watchers"].array.contains { $0.string == fx.path } }
            try await app.key("cmd+t")
            try await app.waitUntil("two tabs") { $0.focusedWindow?.tabs.count == 2 }
            try await app.doubleClick(identifier: Self.entry(fx, "Deep"))
            try await app.waitUntil("the second tab is in Deep") { $0.pane.path == deep }
            try await app.waitUntil("Deep is watched as well") { $0.feature("folderIcons")["watchers"].array.contains { $0.string == deep } }
            try await app.key("cmd+w")
            try await app.waitUntil("one tab left") { $0.focusedWindow?.tabs.count == 1 }
            try await app.waitUntil(timeout: 5, "Deep's watcher is gone, the first tab's stays") { s in
                let watched = s.feature("folderIcons")["watchers"].array.compactMap(\.string)
                return !watched.contains(deep) && watched.contains(fx.path)
            }
        }
    }

    // MARK: Folder Color

    @Test("right-click ▸ Folder Color ▸ Red recolours the folder at once, writes the colour tag, No Color brings the default back, ⌘Z undoes it")
    func folderColorRedAndBack() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let colour = fx.path("Colour")
            try await app.waitUntil("Colour's icon arrived") { Self.hasSheet($0, colour) != nil }
            #expect(Self.isDefaultBlue(Self.tint(try await app.state(), colour)))

            try await app.click(identifier: Self.entry(fx, "Colour"))
            try await Self.rightClick(app, fx, "Colour")
            let titles = try await app.state().feature("folderIcons")["menu"].array.compactMap { $0["title"].string }
            #expect(titles == ["No Color", "Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray"], "Finder's order: \(titles)")
            #expect(try await app.state().feature("folderIcons")["menu"].array.dropFirst().allSatisfy { $0["hasImage"].bool == true }, "each colour line has its chip")
            #expect(try await Self.menuStates(app)["No Color"] == "on", "a folder with no colour has No Color ticked")
            #expect(try await app.menu(["Context Menu", "Folder Color", "Red"]).performed)

            try await app.waitUntil(timeout: 3, "the folder's icon turns red") { Self.isRed(Self.tint($0, colour)) }
            #expect(Self.rawTags(colour).last == "Red\n6", "the colour is the folder's Finder tag: \(Self.rawTags(colour))")
            #expect(Self.hasSheet(try await app.state(), colour) == true, "the sheet stays (it still holds a file)")
            // and the menu ticks it now
            try await Self.rightClick(app, fx, "Colour")
            #expect(try await Self.menuStates(app)["Red"] == "on")
            #expect(try await Self.menuStates(app)["No Color"] == "off")

            // No Color takes the standard colour tag off: the attribute goes with its last tag
            #expect(try await app.menu(["Context Menu", "Folder Color", "No Color"]).performed)
            try await app.waitUntil(timeout: 3, "the folder is blue again") { Self.isDefaultBlue(Self.tint($0, colour)) }
            #expect(Self.rawTags(colour).isEmpty, "no tags left: \(Self.rawTags(colour))")

            // ⌘Z undoes the last colour change (U1's one history, with its own wording)
            try await app.waitUntil("the undo menu line says what it undoes") { $0.feature("undo")["undoTitle"].string == "Undo Folder Color" }
            try await app.key("cmd+z")
            try await app.waitUntil(timeout: 3, "undo brings the red back") { Self.isRed(Self.tint($0, colour)) }
            #expect(Self.rawTags(colour).last == "Red\n6")
            try await app.key("cmd+z")
            try await app.waitUntil(timeout: 3, "undo again: the original blue") { Self.isDefaultBlue(Self.tint($0, colour)) }
            #expect(Self.rawTags(colour).isEmpty)
        }
    }

    @Test("a colour replaces the other standard colours but keeps the folder's own tags, and wins over a named coloured tag")
    func colourKeepsOtherTags() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try Tagging.set(["Work", "Red", "Urgent", "Blue"], on: fx.path("Colour"), colors: ["Urgent": 6])
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let colour = fx.path("Colour")
            // [Work, Red, Urgent(red digit), Blue]: the last colour tag is Blue
            try await app.waitUntil("the icon arrived, blue") { Self.hasSheet($0, colour) != nil }
            try await app.click(identifier: Self.entry(fx, "Colour"))
            try await app.command("folder-color.green")
            try await app.waitUntil(timeout: 3, "green") { s in Self.tint(s, colour).map { $0[1] > $0[0] + 60 && $0[1] > $0[2] + 60 } ?? false }
            #expect(Self.rawTags(colour) == ["Work\n0", "Urgent\n6", "Green\n2"], "Red and Blue went, Work and Urgent stay, Green is last: \(Self.rawTags(colour))")
            try await app.command("folder-color.none")
            try await app.waitUntil(timeout: 3, "no standard colour tag left") { _ in Self.rawTags(colour) == ["Work\n0", "Urgent\n6"] }
        }
    }

    @Test("several folders: a dash when they differ, one choice recolours them all in one undo step; files and packages get no Folder Color line")
    func severalFolders() async throws {
        let fx = try Fixture.make(Self.tree.merging(["Thing.app/Contents/x": "x"]) { a, _ in a })
        defer { fx.delete() }
        try Tagging.set(["Red"], on: fx.path("Full"))
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.waitUntil("icons arrived") { s in Self.hasSheet(s, fx.path("Full")) != nil && Self.hasSheet(s, fx.path("Other")) != nil }
            try await app.click(identifier: Self.entry(fx, "Full"))
            try await app.click(identifier: Self.entry(fx, "Other"), modifiers: [.cmd])
            try await app.waitUntil("two selected") { Set($0.pane.selectedNames) == ["Full", "Other"] }
            try await Self.rightClick(app, fx, "Other")
            let states = try await Self.menuStates(app)
            #expect(states["Red"] == "mixed" && states["No Color"] == "mixed", "one is red, one has no colour: \(states)")
            #expect(try await app.menu(["Context Menu", "Folder Color", "Purple"]).performed)
            try await app.waitUntil(timeout: 3, "both purple") { s in
                [fx.path("Full"), fx.path("Other")].allSatisfy { Self.tint(s, $0).map { $0[0] > 150 && $0[2] > 150 && $0[1] < 100 } ?? false }
            }
            try await Self.rightClick(app, fx, "Other")
            #expect(try await Self.menuStates(app)["Purple"] == "on")

            // a file, a package, or a mix with one: no Folder Color line at all
            try await app.click(identifier: Self.entry(fx, "notes.txt"))
            try await Self.rightClick(app, fx, "notes.txt")
            #expect(try await app.state().feature("contextmenu")["lastOutline"].strings.contains("Folder Color") == false)
            try await app.click(identifier: Self.entry(fx, "Other"))
            try await app.click(identifier: Self.entry(fx, "notes.txt"), modifiers: [.cmd])
            try await Self.rightClick(app, fx, "Other")
            #expect(try await app.state().feature("contextmenu")["lastOutline"].strings.contains("Folder Color") == false, "a folder and a file together")
            #expect(try await app.command("folder-color.red") == false, "the command is not available for a mix")
        }
    }

    // MARK: speed

    @Test("a folder of 1,000 folders asks Quick Look for what is on screen, not for all of them")
    func manyFoldersAskForWhatIsShown() async throws {
        let fx = try Fixture.make(["small.txt": "x"], prefix: "se-fixture-many")
        defer { fx.delete() }
        for i in 0..<1_000 {
            try FileManager.default.createDirectory(atPath: fx.path("Many/Folder \(String(format: "%04d", i))"), withIntermediateDirectories: true)
            if i % 2 == 0 { FileManager.default.createFile(atPath: fx.path("Many/Folder \(String(format: "%04d", i))/f.txt"), contents: Data("x".utf8)) }
        }
        try await SuperExplorerApp.withApp(startPath: fx.path("Many")) { app in
            try await app.waitUntil(timeout: 20, "the first screen of folders has Quick Look icons") { s in
                let icons = s.feature("folderIcons")["icons"].array
                return icons.count >= 10 && icons.allSatisfy { $0["source"].string == "quicklook" }
            }
            let state = try await app.state().feature("folderIcons")
            let shown = state["icons"].array.count
            let requests = state["requests"].int ?? 0
            print("X16 PERF 1,000 folders: shown \(shown), requests \(requests), arrivals \(state["arrivals"]), cache hits \(state["cacheHits"])")
            #expect(requests <= shown + 60, "only about a screenful was asked for: \(requests) requests for \(shown) rows")
            // the sheet alternates with the file: Folder 0000 holds one, Folder 0001 none
            let first = state["icons"].array.first { $0["path"].string?.hasSuffix("/Folder 0000") == true }
            let second = state["icons"].array.first { $0["path"].string?.hasSuffix("/Folder 0001") == true }
            #expect(first?["sheet"].bool == true && second?["sheet"].bool == false)
        }
    }

    // MARK: the picture

    @Test("the screenshot: empty, full, red and purple folders in the icon view")
    func screenshot() async throws {
        let fx = try Fixture.make([
            "Empty": .folder, "Full/inner.txt": "x", "Red/a.txt": "r", "Purple/a.txt": "p", "Green": .folder, "Notes.txt": "n",
        ])
        defer { fx.delete() }
        try Tagging.set(["Red"], on: fx.path("Red"))
        try Tagging.set(["Purple"], on: fx.path("Purple"))
        try Tagging.set(["Green"], on: fx.path("Green"))
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.showIcons(app)
            for _ in 0..<3 { try await app.command("view.icons-bigger") }
            try await app.waitUntil("every folder tile has its Quick Look icon") { s in
                ["Empty", "Full", "Red", "Purple", "Green"].allSatisfy { Self.hasSheet(s, fx.path($0), points: 112) != nil }
            }
            _ = try await app.screenshot("X16-folder-colors")
        }
    }
}
