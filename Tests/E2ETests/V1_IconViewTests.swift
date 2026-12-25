import CoreGraphics
import E2EKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

/// V1 — Icon view with real thumbnails. Every test launches the real `dist/Super Explorer.app` on a fixture (`SE_HOME` = a fixture
/// too) and drives it with real mouse and key events; what the grid shows is read from the accessibility tree
/// (`entry:<path>` cells) and from `state.features["icon-view"]`.

/// A real PNG of `width` × `height` pixels: a gradient with a white ring, so a squashed thumbnail would be visible to the eye too.
func makePNG(width: Int, height: Int) -> Data {
    let space = CGColorSpaceCreateDeviceRGB()
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let block = max(1, min(width, height) / 40)
    for y in stride(from: 0, to: height, by: block) {
        for x in stride(from: 0, to: width, by: block) {
            let r = Double(x) / Double(width), g = Double(y) / Double(height)
            let d = hypot(Double(x) - Double(width) / 2, Double(y) - Double(height) / 2)
            let ring = abs(d - Double(min(width, height)) / 2 + 4) < Double(block) * 1.5
            context.setFillColor(CGColor(red: ring ? 1 : r, green: ring ? 1 : g, blue: ring ? 1 : 0.55, alpha: 1))
            context.fill(CGRect(x: x, y: y, width: block, height: block))
        }
    }
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}

/// One tile as `state.features["icon-view"].tiles` reports it.
struct TileInfo {
    let json: JSONValue
    var name: String { json["name"].string ?? "" }
    var path: String { json["path"].string ?? "" }
    var info: String { json["info"].string ?? "" }
    var badge: String { json["badge"].string ?? "" }
    var hasThumbnail: Bool { json["hasThumbnail"].bool ?? false }
    var thumbnailAspect: Double { json["thumbnailAspect"].double ?? 0 }
    var iconWidth: Double { json["iconWidth"].double ?? 0 }
    var labelLines: Int { json["labelLines"].int ?? 0 }
    var x: Double { json["x"].double ?? 0 }
    var y: Double { json["y"].double ?? 0 }
}

extension SuperExplorerApp {
    func grid() async throws -> JSONValue { try await state().feature("icon-view") }

    func tiles() async throws -> [String: TileInfo] {
        var byName: [String: TileInfo] = [:]
        for t in try await grid()["tiles"].array { let info = TileInfo(json: t); byName[info.name] = info }
        return byName
    }

    /// Poll until `predicate` holds for the grid's state.
    func waitForGrid(timeout: TimeInterval = 8, interval: Duration = .milliseconds(50), _ description: String, _ predicate: @Sendable (JSONValue) -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        var last: JSONValue = .null
        while true {
            last = try await grid()
            if predicate(last) { return }
            if Date() > deadline { throw E2EError.timeout("\(description) (\(timeout)s). Grid: \(last.description.prefix(600))") }
            try await Task.sleep(for: interval)
        }
    }

    /// The names of the selected entries, sorted.
    func selectedNames() async throws -> [String] { try await state().pane.selectedNames.sorted() }
}

@Suite("V1 · Icon view with real thumbnails", .serialized)
struct IconViewTests {
    /// A folder shaped like the GridView artboard: folders with item counts, then mixed files.
    static func gridTree() -> [String: Fixture.Node] {
        var tree: [String: Fixture.Node] = [:]
        for i in 1...18 { tree["Desktop/file-\(i).txt"] = "x" }
        for i in 1...12 { tree["Documents/file-\(i).txt"] = "x" }
        tree["Public/readme.txt"] = "x"
        tree["Public/.DS_Store"] = ""
        tree["Empty"] = .folder
        tree["Pictures/holiday.png"] = .data(makePNG(width: 160, height: 100))
        tree["wide.png"] = .data(makePNG(width: 320, height: 200))
        tree["tall.png"] = .data(makePNG(width: 200, height: 320))
        tree["notes.md"] = "# Notes\n\nsome text\n"
        tree["budget.csv"] = "a,b,c\n1,2,3\n"
        tree["mystery.xyz123"] = "PK"
        tree[longName] = "x"
        tree[".hidden-file"] = "x"
        return tree
    }

    static let longName = "a-name-that-is-much-too-long-to-fit-under-one-icon-in-the-grid-so-it-wraps-and-then-gets-cut-in-the-middle.txt"
    /// What the grid lists (hidden files left out), in Finder order — folders are mixed in with the files.
    static let visible = [longName, "budget.csv", "Desktop", "Documents", "Empty", "mystery.xyz123", "notes.md", "Pictures", "Public", "tall.png", "wide.png"]

    static func entry(_ fx: Fixture, _ name: String) -> String { "entry:\(fx.path(name))" }

    /// Switch the (only) pane to icons the way a user does, with the toolbar's view switch.
    static func showIcons(_ app: SuperExplorerApp, expecting count: Int) async throws {
        try await app.chooseView("Icons")
        try await app.waitUntil("the pane shows icons") { $0.pane.viewMode == "icon" }
        try await app.waitForGrid("the grid shows \(count) entries") { $0["entries"].int == count }
    }

    // MARK: the view

