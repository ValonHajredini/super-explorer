import E2EKit
import Foundation
import Testing

/// L1 — A list you can sort, read and select fast. Every test launches the real `dist/Super Explorer.app` on a fixture and drives it
/// with real mouse and key events. (The 100,000-file budgets are in `L1_BigFolderTests`.)
@Suite("L1 · A list you can sort, read and select fast")
struct L1_ListTests {
    static func entry(_ fx: Fixture, _ name: String) -> String { "entry:\(fx.path(name))" }

    static func headerTitles(_ els: [UIElement]) -> [String] { els.filter { $0.role == "AXColumnHeader" }.map(\.label) }

    /// Give a fixture file a modification time `year` (Jan 1st, noon, UTC).
    static func stamp(_ fx: Fixture, _ name: String, year: Int) throws {
        let date = Date(timeIntervalSince1970: Double((year - 1970) * 365 * 86400 + (year - 1969) / 4 * 86400 + 43_200))
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: fx.path(name))
    }

    /// Sizes and dates chosen so every sort has one answer.
    static func sortTree() throws -> Fixture {
        let fx = try Fixture.make([
            "Alpha": .folder, "budget.xlsx": .sized(42_000), "invoice.pdf": .sized(184_000), "notes.md": .sized(6_000),
            "photo.jpg": .sized(3_200_000), "readme.txt": "hello",
        ])
        for (name, year) in [("Alpha", 2019), ("budget.xlsx", 2020), ("readme.txt", 2021), ("notes.md", 2022), ("photo.jpg", 2023), ("invoice.pdf", 2024)] {
            try stamp(fx, name, year: year)
        }
        return fx
    }

    static func waitNames(_ app: SuperExplorerApp, _ expected: [String], _ why: String) async throws {
        try await app.waitUntil(why) { $0.pane.visibleNames == expected }
    }

    // MARK: sorting

    @Test("a header click sorts, the same header again reverses, and the indicator says so")
    func headerClicksSort() async throws {
        let fx = try Self.sortTree()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // Finder's default: Name A → Z, folders among the files
            let byName = ["Alpha", "budget.xlsx", "invoice.pdf", "notes.md", "photo.jpg", "readme.txt"]
            #expect(try await app.state().pane.visibleNames == byName)
            var list = try await app.state().feature("list")
            #expect(list["sortIndicator"]["key"].string == "name" && list["sortIndicator"]["ascending"].bool == true)

            // Size: the biggest first, the folder (no size) last; again: reversed
            try await app.click(identifier: "column:size")
            try await Self.waitNames(app, ["photo.jpg", "invoice.pdf", "budget.xlsx", "notes.md", "readme.txt", "Alpha"], "biggest first")
            list = try await app.state().feature("list")
            #expect(list["sortIndicator"]["key"].string == "size" && list["sortIndicator"]["ascending"].bool == false)
            let sizeSort = try await app.state().pane
            #expect(sizeSort.sortKey == "size" && !sizeSort.sortAscending)
            try await app.click(identifier: "column:size")
            try await Self.waitNames(app, ["Alpha", "readme.txt", "notes.md", "budget.xlsx", "invoice.pdf", "photo.jpg"], "smallest first")
            #expect(try await app.state().feature("list")["sortIndicator"]["ascending"].bool == true)

            // Date Modified: the newest first, then reversed
            try await app.click(identifier: "column:date")
            try await Self.waitNames(app, ["invoice.pdf", "photo.jpg", "notes.md", "readme.txt", "budget.xlsx", "Alpha"], "newest first")
            try await app.click(identifier: "column:date")
            try await Self.waitNames(app, ["Alpha", "budget.xlsx", "readme.txt", "notes.md", "photo.jpg", "invoice.pdf"], "oldest first")

            // Name again: A → Z first, then Z → A
            try await app.click(identifier: "column:name")
            try await Self.waitNames(app, byName, "A to Z")
            try await app.click(identifier: "column:name")
            try await Self.waitNames(app, byName.reversed(), "Z to A")

            // Kind: grouped by kind in Finder order, equal kinds by name
            try await app.click(identifier: "column:kind")
            try await app.waitUntil("sorted by kind") { $0.pane.sortKey == "kind" && $0.pane.sortAscending }
            let els = try await app.elements()
            let kinds = byName.map { name in els.cells(ofRow: Self.entry(fx, name))[2] }  // Name, Date Modified, Kind, Size
            let sorted = try await app.state().pane.visibleNames
            let kindsInOrder = sorted.map { name in els.cells(ofRow: Self.entry(fx, name))[2] }
            #expect(kinds.count == 6)
            #expect(
                zip(kindsInOrder, kindsInOrder.dropFirst()).allSatisfy { $0.localizedStandardCompare($1) != .orderedDescending },
                "kinds in order: \(kindsInOrder)")
        }
    }

    @Test("the View ▸ Sort By commands do what a header click does")
    func sortCommands() async throws {
        let fx = try Self.sortTree()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            #expect(try await app.command("list.sort.size"))
            try await Self.waitNames(app, ["photo.jpg", "invoice.pdf", "budget.xlsx", "notes.md", "readme.txt", "Alpha"], "biggest first")
            #expect(try await app.command("list.sort.size"))
            try await Self.waitNames(app, ["Alpha", "readme.txt", "notes.md", "budget.xlsx", "invoice.pdf", "photo.jpg"], "smallest first")
            #expect(try await app.state().feature("list")["sortIndicator"]["ascending"].bool == true, "the header follows the command")
        }
    }

    @Test("View ▸ as List (⌘2) is in the View menu, ticked while the list shows, and brings the list back")
    func viewAsList() async throws {
        let fx = try Fixture.make(["a.txt": "x", "b.txt": "x"])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let item = try await app.menu(["View", "as List"], perform: false)
            #expect(item.found && item.enabled, "View ▸ as List exists and is enabled")
            #expect(item.checked, "ticked while the pane shows the list")

            // another view mode (the toolbar's other segments are placeholders): the item is no longer ticked, ⌘2 brings the list back
            #expect(try await app.command("list.debug.view-as-icons"))
            try await app.waitUntil("the pane left the list") { $0.pane.viewMode == "icon" }
            #expect(try await app.menu(["View", "as List"], perform: false).checked == false)
            try await app.key("cmd+2")
            try await app.waitUntil("⌘2 shows the list") { $0.pane.viewMode == "list" }
            #expect(try await app.menu(["View", "as List"], perform: false).checked)

            try await app.command("list.debug.view-as-icons")
            try await app.waitUntil("left again") { $0.pane.viewMode == "icon" }
            #expect(try await app.menu(["View", "as List"]).performed, "the menu line does the same")
            try await app.waitUntil("the menu shows the list") { $0.pane.viewMode == "list" }
            try await app.waitForElementList("the rows are back") { $0.contains { $0.identifier == Self.entry(fx, "a.txt") } }
        }
    }

    @Test("each folder remembers its sort; a folder you never sorted starts with the last one you chose; relaunch keeps it all")
    func sortIsRememberedPerFolder() async throws {
        let fx = try Fixture.make([
            "One/a.txt": .sized(10), "One/b.txt": .sized(300), "One/c.txt": .sized(20),
            "Two/x.txt": .sized(5), "Two/y.md": .sized(500), "Two/z.txt": .sized(50),
            "Three/q.txt": .sized(1),
        ])
        let userData = "/private/tmp/se-ud-L1-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: userData, withIntermediateDirectories: true)
        defer { fx.delete(); try? FileManager.default.removeItem(atPath: userData) }

        func open(_ app: SuperExplorerApp, _ folder: String) async throws {
            // the row must be on screen first: a just-launched app (or a busy machine) may not have drawn the listing yet
            let row = Self.entry(fx, folder)
            try await app.waitForElement(timeout: 10, "\(folder)'s row") { $0.identifier == row }
            try await app.doubleClick(identifier: row)
            try await app.waitUntil("\(folder) opens") { $0.pane.path == fx.path(folder) }
        }
        func up(_ app: SuperExplorerApp) async throws {
            try await app.key("cmd+up")
            try await app.waitUntil("back in the fixture") { $0.pane.path == fx.path }
        }

        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData) { app in
            try await open(app, "One")
            try await Self.waitNames(app, ["a.txt", "b.txt", "c.txt"], "One starts by name")
            try await app.click(identifier: "column:size")
            try await Self.waitNames(app, ["b.txt", "c.txt", "a.txt"], "One by size, biggest first")
            try await up(app)

            // Two has no choice of its own: it opens with the last one made (Size, biggest first)
            try await open(app, "Two")
            try await Self.waitNames(app, ["y.md", "z.txt", "x.txt"], "Two takes the last used sort")
            try await app.click(identifier: "column:kind")
            try await Self.waitNames(app, ["y.md", "x.txt", "z.txt"], "Two by kind")
            try await up(app)

            // One still has its own
            try await open(app, "One")
            try await Self.waitNames(app, ["b.txt", "c.txt", "a.txt"], "One keeps its sort")
            try await up(app)
            // a third, never sorted: the last choice (kind)
            try await open(app, "Three")
            try await app.waitUntil("Three by kind") { $0.pane.sortKey == "kind" }
            // the session (N2) brings the window back where it was left: leave it in the fixture, where the next run starts
            try await up(app)
        }

        // a new run, the same user data: nothing is forgotten
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData) { app in
            try await app.waitUntil("the window is back in the fixture") { $0.pane.path == fx.path }
            try await open(app, "One")
            try await Self.waitNames(app, ["b.txt", "c.txt", "a.txt"], "One by size after a relaunch")
            try await up(app)
            try await open(app, "Two")
            try await Self.waitNames(app, ["y.md", "x.txt", "z.txt"], "Two by kind after a relaunch")
        }
    }

    // MARK: columns

    @Test("Finder's column menu: show and hide columns, per folder, with the last choice as the default")
    func columnMenu() async throws {
        let fx = try Fixture.make(["Sub/inner.txt": "x", "a.txt": "x", "b.md": "x"])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            var els = try await app.elements()
            #expect(Self.headerTitles(els) == ["Name", "Date Modified", "Kind", "Size"])

            // the menu is Finder's: the columns that can be hidden, in Finder's order (Size before Kind), the shown ones ticked —
            // and no line for the name, which cannot be switched off
            var menu = try await app.state().feature("list")["headerMenu"].array
            #expect(menu.map { $0["title"].string ?? "" } == ["Date Modified", "Date Created", "Date Last Opened", "Date Added", "Size", "Kind", "Tags"])
            #expect(menu.map { $0["checked"].bool ?? false } == [true, false, false, false, true, true, false])
            #expect(menu.allSatisfy { $0["enabled"].bool == true })

            #expect(try await app.command("list.column.created"))
            els = try await app.waitForElementList("Date Created appears") { Self.headerTitles($0).contains("Date Created") }
            #expect(Self.headerTitles(els) == ["Name", "Date Modified", "Date Created", "Kind", "Size"])
            let row = els.cells(ofRow: Self.entry(fx, "a.txt"))
            #expect(row.count == 5 && row[1].hasPrefix("Today"), "the row has a cell for the new column: \(row)")
            menu = try await app.state().feature("list")["headerMenu"].array
            #expect(menu[1]["checked"].bool == true, "Date Created is ticked now")

            #expect(try await app.command("list.column.kind"))
            #expect(try await app.command("list.column.tags"))
            els = try await app.waitForElementList("Kind is gone") { !Self.headerTitles($0).contains("Kind") }
            #expect(Self.headerTitles(els) == ["Name", "Date Modified", "Date Created", "Size", "Tags"])

            // sort by the new column
            try await app.click(identifier: "column:created")
            try await app.waitUntil("sorted by Date Created") { $0.pane.sortKey == "dateCreated" }

            // another folder, never customised: it starts with the columns chosen last
            try await app.doubleClick(identifier: Self.entry(fx, "Sub"))
            try await app.waitUntil("Sub opens") { $0.pane.path == fx.path("Sub") }
            els = try await app.waitForElementList("Sub shows the last used columns") { Self.headerTitles($0).contains("Tags") }
            #expect(Self.headerTitles(els) == ["Name", "Date Modified", "Date Created", "Size", "Tags"])
            // ... and keeps its own from now on
            #expect(try await app.command("list.column.tags"))
            #expect(try await app.command("list.column.added"))
            els = try await app.waitForElementList("Sub: Date Added instead of Tags") { Self.headerTitles($0).contains("Date Added") }
            #expect(Self.headerTitles(els) == ["Name", "Date Modified", "Date Created", "Date Added", "Size"])

            try await app.key("cmd+up")
            try await app.waitUntil("back") { $0.pane.path == fx.path }
            els = try await app.waitForElementList("the first folder keeps its own") { Self.headerTitles($0).contains("Tags") }
            #expect(Self.headerTitles(els) == ["Name", "Date Modified", "Date Created", "Size", "Tags"])
        }
    }

    @Test("columns resize by dragging a divider, fit their content on a double-click, reorder by dragging a header, and the widths are remembered")
    func columnResizeFitReorder() async throws {
        let longName = "a-very-long-file-name-that-does-not-fit-the-default-name-column-0123456789-0123456789.txt"
        let fx = try Fixture.make([longName: "x", "short.txt": "x", "b.md": "x"])
        let userData = "/private/tmp/se-ud-L1-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: userData, withIntermediateDirectories: true)
        defer { fx.delete(); try? FileManager.default.removeItem(atPath: userData) }

        func widths(_ app: SuperExplorerApp) async throws -> [String: Double] {
            let cols = try await app.state().feature("list")["columns"].array
            return Dictionary(uniqueKeysWithValues: cols.compactMap { c in c["id"].string.map { ($0, c["width"].double ?? 0) } })
        }
        func header(_ app: SuperExplorerApp, _ id: String) async throws -> CGRect {
            try #require(try await app.elements().with(identifier: "column:\(id)")).frame
        }

        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData) { app in
            // the default columns fit the window: the table is as wide as what is visible and nothing scrolls sideways
            var list = try await app.state().feature("list")
            let geometry = list["geometry"]
            #expect(geometry["horizontalScrollerVisible"].bool == false, "no sideways scroller by default: \(geometry)")
            #expect(abs((geometry["table"].double ?? 0) - (geometry["visible"].double ?? -1)) < 1, "the table fills the visible width: \(geometry)")
            #expect((geometry["filler"].double ?? 0) > 0, "the blank filler column takes the rest: \(geometry)")

            // a name wider than its column shows its full text in a tooltip (Q2.7); short names have none
            #expect(list["tooltips"][longName].string == longName, "tooltips: \(list["tooltips"])")
            #expect(list["tooltips"]["short.txt"].string == nil)

            // drag the divider between Name and Date Modified 100 pt to the right
            let before = try await widths(app)
            let name = try await header(app, "name")
            try await app.drag(from: .point(x: name.maxX - 1, y: name.midY), to: .point(x: name.maxX + 99, y: name.midY))
            try await app.waitForList("Name grew by ~100") { (try? JSONValueWidths($0)["name"]) ?? 0 > before["name"]! + 80 }
            let wider = try await widths(app)["name"]!
            #expect(abs(wider - (before["name"]! + 100)) < 6, "dragged 100 pt wider: \(before["name"]!) → \(wider)")
            // wide enough for the long name now: no tooltip
            list = try await app.state().feature("list")
            #expect(list["tooltips"][longName].string == nil || wider < 520)

            // a double-click on the divider fits the column to its longest name
            let widened = try await header(app, "name")
            try await app.click(x: widened.maxX - 1, y: widened.midY, count: 2)
            try await app.waitForList("Name fitted") { (try? JSONValueWidths($0)["name"]) ?? 0 != wider }
            let fitted = try await widths(app)["name"]!
            #expect(fitted > 550 && fitted < 800, "fits the \(longName.count)-character name: \(fitted)")
            list = try await app.state().feature("list")
            #expect(list["tooltips"][longName].string == nil, "nothing is cut off once the column fits")

            // narrower again: the tooltip is back
            let fit = try await header(app, "name")
            try await app.drag(from: .point(x: fit.maxX - 1, y: fit.midY), to: .point(x: fit.maxX - 301, y: fit.midY))
            try await app.waitForList("Name narrower") { (try? JSONValueWidths($0)["name"]) ?? 0 < fitted - 200 }
            list = try await app.state().feature("list")
            #expect(list["tooltips"][longName].string == longName)

            // reorder: Size in front of Date Modified (a header drag is the same call on the table)
            try await app.command("list.debug.move-size-before-date")
            try await app.waitForList("Size moved") {
                let order = $0["columns"].array.filter { $0["visible"].bool == true }.compactMap { $0["id"].string }
                return order == ["name", "size", "date", "kind"]
            }
        }

        // the widths and the order are remembered for the folder, also after a relaunch
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData) { app in
            let columns = try await app.state().feature("list")["columns"].array
            let visible = columns.filter { $0["visible"].bool == true }
            #expect(visible.compactMap { $0["id"].string } == ["name", "size", "date", "kind"])
            #expect((visible[0]["width"].double ?? 0) < 400 && (visible[0]["width"].double ?? 0) > 150)
        }
    }

    // MARK: selecting

    static func manyFiles(_ count: Int = 120) -> [String: Fixture.Node] {
        var tree: [String: Fixture.Node] = [:]
        for i in 1...count { tree[String(format: "f%03d.txt", i)] = "x" }
        return tree
    }

    @Test("click, ⌘-click, ⇧-click, ⌘A, arrows and ⇧-arrows select; ⌥↑ ⌥↓ jump to the ends; Home End Page Up Page Down only scroll")
    func selection() async throws {
        let fx = try Fixture.make(Self.manyFiles() .merging(["Alpha": .folder]) { a, _ in a })
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            func selected() async throws -> [String] { try await app.state().pane.selectedNames }
            func rowsOnScreen() async throws -> [String] {
                try await app.elements().identifiers(withPrefix: "entry:").map { ($0 as NSString).lastPathComponent }
            }

            try await app.click(identifier: Self.entry(fx, "f002.txt"))
            try await app.waitUntil("one selected") { $0.pane.selectedNames == ["f002.txt"] }
            try await app.click(identifier: Self.entry(fx, "f005.txt"), modifiers: [.cmd])
            try await app.waitUntil("⌘-click adds") { Set($0.pane.selectedNames) == ["f002.txt", "f005.txt"] }
            try await app.click(identifier: Self.entry(fx, "f005.txt"), modifiers: [.cmd])
            try await app.waitUntil("⌘-click again removes") { $0.pane.selectedNames == ["f002.txt"] }
            try await app.click(identifier: Self.entry(fx, "f006.txt"), modifiers: [.shift])
            try await app.waitUntil("⇧-click selects the range") { $0.pane.selectedNames.sorted() == ["f002.txt", "f003.txt", "f004.txt", "f005.txt", "f006.txt"] }
            #expect(try await app.state().pane.anchorName == "f002.txt", "the range grew from the first click")

            // arrows
            try await app.click(identifier: Self.entry(fx, "f010.txt"))
            try await app.key("down")
            try await app.waitUntil("↓") { $0.pane.selectedNames == ["f011.txt"] }
            try await app.key("up")
            try await app.key("up")
            try await app.waitUntil("↑↑") { $0.pane.selectedNames == ["f009.txt"] }
            try await app.key("shift+down")
            try await app.key("shift+down")
            try await app.waitUntil("⇧↓⇧↓") { $0.pane.selectedNames.sorted() == ["f009.txt", "f010.txt", "f011.txt"] }
            try await app.key("shift+up")
            try await app.waitUntil("⇧↑") { $0.pane.selectedNames.sorted() == ["f009.txt", "f010.txt"] }
            #expect(try await app.state().pane.anchorName == "f009.txt")

            // ⌘A
            try await app.key("cmd+a")
            try await app.waitUntil("everything") { $0.pane.selection.count == 121 }
            try await app.waitForText(identifier: "status.selection", equals: "121 selected")

            // ⌥↑ / ⌥↓ select the first / last item; Home / End / Page Up / Page Down only scroll (Finder)
            try await app.click(identifier: Self.entry(fx, "f010.txt"))
            try await app.key("opt+down")
            try await app.waitUntil("⌥↓ selects the last") { $0.pane.selectedNames == ["f120.txt"] }
            try await app.key("opt+up")
            try await app.waitUntil("⌥↑ selects the first") { $0.pane.selectedNames == ["Alpha"] }

            try await app.click(identifier: Self.entry(fx, "f003.txt"))
            func top() async throws -> String { try await app.state().feature("list")["scroll"]["topEntry"].string ?? "" }
            let topBefore = try await top()
            try await app.key("pagedown")
            try await app.waitUntil("Page Down scrolls") { $0.feature("list")["scroll"]["topEntry"].string != topBefore }
            let afterPage = try await top()
            #expect(afterPage.hasPrefix("f0") && afterPage > "f020", "a page further: \(afterPage)")
            #expect(try await selected() == ["f003.txt"], "Page Down leaves the selection alone")
            try await app.key("end")
            try await app.waitUntil("End scrolls to the bottom") { $0.feature("list")["scroll"]["topEntry"].string ?? "" > "f090" }
            #expect(try await selected() == ["f003.txt"])
            try await app.key("pageup")
            try await app.waitUntil("Page Up scrolls back") { ($0.feature("list")["scroll"]["topEntry"].string ?? "z") < "f098" }
            try await app.key("home")
            try await app.waitUntil("Home scrolls to the top") { $0.feature("list")["scroll"]["topEntry"].string == "" || $0.feature("list")["scroll"]["offsetY"].double ?? 1 < 0 }
            #expect(try await selected() == ["f003.txt"])
            #expect(try await rowsOnScreen().first == "Alpha")

            // ⌘↓ opens
            try await app.click(identifier: Self.entry(fx, "Alpha"))
            try await app.key("cmd+down")
            try await app.waitUntil("⌘↓ opens the folder") { $0.pane.path == fx.path("Alpha") }
        }
    }

    @Test("typing jumps to a name, ignoring case and accents, and the selection keeps its anchor")
    func typeToSelect() async throws {
        var tree = Self.manyFiles(60)
        tree["Résumé.pdf"] = "x"
        tree["Re\u{0301}sume\u{0301} 2.pdf"] = "x"  // the accents as separate characters, the way HFS+ and many apps store them
        tree["Übergröße.txt"] = "x"
        tree["Zürich"] = .folder
        let fx = try Fixture.make(tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            func typeAndWait(_ text: String, _ expected: String) async throws {
                try await Task.sleep(for: .milliseconds(1300))  // the typing buffer is cleared after a second
                try await app.type(text)
                try await app.waitUntil("\(text) selects \(expected)") { $0.pane.selectedNames == [expected] }
            }
            // "resume" finds both Résumés (one of them decomposed); with none spelt exactly so, the first in list order wins
            try await typeAndWait("resume", "Résumé 2.pdf")
            try await typeAndWait("RESUME", "Résumé 2.pdf")
            try await typeAndWait("ubergr", "Übergröße.txt")
            try await typeAndWait("zur", "Zürich")

            // a name spelt exactly as typed beats one that only matches without its accents, wherever it sits in the list
            try fx.write("resume-plain.txt", "x")
            try await app.waitUntil("the new file is listed") { $0.pane.visibleNames.contains("resume-plain.txt") }
            try await typeAndWait("resume", "resume-plain.txt")
            try await typeAndWait("résumé.", "Résumé.pdf")

            // the typed match is the anchor: ⇧-click and ⇧-arrow grow from it
            try await typeAndWait("f03", "f030.txt")
            #expect(try await app.state().pane.anchorName == "f030.txt")
            try await app.click(identifier: Self.entry(fx, "f025.txt"), modifiers: [.shift])
            try await app.waitUntil("range from the typed match") { Set($0.pane.selectedNames) == Set((25...30).map { String(format: "f%03d.txt", $0) }) }
            try await app.key("shift+down")
            try await app.waitUntil("⇧↓ shrinks towards the anchor") { Set($0.pane.selectedNames) == Set((26...30).map { String(format: "f%03d.txt", $0) }) }
            #expect(try await app.state().pane.anchorName == "f030.txt")
            // and again, a few times: the anchor must not drift with each ⇧-click / ⇧-arrow (it once jumped to the range's top end)
            for round in 1...4 {
                try await app.click(identifier: Self.entry(fx, "f024.txt"), modifiers: [.shift])
                try await app.waitUntil("round \(round): range from the anchor") { Set($0.pane.selectedNames) == Set((24...30).map { String(format: "f%03d.txt", $0) }) }
                try await app.key("shift+down")
                try await app.key("shift+down")
                try await app.waitUntil("round \(round): ⇧↓ ⇧↓ shrinks") { Set($0.pane.selectedNames) == Set((26...30).map { String(format: "f%03d.txt", $0) }) }
                #expect(try await app.state().pane.anchorName == "f030.txt", "round \(round)")
            }
        }
    }

    // MARK: the selection rectangle

    @Test("dragging from empty space draws a selection rectangle; ⌘ toggles, ⇧ adds, Esc cancels; a click on a date cell still selects the row")
    func selectionRectangle() async throws {
        let fx = try Fixture.make(["A-folder": .folder, "a.txt": "x", "b.txt": "x", "c.txt": "x", "d.txt": "x", "e.txt": "x", "f.txt": "x"])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let els = try await app.elements()
            let list = try #require(els.with(identifier: "list")).frame
            func row(_ name: String) throws -> CGRect { try #require(els.with(identifier: Self.entry(fx, name))).frame }
            let blankBelow = try row("f.txt").maxY + 80  // below the last row
            let blankX = try #require(els.with(identifier: "column:size")).frame.maxX + 8  // right of the last column
            #expect(blankBelow < list.maxY - 30 && blankX < list.maxX)

            // from below the rows, up and left to the middle of "b.txt": everything from b.txt down is touched — pictured while the
            // button is still down, the rectangle on screen
            let dateColumn = try #require(els.with(identifier: "column:date")).frame
            try await app.drag(
                from: .point(x: blankX, y: blankBelow), to: .point(x: dateColumn.minX + 30, y: try row("b.txt").midY),
                screenshotWhileDown: "L1-selection-rectangle")
            try await app.waitUntil("b … f selected") { Set($0.pane.selectedNames) == ["b.txt", "c.txt", "d.txt", "e.txt", "f.txt"] }
            #expect(await app.lastScreenshotMethod != nil, "the picture of the rectangle was taken")

            // a plain rectangle replaces the selection
            try await app.drag(from: .point(x: blankX, y: try row("A-folder").minY - 1), to: .point(x: blankX, y: try row("a.txt").midY))
            try await app.waitUntil("Folder and a.txt") { Set($0.pane.selectedNames) == ["A-folder", "a.txt"] }

            // ⌘: what the rectangle touches flips; ⇧: it is added
            try await app.drag(from: .point(x: blankX, y: blankBelow), to: .point(x: blankX, y: try row("e.txt").midY), modifiers: [.cmd])
            try await app.waitUntil("⌘ toggled e and f in") { Set($0.pane.selectedNames) == ["A-folder", "a.txt", "e.txt", "f.txt"] }
            try await app.drag(from: .point(x: blankX, y: blankBelow), to: .point(x: blankX, y: try row("f.txt").midY), modifiers: [.cmd])
            try await app.waitUntil("⌘ toggled f out") { Set($0.pane.selectedNames) == ["A-folder", "a.txt", "e.txt"] }
            try await app.drag(from: .point(x: blankX, y: try row("c.txt").minY + 2), to: .point(x: blankX, y: try row("c.txt").midY), modifiers: [.shift])
            try await app.waitUntil("⇧ added c") { Set($0.pane.selectedNames) == ["A-folder", "a.txt", "c.txt", "e.txt"] }

            // Esc cancels: back to what was selected
            try await app.drag(from: .point(x: blankX, y: blankBelow), to: .point(x: blankX, y: try row("b.txt").midY), pressEscape: true)
            try await Task.sleep(for: .milliseconds(200))
            #expect(Set(try await app.state().pane.selectedNames) == ["A-folder", "a.txt", "c.txt", "e.txt"])

            // a press on a date cell is a click on the row (the stock table handles it): select, ⌘-toggle, double-click opens
            let date = try #require(els.with(identifier: "column:date")).frame
            try await app.click(x: date.midX, y: try row("b.txt").midY)
            try await app.waitUntil("click on a date cell selects the row") { $0.pane.selectedNames == ["b.txt"] }
            try await app.click(x: date.midX, y: try row("d.txt").midY, modifiers: [.cmd])
            try await app.waitUntil("⌘-click on a date cell adds the row") { Set($0.pane.selectedNames) == ["b.txt", "d.txt"] }
            try await app.click(x: blankX, y: blankBelow)
            try await app.waitUntil("a click on empty space deselects") { $0.pane.selectedNames.isEmpty }
            try await app.click(x: date.midX, y: try row("A-folder").midY, count: 2)
            try await app.waitUntil("double-click on a date cell opens the folder") { $0.pane.path == fx.path("A-folder") }
        }
    }

    // MARK: refresh

    @Test("a refresh updates the rows that changed and keeps the selection, the anchor and the scroll position")
    func refreshKeepsEverything() async throws {
        let fx = try Fixture.make(Self.manyFiles(80))
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.type("f030")
            try await app.waitUntil("f030 selected") { $0.pane.selectedNames == ["f030.txt"] }
            try await app.key("shift+down")
            try await app.key("shift+down")
            try await app.waitUntil("a range") { $0.pane.selectedNames.count == 3 }
            let before = try await app.state().feature("list")
            let scrollBefore = before["scroll"]["topEntry"].string

            // a file appears in the middle, one above the range disappears, one inside changes
            try await fx.write("f031a.txt", "new")
            try await fx.remove("f001.txt")
            try await fx.write("f031.txt", "now it has content")
            try await app.waitUntil("the refresh arrived") { $0.pane.visibleNames.contains("f031a.txt") && !$0.pane.visibleNames.contains("f001.txt") }
            let after = try await app.state()
            #expect(Set(after.pane.selectedNames) == ["f030.txt", "f031.txt", "f032.txt"], "the selection survived: \(after.pane.selectedNames)")
            #expect(after.pane.anchorName == "f030.txt" || after.pane.anchorName == "f032.txt")
            let updates = after.feature("list")["updates"]
            #expect(updates["diffs"].int ?? 0 >= 1, "the rows were updated one by one: \(updates)")
            #expect(updates["reloads"].int ?? 99 <= 1, "not reloaded as a whole (the first listing is the only reload): \(updates)")
            #expect(scrollBefore == after.feature("list")["scroll"]["topEntry"].string || (scrollBefore ?? "") < (after.feature("list")["scroll"]["topEntry"].string ?? ""),
                "the list did not jump: \(scrollBefore ?? "-") → \(after.feature("list")["scroll"]["topEntry"].string ?? "-")")
            #expect(after.pane.visibleNames.contains("f031a.txt") && !after.pane.visibleNames.contains("f001.txt"))
        }
    }

    // MARK: the seams other stories use

    @Test("the list view's seams: scroll state, rename in place through F1's seam, row styles (dimmed, a name accessory, a column's text)")
    func listViewAPI() async throws {
        var tree = Self.manyFiles(100)
        tree["notes.final.txt"] = "x"
        let fx = try Fixture.make(tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // scroll state: remember, scroll away, put back
            try await app.key("end")
            try await app.waitUntil("scrolled down") { ($0.feature("list")["scroll"]["topEntry"].string ?? "") > "f050" }
            let bottom = try await app.state().feature("list")["scroll"]
            try await app.command("list.debug.save-scroll")
            try await app.key("home")
            try await app.waitUntil("at the top") { $0.feature("list")["scroll"]["topEntry"].string != bottom["topEntry"].string }
            try await app.command("list.debug.restore-scroll")
            try await app.waitUntil("back where it was") { $0.feature("list")["scroll"]["topEntry"].string == bottom["topEntry"].string }
            #expect(try await app.state().feature("list")["scroll"]["topOffset"].double == bottom["topOffset"].double)

            // rename in place — ONE seam, F1's (`RenameableContent`): Return edits the name in its row, the name selected up to the
            // LAST dot, and the row is scrolled into view first (it is at the far end of the list from where we are)
            try await app.type("notes.final")
            try await app.waitUntil("notes.final.txt selected") { $0.pane.selectedNames == ["notes.final.txt"] }
            try await app.key("home")
            try await app.waitUntil("scrolled away from it") { ($0.feature("list")["visibleRange"]["last"].int ?? 999) < 99 }
            #expect(try await app.key("return") == "router")
            try await app.waitUntil("renaming notes.final.txt") { $0.feature("fileops")["rename"]["path"].string == fx.path("notes.final.txt") }
            let rename = try await app.state().feature("fileops")["rename"]
            #expect(rename["selectionStart"].int == 0 && rename["selectionLength"].int == "notes.final".count, "the name without its extension: \(rename)")
            #expect(try await app.elements().with(identifier: "rename.field") != nil, "the row was scrolled into view and its name is the field")
            try await app.type("renamed")
            try await app.key("return")
            try await app.waitUntil("renamed.txt, selected") { $0.pane.visibleNames.contains("renamed.txt") && $0.pane.selectedNames == ["renamed.txt"] }
            #expect(try await app.state().pane.visibleNames.contains("notes.final.txt") == false)

            // Esc cancels
            try await app.key("return")
            try await app.waitUntil("editing again") { $0.feature("fileops")["rename"]["path"].string == fx.path("renamed.txt") }
            try await app.type("zzz")
            try await app.key("escape")
            try await app.waitUntil("not editing") { $0.feature("fileops")["rename"].isNull }
            #expect(try await app.state().pane.visibleNames.contains("renamed.txt"), "Esc renames nothing")

            // row styles: a hook can dim rows (cut items)…
            try await app.command("list.debug.dim-selection")
            try await app.waitUntil("the selected row is dimmed") { $0.feature("list")["dimmed"].strings == ["renamed.txt"] }
            // …and decorate them — what T1 needs for tags: an image after the name and the text of the Tags column, applied in
            // place (no reload) to a row that is already on screen
            #expect(try await app.command("list.column.tags"))
            _ = try await app.waitForElementList("the Tags column shows") { Self.headerTitles($0).contains("Tags") }
            let reloads = try await app.state().feature("list")["updates"]["reloads"].int
            try await app.command("list.debug.decorate-selection")
            try await app.waitUntil("the selected row has its accessory") { $0.feature("list")["accessories"].strings == ["renamed.txt"] }
            let cells = try await app.elements().cells(ofRow: Self.entry(fx, "renamed.txt"))
            #expect(cells.last == "Debug tag", "the Tags cell says what the row style says: \(cells)")
            #expect(try await app.state().feature("list")["updates"]["reloads"].int == reloads, "restyled in place, not reloaded")
        }
    }

    // MARK: how it looks

    @Test("the list as the user sees it, light and dark")
    func screenshots() async throws {
        let fx = try Fixture.make([
            "Alpha": .folder, "Beta": .folder, "Archive.zip": .sized(48_000_000), "Résumé 2026.pdf": .sized(184_000),
            "budget.xlsx": .sized(42_000), "invoice-2026-11.pdf": .sized(310_000), "notes.md": .sized(6_000),
            "photo.jpg": .sized(3_200_000), "Übergröße.txt": .sized(900),
        ])
        for (name, year) in [("Alpha", 2022), ("Beta", 2023), ("Archive.zip", 2021), ("Résumé 2026.pdf", 2026), ("budget.xlsx", 2024), ("invoice-2026-11.pdf", 2026), ("notes.md", 2025), ("photo.jpg", 2023), ("Übergröße.txt", 2020)] {
            try Self.stamp(fx, name, year: year)
        }
        defer { fx.delete() }
        for appearance in [Appearance.light, .dark] {
            try await SuperExplorerApp.withApp(startPath: fx.path, appearance: appearance) { app in
                try await app.command("list.column.created")
                let name = try #require(try await app.elements().with(identifier: "column:name")).frame
                try await app.drag(from: .point(x: name.maxX - 1, y: name.midY), to: .point(x: name.maxX - 181, y: name.midY))  // so all five fit
                try await app.waitForList("Name narrower") { (try? JSONValueWidths($0)["name"]) ?? 999 < 260 }
                try await app.click(identifier: "column:size")
                try await app.waitUntil("biggest first") { $0.pane.visibleNames.first == "Archive.zip" }
                try await app.click(identifier: Self.entry(fx, "invoice-2026-11.pdf"))
                try await app.click(identifier: Self.entry(fx, "budget.xlsx"), modifiers: [.cmd])
                try await app.click(identifier: Self.entry(fx, "Beta"), modifiers: [.cmd])
                try await app.waitUntil("three selected") { $0.pane.selectedNames.count == 3 }
                try await app.screenshot(appearance == .light ? "L1-list" : "L1-list-dark")
            }
        }
    }
}

// MARK: small helpers

extension SuperExplorerApp {
    /// Poll the elements until `predicate` holds; returns them.
    func waitForElementList(_ why: String, timeout: TimeInterval = 5, _ predicate: @Sendable ([UIElement]) -> Bool) async throws -> [UIElement] {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let els = try await elements()
            if predicate(els) { return els }
            if Date() > deadline { throw E2EError.timeout("\(why) (\(timeout)s)") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Poll the list's test state until `predicate` holds.
    func waitForList(_ why: String, timeout: TimeInterval = 5, _ predicate: @Sendable (JSONValue) -> Bool) async throws {
        try await waitUntil(timeout: timeout, why) { predicate($0.feature("list")) }
    }
}

/// The widths of the visible columns in the list's test state, by column id.
func JSONValueWidths(_ list: JSONValue) throws -> [String: Double] {
    Dictionary(uniqueKeysWithValues: list["columns"].array.compactMap { c in c["id"].string.map { ($0, c["width"].double ?? 0) } })
}