    @Test("the view switch and ⌘1 show a grid: names under icons, item counts under folders, a size slider in the status bar")
    func theGridShowsFoldersAndFiles() async throws {
        let fx = try Fixture.make(Self.gridTree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            #expect(try await app.state().pane.viewMode == "list")
            #expect(try await app.element(identifier: "status.icon-size") == nil, "the slider belongs to the icon view only")

            // the toolbar's view switch is live now (it was a dimmed placeholder in S0.1)
            let switchLines = try await app.state().feature("view-layout")["lines"].array.prefix(4)  // the View and layout pull-down (X25)
            #expect(switchLines.map { $0["title"].string } == ["as Icons", "as List", "as Columns", "as Gallery"])
            #expect(switchLines.first?["enabled"].bool == true)
            try await Self.showIcons(app, expecting: Self.visible.count)

            let els = try await app.elements()
            let cells = els.filter { $0.identifier.hasPrefix("entry:") }
            #expect(cells.count == Self.visible.count, "one element per tile, hidden files not shown: \(cells.count)")
            #expect(cells.allSatisfy { $0.role == "AXCell" })
            #expect(try await app.state().feature("view-layout")["checkedViews"].strings == ["as Icons"], "Icons is the selected view")
            #expect(try await app.state().pane.visibleNames == Self.visible)

            // names under icons; item counts under folders (hidden files never counted), a singular for one
            try await app.waitForGrid("the folders' counts arrive") { $0["tiles"].array.filter { ($0["info"].string ?? "").contains("item") }.count == 5 }
            let tiles = try await app.tiles()
            #expect(tiles["Desktop"]?.info == "18 items")
            #expect(tiles["Documents"]?.info == "12 items")
            #expect(tiles["Public"]?.info == "1 item", ".DS_Store does not count")
            #expect(tiles["Empty"]?.info == "0 items")
            #expect(tiles["Pictures"]?.info == "1 item")
            #expect(els.with(identifier: Self.entry(fx, "Desktop"))?.value == "18 items", "VoiceOver reads the count with the name")

            // GridView artboard: a file says its size under its name and wears its kind badge; a picture is its own badge
            #expect(tiles["notes.md"]?.info == "19 bytes", "the size, as Finder writes it: \(tiles["notes.md"]?.info ?? "")")
            #expect(tiles["budget.csv"]?.info == "12 bytes")
            #expect((tiles["wide.png"]?.info ?? "").hasSuffix("KB") || (tiles["wide.png"]?.info ?? "").hasSuffix("bytes"))
            #expect(tiles["notes.md"]?.badge == "MD")
            #expect(tiles["budget.csv"]?.badge == "CSV")
            #expect(tiles["mystery.xyz123"]?.badge == "XYZ1", "at most four letters")
            #expect(tiles["wide.png"]?.badge == "" && tiles["Desktop"]?.badge == "", "no badge on a picture or a folder")
            #expect(els.with(identifier: Self.entry(fx, "notes.md"))?.value == "MD, 19 bytes", "VoiceOver reads the kind and the size")

            // the header line: what the folder holds, the sort pull-down, the section's title
            #expect(els.text(identifier: "icon-grid.summary") == "5 folders · 6 files")
            #expect(els.text(identifier: "icon-grid.section-title") == "Folders and files")
            let sortButton = try #require(els.with(identifier: "icon-grid.sort"))
            #expect(["AXMenuButton", "AXPopUpButton"].contains(sortButton.role) && sortButton.enabled, "a stock pull-down: \(sortButton)")
            #expect(try await app.grid()["sortTitle"].string == "Sort: Name")

            // the long name wraps to two lines and the rest is cut in the middle, as Finder does
            let long = try #require(tiles.values.first { $0.name.hasPrefix("a-name-that") })
            #expect(long.labelLines == 2, "wrapped to two lines")
            let shown = long.json["label"].string ?? ""
            #expect(shown.contains("…") && shown.hasPrefix("a-name-") && shown.hasSuffix("middle.txt"), "cut in the middle, the extension stays: \(shown)")
            #expect(shown.count < Self.longName.count)
            #expect(tiles["Desktop"]?.labelLines == 1)
            #expect(tiles["Desktop"]?.json["label"].string == "Desktop")

            // status bar: the count and the slider (identifier, label, a range that clamps)
            #expect(els.text(identifier: "status.item-count") == "\(Self.visible.count) items")
            let slider = try #require(els.with(identifier: "status.icon-size"))
            #expect(slider.role == "AXSlider" && slider.label == "Icon size")

            // two tiles selected for the picture
            try await app.click(identifier: Self.entry(fx, "Desktop"))
            try await app.click(identifier: Self.entry(fx, "wide.png"), modifiers: [.cmd])
            try await app.waitUntil("two selected") { Set($0.pane.selectedNames) == ["Desktop", "wide.png"] }
            try await app.waitForText(identifier: "status.selection", equals: "2 selected")
            try await app.screenshot("V1-icon-view")
        }
    }

    @Test("dark mode: system colours for the selection, the names and the slider")
    func darkMode() async throws {
        let fx = try Fixture.make(Self.gridTree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, appearance: .dark) { app in
            try await Self.showIcons(app, expecting: Self.visible.count)
            try await app.waitForGrid("thumbnails") { grid in grid["tilesWithThumbnail"].int ?? 0 >= 3 }
            try await app.click(identifier: Self.entry(fx, "Pictures"))
            try await app.click(identifier: Self.entry(fx, "tall.png"), modifiers: [.cmd])
            try await app.waitUntil("two selected") { Set($0.pane.selectedNames) == ["Pictures", "tall.png"] }
            #expect(try await app.state().focusedWindow?.appearance.lowercased().contains("dark") == true)
            try await app.screenshot("V1-icon-view-dark")
        }
    }

    @Test("⌘1 and the View menu choose icons; the folder name and counts stay")
    func commandOneAndTheMenu() async throws {
        let fx = try Fixture.make(Self.gridTree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let menu = try await app.menu(["View", "as Icons"], perform: false)
            #expect(menu.found && menu.enabled && !menu.checked)
            // what is selected in the list is still selected in the grid
            try await app.click(identifier: Self.entry(fx, "notes.md"))
            try await app.waitUntil("notes.md selected in the list") { $0.pane.selectedNames == ["notes.md"] }
            #expect(try await app.key("cmd+1") == "menu", "⌘1 is a View-menu key equivalent")
            try await app.waitUntil("icons") { $0.pane.viewMode == "icon" }
            try await app.waitForGrid("the grid") { $0["entries"].int == Self.visible.count }
            #expect(try await app.state().pane.selectedNames == ["notes.md"])
            #expect(try await app.element(identifier: Self.entry(fx, "notes.md"))?.selected == true, "the tile is highlighted")
            #expect(try await app.menu(["View", "as Icons"], perform: false).checked, "the menu item is ticked while the pane shows icons")
            #expect(try await app.menu(["View", "Make Icons Bigger"], perform: false).enabled)
            // back to the list from the toolbar
            try await app.chooseView("List")
            try await app.waitUntil("list") { $0.pane.viewMode == "list" }
            #expect(try await app.menu(["View", "Make Icons Bigger"], perform: false).enabled == false, "only meaningful for icons")
            #expect(try await app.element(identifier: "status.icon-size") == nil)
        }
    }

    // MARK: thumbnails

    @Test("images get Quick Look thumbnails that keep their shape; files without one keep their icon")
    func thumbnailsKeepTheirShape() async throws {
        let fx = try Fixture.make(Self.gridTree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.showIcons(app, expecting: Self.visible.count)
            try await app.waitForGrid("the three images have thumbnails") { grid in
                let named = Dictionary(uniqueKeysWithValues: grid["tiles"].array.map { (TileInfo(json: $0).name, TileInfo(json: $0)) })
                return ["wide.png", "tall.png"].allSatisfy { named[$0]?.hasThumbnail == true }
            }
            let tiles = try await app.tiles()
            // Q2.3: the picture inside the thumbnail has the file's own proportions (320 × 200 = 1.6, 200 × 320 = 0.625)
            let wide = try #require(tiles["wide.png"]), tall = try #require(tiles["tall.png"])
            #expect(abs(wide.thumbnailAspect - 1.6) < 0.08, "wide.png is 1.6 : 1, got \(wide.thumbnailAspect)")
            #expect(abs(tall.thumbnailAspect - 0.625) < 0.05, "tall.png is 0.625 : 1, got \(tall.thumbnailAspect)")
            // a file Quick Look knows nothing about, and the folders, keep their file icon
            #expect(tiles["mystery.xyz123"]?.hasThumbnail == false)
            for folder in ["Desktop", "Documents", "Empty", "Pictures", "Public"] { #expect(tiles[folder]?.hasThumbnail == false, "\(folder)") }

            // the service made requests for the files only, in the background, never more than it may at once
            let stats = try await app.state().feature("thumbnails")
            #expect((stats["generated"].int ?? 0) >= 2)
            #expect((stats["requests"].int ?? 0) <= Self.visible.count - 5, "no request for folders: \(stats)")
            #expect((stats["maxConcurrent"].int ?? 0) == 8)
        }
    }

    // MARK: selection and keyboard

    @Test("click, ⌘-click, ⇧-click, ⌘A and the arrow keys (in two dimensions) select; the model follows; Return and ⌘↓ open")
    func selectionAndKeyboard() async throws {
        var tree: [String: Fixture.Node] = [:]
        for i in 1...30 { tree[String(format: "item-%02d.txt", i)] = "x" }
        tree["Folder/inside.txt"] = "x"
        let fx = try Fixture.make(tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.showIcons(app, expecting: 31)
            let columns = try await app.grid()["columns"].int ?? 0
            #expect(columns >= 4, "a wide window holds several columns, got \(columns)")

            // names in display order: Finder order mixes the folder in
            let names = try await app.state().pane.visibleNames
            #expect(names.first == "Folder")

            // click selects one; the status bar says so
            try await app.click(identifier: Self.entry(fx, names[2]))
            try await app.waitUntil("one selected") { $0.pane.selectedNames == [names[2]] }
            try await app.waitForText(identifier: "status.selection", equals: "1 selected")
            let selectedCell = try await app.element(identifier: Self.entry(fx, names[2]))
            #expect(selectedCell?.selected == true, "the tile reports itself selected to accessibility")

            // ⌘-click toggles, ⇧-click selects the range from the click before
            try await app.click(identifier: Self.entry(fx, names[4]), modifiers: [.cmd])
            try await app.waitUntil("two selected") { Set($0.pane.selectedNames) == [names[2], names[4]] }
            try await app.click(identifier: Self.entry(fx, names[2]), modifiers: [.cmd])
            try await app.waitUntil("⌘-click toggled it off") { $0.pane.selectedNames == [names[4]] }
            try await app.click(identifier: Self.entry(fx, names[1]))
            try await app.click(identifier: Self.entry(fx, names[3]), modifiers: [.shift])
            try await app.waitUntil("a range") { Set($0.pane.selectedNames) == Set(names[1...3]) }

            // arrows move in two dimensions: → one tile, ↓ one row (= `columns` tiles), ← and ↑ back
            try await app.click(identifier: Self.entry(fx, names[0]))
            try await app.key("right")
            try await app.waitUntil("→") { $0.pane.selectedNames == [names[1]] }
            try await app.key("down")
            try await app.waitUntil("↓ moves a whole row") { $0.pane.selectedNames == [names[1 + columns]] }
            try await app.key("left")
            try await app.waitUntil("←") { $0.pane.selectedNames == [names[columns]] }
            try await app.key("up")
            try await app.waitUntil("↑") { $0.pane.selectedNames == [names[0]] }

            // ⇧ + an arrow grows the selection in reading order from the anchor; ⇧ + ↓ takes a whole row with it
            try await app.click(identifier: Self.entry(fx, names[1]))
            try await app.key("shift+right")
            try await app.key("shift+right")
            try await app.waitUntil("⇧→ twice") { Set($0.pane.selectedNames) == Set(names[1...3]) }
            try await app.key("shift+left")
            try await app.waitUntil("⇧← shrinks it again") { Set($0.pane.selectedNames) == Set(names[1...2]) }
            try await app.key("shift+down")
            try await app.waitUntil("⇧↓") { Set($0.pane.selectedNames) == Set(names[1...(2 + columns)]) }

            // ⌘A selects everything
            try await app.key("cmd+a")
            try await app.waitUntil("everything") { $0.pane.selectedNames.count == 31 }

            // Return renames in place and ⌘O / ⌘↓ open, as in Finder and in the list (F1)
            try await app.click(identifier: Self.entry(fx, "item-05.txt"))
            try await app.key("return")
            try await app.waitUntil("the tile's name is being edited") { $0.feature("fileops")["rename"]["path"].string == fx.path("item-05.txt") }
            try await app.type("renamed")
            try await app.key("return")
            try await app.waitUntil("renamed, still selected") { $0.pane.selectedNames == ["renamed.txt"] && $0.feature("fileops")["rename"].isNull }
            try await app.waitForGrid("the tile shows the new name") { $0["tiles"].array.contains { $0["name"].string == "renamed.txt" } }
            try await app.key("cmd+o")
            try await app.waitUntil("the file was opened") { $0.opened == [fx.path("renamed.txt")] }
            // (the new name sorts to the end, and the grid went there with it: X28)
            #expect(try await app.command("icon-view.scroll-to-start"))
            try await app.waitForGrid("at the top again") { ($0["scrollY"].double ?? 1) <= 0 }
            try await app.click(identifier: Self.entry(fx, "Folder"))
            try await app.key("cmd+down")
            try await app.waitUntil("⌘↓ entered the folder") { $0.pane.path == fx.path("Folder") }
            // the grid follows the pane into the folder; Up leaves the folder we came from selected
            try await app.waitForGrid("Folder's grid") { $0["entries"].int == 1 }
            try await app.key("cmd+up")
            try await app.waitUntil("back, with Folder selected") { $0.pane.path == fx.path && $0.pane.selectedNames == ["Folder"] }
            try await app.waitForGrid("Folder is highlighted in the grid") { grid in grid["entries"].int == 31 }
            #expect(try await app.element(identifier: Self.entry(fx, "Folder"))?.selected == true)
        }
    }

    @Test("the header's sort pull-down sorts the grid — and the list agrees, because it is the pane's sort")
    func theSortPullDownSortsThePane() async throws {
        let fx = try Fixture.make(["Zeta": .folder, "Alpha": .folder, "b.txt": "bb", "a.pdf": "aaaa", "c.md": "c"])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.showIcons(app, expecting: 5)
            #expect(try await app.state().pane.visibleNames == ["a.pdf", "Alpha", "b.txt", "c.md", "Zeta"], "by name, folders mixed in")
            #expect(try await app.elements().text(identifier: "icon-grid.summary") == "2 folders · 3 files")

            // the pull-down's items are commands (a pull-down's menu is modal, so the test runs what the items run)
            #expect(try await app.command("icon-view.sort.kind"))
            try await app.waitUntil("sorted by kind") { $0.pane.json["sort"]["key"].string == "kind" }
            try await app.waitForGrid("the pull-down says so") { $0["sortTitle"].string == "Sort: Kind, then name" }
            let byKind = try await app.state().pane.visibleNames
            #expect(byKind.firstIndex(of: "Alpha")! + 1 == byKind.firstIndex(of: "Zeta")!, "the folders sit together, by name: \(byKind)")
            // the tiles are in that order on screen, row by row
            try await app.waitForGrid("the tiles are in that order") { $0["tiles"].array.map { $0["name"].string ?? "" } == byKind }
            let sortElement = try #require(try await app.element(identifier: "icon-grid.sort"))
            #expect("\(sortElement.label) \(sortElement.value) \(sortElement.text)".contains("Kind, then name"), "the pull-down's title is readable: \(sortElement)")

            #expect(try await app.command("icon-view.sort.size"))
            #expect(try await app.command("icon-view.sort.descending"))
            try await app.waitForGrid("size, descending") { $0["sortTitle"].string == "Sort: Size (descending)" }
            let bySize = try await app.state().pane.visibleNames.filter { $0.contains(".") }
            #expect(bySize == ["a.pdf", "b.txt", "c.md"], "largest first: \(bySize)")

            // the list shows the same order: one sort per pane
            try await app.chooseView("List")
            try await app.waitUntil("list") { $0.pane.viewMode == "list" }
            #expect(try await app.state().pane.visibleNames.filter { $0.contains(".") } == ["a.pdf", "b.txt", "c.md"])
            #expect(try await app.command("icon-view.sort.name") == false, "the grid's sort commands belong to the icon view")
        }
    }

    @Test("⌘X fades the cut tiles until they are pasted, as in the list")
    func cutTilesAreFaded() async throws {
        let fx = try Fixture.make(["Alpha": .folder, "a.txt": "a", "b.txt": "b"])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.showIcons(app, expecting: 3)
            try await app.click(identifier: Self.entry(fx, "a.txt"))
            try await app.waitUntil("a.txt selected") { $0.pane.selectedNames == ["a.txt"] }
            try await app.key("cmd+x")
            try await app.waitForGrid("a.txt is faded, the others are not") { grid in
                let dimmed = grid["tiles"].array.filter { $0["dimmed"].bool == true }.map { $0["name"].string ?? "" }
                return dimmed == ["a.txt"]
            }
            // pasting it into Alpha moves it: the tile leaves this folder
            try await app.doubleClick(identifier: Self.entry(fx, "Alpha"))
            try await app.waitUntil("in Alpha") { $0.pane.path == fx.path("Alpha") }
            try await app.key("cmd+v")
            try await app.waitForGrid("a.txt arrived, not faded") { grid in
                grid["tiles"].array.contains { $0["name"].string == "a.txt" && $0["dimmed"].bool == false }
            }
        }
    }

    @Test("a folder's custom icon shows as soon as it is set, and goes when it is removed")
    func aCustomFolderIconIsFollowed() async throws {
        let fx = try Fixture.make(Self.gridTree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.showIcons(app, expecting: Self.visible.count)
            try await app.waitForGrid("counts") { $0["tiles"].array.filter { ($0["info"].string ?? "").contains("item") }.count == 5 }
            try await Task.sleep(for: .milliseconds(900))  // the child-folder stream is live
            let before = try await app.grid()["iconBakes"].int ?? 0
            // what Finder's Get Info does when a picture is pasted on a folder's icon: an "Icon\r" file inside it
            var iconFile = URL(fileURLWithPath: fx.path("Desktop") + "/Icon\r")
            FileManager.default.createFile(atPath: iconFile.path, contents: Data())
            var hidden = URLResourceValues()
            hidden.isHidden = true
            try iconFile.setResourceValues(hidden)
            try await app.waitForGrid("the folder's icon was read again") { ($0["iconBakes"].int ?? 0) > before }
            try await app.waitForGrid("the invisible icon file does not count") { $0["tiles"].array.contains { $0["name"].string == "Desktop" && $0["info"].string == "18 items" } }
            let after = try await app.grid()["iconBakes"].int ?? 0
            #expect(after - before <= 2, "only the folder that changed is drawn again (once per change): \(after - before)")
            #expect(after > before)
        }
    }

    @Test("a double-click opens a folder (and shows its own grid) or a file (with its app)")
    func doubleClickOpens() async throws {
        let fx = try Fixture.make(Self.gridTree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.showIcons(app, expecting: Self.visible.count)
            try await app.doubleClick(identifier: Self.entry(fx, "notes.md"))
            try await app.waitUntil("notes.md was opened") { $0.opened == [fx.path("notes.md")] }
            #expect(try await app.state().pane.path == fx.path, "a file does not navigate")
            try await app.doubleClick(identifier: Self.entry(fx, "Pictures"))
            try await app.waitUntil("Pictures opened") { $0.pane.path == fx.path("Pictures") }
            try await app.waitForGrid("holiday.png in the grid") { $0["entries"].int == 1 }
            #expect(try await app.state().pane.viewMode == "icon", "still the icon view inside the folder")
            #expect(try await app.element(identifier: Self.entry(fx, "Pictures/holiday.png")) != nil)
        }
    }

    // MARK: rubber band

    @Test("dragging a rectangle from empty space selects the tiles it touches; ⌘ adds to the selection; a click on empty space clears")
    func rubberBandSelects() async throws {
        let fx = try Fixture.make(Self.gridTree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.showIcons(app, expecting: Self.visible.count)
            let els = try await app.elements()
            let grid = try #require(els.with(identifier: "icon-grid")).frame
            let names = try await app.state().pane.visibleNames
            func frame(_ name: String) throws -> CGRect { try #require(els.with(identifier: Self.entry(fx, name))).frame }
            let first = try frame(names[0]), third = try frame(names[2]), fifth = try frame(names[4]), seventh = try frame(names[6])

            // press in the gap above the first tile (empty space), drag over the first three
            #expect(first.minY - 5 > grid.minY)
            try await app.drag(fromX: first.minX - 5, fromY: first.minY - 5, toX: third.midX, toY: first.midY)
            try await app.waitUntil("the rectangle selected the first three") { Set($0.pane.selectedNames) == Set(names[0...2]) }

            // a plain rectangle elsewhere replaces the selection …
            try await app.drag(fromX: fifth.minX - 5, fromY: fifth.minY - 5, toX: seventh.midX, toY: fifth.midY)
            try await app.waitUntil("a new rectangle replaces it") { Set($0.pane.selectedNames) == Set(names[4...6]) }

            // … a ⌘ rectangle adds to it
            try await app.drag(fromX: first.minX - 5, fromY: first.minY - 5, toX: first.midX, toY: first.midY, modifiers: [.cmd])
            try await app.waitUntil("⌘ keeps the earlier selection and adds the new tile") { Set($0.pane.selectedNames) == Set(names[4...6] + [names[0]]) }

            // a click on empty space clears the selection
            try await app.click(x: grid.midX, y: grid.maxY - 40)
            try await app.waitUntil("a click on empty space clears the selection") { $0.pane.selection.isEmpty }
        }
    }

    // MARK: icon size

    @Test("the status bar's slider resizes the tiles, Make Icons Bigger / Smaller step it, and the size is remembered")
    func iconSizeSlider() async throws {
        let fx = try Fixture.make(["wide.png": .data(makePNG(width: 320, height: 200)), "tall.png": .data(makePNG(width: 200, height: 320)), "Folder/a.txt": "x"])
        let userData = "/private/tmp/se-ud-v1-\(UUID().uuidString.prefix(8).lowercased())"
        defer { fx.delete(); try? FileManager.default.removeItem(atPath: userData) }
        try FileManager.default.createDirectory(atPath: userData, withIntermediateDirectories: true)

        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData) { app in
            try await Self.showIcons(app, expecting: 3)
            #expect(try await app.grid()["iconSize"].double == 64, "Finder's default size")
            let startWidth = try #require(try await app.tiles()["wide.png"]).iconWidth
            #expect(startWidth == 64)

            // drag the knob to the right end: the biggest icons
            let slider = try #require(try await app.element(identifier: "status.icon-size")).frame
            try await app.drag(fromX: slider.minX + slider.width * 0.14, fromY: slider.midY, toX: slider.maxX + 40, toY: slider.midY, steps: 6)
            try await app.waitForGrid("icons at the maximum") { $0["iconSize"].double == 256 }
            let big = try #require(try await app.tiles()["wide.png"])
            #expect(big.iconWidth == 256)
            try await app.waitForGrid("a bigger thumbnail was made for the bigger tile") { grid in
                (grid["tiles"].array.first { $0["name"].string == "wide.png" }?["thumbnailPixels"][0].int ?? 0) >= 256
            }
            // the same picture is still 1.6 : 1
            let bigWide = try #require(try await app.tiles()["wide.png"])
            #expect(abs(bigWide.thumbnailAspect - 1.6) < 0.08)
            try await app.screenshot("V1-icon-view-large")

            // the menu steps by 16 points
            try await app.menu(["View", "Make Icons Smaller"])
            try await app.waitForGrid("one step smaller") { $0["iconSize"].double == 240 }
            try await app.menu(["View", "Make Icons Bigger"])
            try await app.waitForGrid("one step bigger") { $0["iconSize"].double == 256 }

            // drag it down to the smallest
            let slider2 = try #require(try await app.element(identifier: "status.icon-size")).frame
            try await app.drag(fromX: slider2.maxX - 8, fromY: slider2.midY, toX: slider2.minX - 40, toY: slider2.midY, steps: 6)
            try await app.waitForGrid("icons at the minimum") { $0["iconSize"].double == 32 }
            for _ in 1...5 { try await app.menu(["View", "Make Icons Bigger"]) }
            try await app.waitForGrid("five steps up from the minimum") { $0["iconSize"].double == 112 }
        }

        // a fresh launch with the same settings folder: the size is back
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData) { app in
            try await Self.showIcons(app, expecting: 3)
            #expect(try await app.grid()["iconSize"].double == 112, "remembered")
        }
    }

    // MARK: per-folder view choice

    @Test("each folder remembers its own view, across navigation and relaunches")
    func eachFolderRemembersItsView() async throws {
        let fx = try Fixture.make(["Photos/a.png": .data(makePNG(width: 80, height: 60)), "Docs/b.txt": "x", "top.txt": "x"])
        let userData = "/private/tmp/se-ud-v1-\(UUID().uuidString.prefix(8).lowercased())"
        defer { fx.delete(); try? FileManager.default.removeItem(atPath: userData) }
        try FileManager.default.createDirectory(atPath: userData, withIntermediateDirectories: true)

        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData) { app in
            #expect(try await app.state().pane.viewMode == "list", "a folder nobody chose a view for opens in the default")
            // Photos: icons.  Docs: stays a list.
            try await app.doubleClick(identifier: Self.entry(fx, "Photos"))
            try await app.waitUntil("in Photos") { $0.pane.path == fx.path("Photos") }
            try await app.key("cmd+1")
            try await app.waitUntil("Photos shows icons") { $0.pane.viewMode == "icon" }
            try await app.key("cmd+[")
            try await app.waitUntil("back at the top") { $0.pane.path == fx.path }
            // the top folder was never given a view: it keeps the one the pane has (icons, from Photos) until the user chooses
            try await app.chooseView("List")
            try await app.waitUntil("the top folder is a list") { $0.pane.viewMode == "list" }
            try await app.doubleClick(identifier: Self.entry(fx, "Docs"))
            try await app.waitUntil("in Docs") { $0.pane.path == fx.path("Docs") }
            try await app.waitUntil("Docs is a list too") { $0.pane.viewMode == "list" }
            // forward and back between them: each comes back as it was chosen
            try await app.key("cmd+[")
            try await app.waitUntil("top") { $0.pane.path == fx.path }
            try await app.doubleClick(identifier: Self.entry(fx, "Photos"))
            try await app.waitUntil("Photos is icons again, by itself") { $0.pane.path == fx.path("Photos") && $0.pane.viewMode == "icon" }
            try await app.waitForGrid("Photos' grid") { $0["entries"].int == 1 }
            try await app.key("cmd+up")
            try await app.waitUntil("the top folder is a list again") { $0.pane.path == fx.path && $0.pane.viewMode == "list" }
        }

        // after a relaunch: Photos opens as icons, the top folder as a list. (The same settings folder also holds the session —
        // N2 brings the last run's windows back, whatever the start folder says — so it is put away: these launches are about a
        // NEW window on a folder, which only the folder's own remembered view decides.)
        let session = userData + "/settings/session.json"
        try? FileManager.default.removeItem(atPath: session)
        try await SuperExplorerApp.withApp(startPath: fx.path("Photos"), userData: userData) { app in
            try await app.waitUntil("Photos opens as icons") { $0.pane.path == fx.path("Photos") && $0.pane.viewMode == "icon" }
        }
        try? FileManager.default.removeItem(atPath: session)
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData) { app in
            let mode = try await app.state().pane.viewMode
            #expect(mode == "list")
        }
    }

    // MARK: item counts follow the folder

    @Test("a folder's item count follows files that appear and vanish in it")
    func itemCountsFollowTheFolder() async throws {
        let fx = try Fixture.make(["Inbox/one.txt": "x", "Inbox/two.txt": "x", "Other/x.txt": "x"])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.showIcons(app, expecting: 2)
            try await app.waitForGrid("counts") { grid in grid["tiles"].array.contains { $0["name"].string == "Inbox" && $0["info"].string == "2 items" } }
            try fx.write("Inbox/three.txt", "x")
            try await app.waitForGrid("a created file is counted") { grid in grid["tiles"].array.contains { $0["name"].string == "Inbox" && $0["info"].string == "3 items" } }
            try fx.remove("Inbox/one.txt")
            try fx.remove("Inbox/two.txt")
            try await app.waitForGrid("removed files are not") { grid in grid["tiles"].array.contains { $0["name"].string == "Inbox" && $0["info"].string == "1 item" } }
            let others = try #require(try await app.tiles()["Other"])
            #expect(others.info == "1 item", "a folder nobody touched keeps its count")
        }
    }

    // MARK: a big folder

    @Test("a folder of 5,000 images opens at once, loads only the thumbnails on screen, and scrolls without dropping frames")
    func fiveThousandImagesScrollSmoothly() async throws {
        // 20 different small pictures, 250 copies each: 5,000 files Quick Look must each thumbnail on its own
        let pictures = (0..<20).map { makePNG(width: 120 + $0 * 4, height: 80 + ($0 % 5) * 8) }
        var tree: [String: Fixture.Node] = [:]
        for i in 0..<5000 { tree[String(format: "photo-%04d.png", i)] = .data(pictures[i % pictures.count]) }
        let fx = try Fixture.make(tree)
        defer { fx.delete() }
        let speed = ProcessInfo.processInfo.environment["SE_ICON_BENCH_SPEED"] ?? "4000"
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_ICON_BENCH_SPEED": speed]) { app in
            let opened = Date()
            try await Self.showIcons(app, expecting: 5000)
            try await app.waitForGrid("the first screenful has thumbnails") { ($0["tilesWithThumbnail"].int ?? 0) >= 20 }
            let firstScreen = Date().timeIntervalSince(opened)
            let visible = try await app.grid()["visibleTiles"].int ?? 0
            #expect(visible < 400, "the grid is windowed: only the tiles on screen exist, got \(visible)")
            let early = try await app.state().feature("thumbnails")
            #expect((early["requests"].int ?? 0) < 600, "nothing was asked for below the fold: \(early["requests"])")

            // a scripted scroll from the top to the very bottom at 4,000 points a second (a firm flick; `SE_ICON_BENCH_SPEED` changes it)
            #expect(try await app.command("icon-view.bench-scroll"))
            // (asking the app for its state costs the main thread real time — a state answer lists 5,000 names — so the scroll is
            // left alone for most of its run and asked about rarely: the measurement must not measure the test)
            try await Task.sleep(for: .seconds(5))
            try await app.waitForGrid(timeout: 90, interval: .seconds(1), "the scroll reached the bottom") { $0["bench"]["running"].bool == false }
            let grid = try await app.grid()
            let bench = grid["bench"]
            let thumbs = try await app.state().feature("thumbnails")
            let frames = bench["frames"].int ?? 0
            let dropped = bench["droppedFrames"].int ?? 0
            print("""
                V1-BENCH 5,000 images · first screen with thumbnails after \(String(format: "%.2f", firstScreen)) s
                V1-BENCH scroll (\(bench["source"].string ?? "?")): \(frames) frames in \(String(format: "%.1f", bench["seconds"].double ?? 0)) s, dropped \(dropped) (\(String(format: "%.1f", Double(dropped) * 100 / Double(max(frames, 1)))) %), \
                interval p50 \(String(format: "%.1f", bench["p50Ms"].double ?? 0)) ms p95 \(String(format: "%.1f", bench["p95Ms"].double ?? 0)) ms max \(String(format: "%.1f", bench["maxIntervalMs"].double ?? 0)) ms (display \(String(format: "%.1f", bench["nominalMs"].double ?? 0)) ms)
                V1-BENCH thumbnails: \(thumbs.description)
                """)
            #expect(frames > 100, "the scroll ran: \(bench)")
            // "dropped" counts frames later than 1.5 display intervals, which depends on the refresh rate (60 or 120 Hz) and on what else the
            // Mac is doing, so the assertions are about what a user sees at any rate: the typical gap stays near one frame, hitches (> 50 ms)
            // are rare and none is long. A release build on an idle Mac drops none. The regression this guards against — file icons that go
            // through IconServices on every tile — made the typical gap 50–95 ms.
            let hitches = bench["hitches"].int ?? 0
            let timing = {
                #expect((bench["p50Ms"].double ?? 999) < 33, "the typical frame gap stays under two 60 Hz frames: \(bench)")
                #expect(Double(hitches) / Double(frames) < 0.03, "fewer than 3 % of the gaps exceed 50 ms: \(bench)")
                #expect((bench["maxIntervalMs"].double ?? 0) < 400, "no single hitch over 0.4 s: \(bench)")
            }
            // several worktrees run the whole suite at once on one Mac: on a machine busier than half its cores the frame gaps measure the
            // scheduler, not the grid (54 % hitches at load 20, 0.9 % idle) — then a miss is reported as a known issue, never as a pass
            var load = [Double](repeating: 0, count: 1)
            if getloadavg(&load, 1) == 1, load[0] > Double(ProcessInfo.processInfo.activeProcessorCount) / 2 {
                withKnownIssue("frame timing at load \(load[0]) on \(ProcessInfo.processInfo.activeProcessorCount) cores", isIntermittent: true) { timing() }
            } else {
                timing()
            }
            // never more than 8 requests at once, and not one request per tile EVER shown more than once
            #expect((thumbs["peakInFlight"].int ?? 99) <= 8)
            // 5,000 pictures went past: the thumbnail cache has a cost limit, so the app's memory does not grow with the folder
            let memory = thumbs["residentMB"].double ?? 9999
            print("V1-BENCH memory after the scroll: \(Int(memory)) MB (thumbnail cache limit \(thumbs["cacheLimitMB"]) MB)")
            #expect(memory < 500, "memory stays bounded after scrolling through 5,000 images: \(memory) MB")
            #expect((thumbs["requests"].int ?? 99999) <= 5000 + 100, "each tile asked at most about once: \(thumbs)")

            // at the very end the last row is fully above the status bar (the grid's bottom inset is the bar's height)
            let end = try await app.grid()
            #expect((end["insetBottom"].double ?? 0) > 0, "the status bar accessory insets the grid: \(end["insetBottom"])")
            #expect(abs((end["scrollY"].double ?? 0) + (end["viewportHeight"].double ?? 0) - (end["contentHeight"].double ?? 0) - (end["insetBottom"].double ?? 0)) < 2, "the scroll reached the true end")

            // at the bottom: the last pictures have their thumbnails
            try await app.waitForGrid("the bottom tiles get thumbnails") { grid in
                let tiles = grid["tiles"].array
                return !tiles.isEmpty && tiles.suffix(8).allSatisfy { $0["hasThumbnail"].bool == true }
            }
            try await app.screenshot("V1-icon-view-5000")
        }
    }

    @Test("tiles that scroll away stop asking Quick Look: queued requests leave the queue and the tiles on screen are served")
    func scrolledAwayTilesAreCancelled() async throws {
        let picture = makePNG(width: 120, height: 80)
        var tree: [String: Fixture.Node] = [:]
        for i in 0..<800 { tree[String(format: "p-%04d.png", i)] = .data(picture) }
        let fx = try Fixture.make(tree)
        defer { fx.delete() }
        // every request waits 300 ms before Quick Look is asked, so the first screen is still queued when we leave it
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_THUMBNAIL_DELAY_MS": "300"]) { app in
            try await Self.showIcons(app, expecting: 800)
            try await app.waitUntil("the first screen asked for its thumbnails") { ($0.feature("thumbnails")["requests"].int ?? 0) >= 30 }
            #expect(try await app.command("icon-view.scroll-to-end"))
            try await app.waitForGrid(timeout: 20, "the tiles at the bottom get their thumbnails") { grid in
                let tiles = grid["tiles"].array
                return tiles.count >= 8 && tiles.suffix(8).allSatisfy { $0["hasThumbnail"].bool == true }
            }
            let stats = try await app.state().feature("thumbnails")
            let cancelled = stats["cancelled"].int ?? 0, generated = stats["generated"].int ?? 0, requests = stats["requests"].int ?? 0
            #expect(cancelled >= 15, "the first screen's queued requests were cancelled when it scrolled away: \(stats)")
            #expect(generated < requests - 15, "…so Quick Look was asked for far fewer thumbnails than tiles were shown: \(stats)")
            #expect((stats["peakInFlight"].int ?? 99) <= 8)
            // coming back, the first tiles get their thumbnails (a cancelled request is nothing to remember)
            #expect(try await app.command("icon-view.scroll-to-start"))
            try await app.waitForGrid(timeout: 20, "the first tiles are served after all") { grid in
                grid["tiles"].array.prefix(8).allSatisfy { $0["hasThumbnail"].bool == true }
            }
        }
    }
}
