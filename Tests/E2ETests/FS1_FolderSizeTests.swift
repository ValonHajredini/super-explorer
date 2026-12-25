import AppKit
import E2EKit
import Foundation
import Testing

/// FS1 — Folder sizes. Every test launches the real `dist/Super Explorer.app` on a fixture and drives it with real mouse and key events.
/// What the app says is read two ways: through the accessibility tree (the status bar, the disk card, the list's Size cells — what a
/// screen reader hears) and through the `folder-size` test state (the walks that run, the watcher, the card's words and bar).
///
/// The fixture's sizes are exact: 500,000 bytes in Documents (two files, one in a sub-folder), 2 MB in Photos, a 3.2 GB sparse file in
/// Movies (it takes no disk), nothing in Empty. Sizes are logical bytes — what the list shows for a file.
@Suite("FS1 · Folder sizes", .serialized)
struct FS1_FolderSizeTests {
    // MARK: fixtures and helpers

    static let tree: [String: Fixture.Node] = [
        "Documents/a.bin": .sized(300_000), "Documents/sub/b.bin": .sized(200_000), "Photos/p1.bin": .sized(2_000_000), "Empty": .folder,
        "Movies/m.mov": "x", "notes.txt": "hello",
    ]

    /// 4 items on disk: three measured folders of known size and one 3.2 GB sparse file (`truncate`: no disk is used).
    static func makeFixture(extra: [String: Fixture.Node] = [:]) throws -> Fixture {
        var all = tree
        for (key, node) in extra { all[key] = node }
        let fx = try Fixture.make(all)
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: fx.path("Movies/m.mov")))
        try handle.truncate(atOffset: 3_200_000_000)
        try handle.close()
        return fx
    }

    static func row(_ fx: Fixture, _ name: String) -> String { "entry:\(fx.path(name))" }

    static func state(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("folder-size") }
    static func statusBar(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("status-bar") }

    /// "3.2 GB" as the region draws it ("3,2 GB" on a Mac set to a comma region).
    static func matches(_ text: String?, _ number: String, _ unit: String) -> Bool {
        text?.range(of: "^\(number.replacingOccurrences(of: ".", with: "[.,]")) \(unit)$", options: .regularExpression) != nil
    }

    /// What the status bar draws for the selection's size, without its brackets ("3.2 GB"); nil when it draws none.
    static func barSize(_ state: AppState) -> String? {
        guard let text = state.feature("status-bar")["selection"]["text"].string, text.count > 2, text.hasPrefix("(") else { return nil }
        return String(text.dropFirst().dropLast())
    }

    static func select(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String) async throws {
        try await app.click(identifier: row(fx, name))
        try await app.waitUntil("\(name) selected") { $0.pane.selectedNames == [name] }
    }

    /// The Size cell of a row, as the list draws it (Name, Date Modified, Kind, Size).
    static func sizeCell(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String) async throws -> String? {
        let cells = try await app.elements().cells(ofRow: row(fx, name))
        return cells.count >= 4 ? cells[3] : nil
    }

    static func waitCell(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String, timeout: TimeInterval = 15, _ ok: (String) -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        var last: String?
        while true {
            last = try await sizeCell(app, fx, name)
            if let last, ok(last) { return }
            if Date() > deadline { throw E2EError.timeout("the Size cell of \(name) (it says \(last ?? "nothing"))") }
            try await Task.sleep(for: .milliseconds(80))
        }
    }

    /// Wait for the disk card to say `size` for the folder it follows.
    static func waitCard(_ app: SuperExplorerApp, _ why: String, timeout: TimeInterval = 15, _ ok: @Sendable @escaping (JSONValue) -> Bool) async throws {
        try await app.waitUntil(timeout: timeout, why) { ok($0.feature("folder-size")["diskCard"]) }
    }

    static func shot(_ app: SuperExplorerApp, _ name: String) async throws {
        for attempt in 1...3 {
            try await app.screenshot(name)
            if await app.lastScreenshotMethod == .compositor || Display.flatScreenshotsAllowed { return }
            if attempt < 3 { try await Task.sleep(for: .milliseconds(500)) }
        }
        Issue.record("\(name): the compositor could not capture the window (\(await app.lastScreenshotNote ?? "no reason given")); the file is the flat fallback")
    }

    static func header(_ app: SuperExplorerApp, _ id: String) async throws { try await app.click(identifier: "column:\(id)") }

    /// The preview pane's rows as the pane reports them (label → text); "Size" is the row FS1 fills for a folder.
    static func previewRows(_ state: AppState) -> [String: String] {
        Dictionary(state.feature("preview")["rows"].array.map { ($0["label"].string ?? "", $0["value"].string ?? "") }, uniquingKeysWith: { a, _ in a })
    }

    // MARK: the status bar

    @Test("a selected folder's size is measured in the background and counted in the status bar")
    func statusBarCountsAFolder() async throws {
        let fx = try Self.makeFixture()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.select(app, fx, "Movies")
            // "1 selected (3.2 GB)": the folder was asked for by the bar and measured without anybody pressing anything
            try await app.waitUntil("the bar counts the folder") { Self.matches(Self.barSize($0), "3.2", "GB") }
            let bar = try await Self.statusBar(app)
            #expect(bar["selection"]["text"].string?.hasPrefix("(") == true, "the size is in brackets: \(bar["selection"])")
            try await app.waitForText(identifier: "status.selection", equals: "1 selected")

            // two folders: the sum of both, once both are measured (500 KB + 2 MB)
            try await app.click(identifier: Self.row(fx, "Documents"))
            try await app.click(identifier: Self.row(fx, "Photos"), modifiers: [.cmd])
            try await app.waitUntil("the sum of two folders") { Self.matches(Self.barSize($0), "2.5", "MB") }
            // a file and a folder add up
            try await app.click(identifier: Self.row(fx, "notes.txt"), modifiers: [.cmd])
            try await app.waitUntil("a file joins the folders") { $0.pane.selection.count == 3 }
            try await app.waitUntil("2.5 MB still") { Self.matches(Self.barSize($0), "2.5", "MB") }
            // nothing here ever shows a dash for a folder that has been measured
            #expect(try await Self.statusBar(app)["selection"]["text"].string != "(—)")
        }
    }

    // MARK: the disk card

    @Test("the disk card names the selected folder, its size and the light slice of the bar; with nothing selected it is this folder")
    func diskCard() async throws {
        let fx = try Self.makeFixture()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // nothing selected: "This folder · <the fixture> · 3.2 GB"
            try await Self.waitCard(app, "the card names this folder") {
                $0["kicker"].string == "This folder" && $0["name"].string == fx.name && Self.matches($0["size"].string, "3.2", "GB")
            }
            let this = try await Self.state(app)["diskCard"]
            #expect(this["legend"].string == "Light blue in the bar = \(fx.name)")

            // a selected folder: the card follows it
            try await Self.select(app, fx, "Movies")
            try await Self.waitCard(app, "the card names the selected folder") {
                $0["kicker"].string == "Selected folder" && $0["name"].string == "Movies" && Self.matches($0["size"].string, "3.2", "GB")
            }
            let card = try await Self.state(app)["diskCard"]
            #expect(card["legend"].string == "Light blue in the bar = Movies")
            // the slice is drawn: never thinner than the visible minimum (1.2 % of the bar)
            #expect((card["slicePercent"].double ?? 0) >= 1.2, "a slice is drawn for 3.2 GB: \(card)")
            #expect(card["tooSmall"].bool == false)
            // what the screen shows is what the state says
            let elements = try await app.elements()
            #expect(elements.with(identifier: "folder-size.card.kicker")?.text == "Selected folder")
            #expect(elements.with(identifier: "folder-size.card.name")?.text == "Movies")
            #expect(Self.matches(elements.with(identifier: "folder-size.card.size")?.text, "3.2", "GB"))
            #expect(elements.with(identifier: "folder-size.card.legend")?.text == "Light blue in the bar = Movies")
            #expect(elements.with(identifier: "sidebar.disk-card.caption") != nil, "SB1's own caption is still there")

            // a folder far too small for the bar
            try await Self.select(app, fx, "Empty")
            try await Self.waitCard(app, "the card says it is too small") { $0["name"].string == "Empty" && $0["legend"].string == "Too small to show in the bar" }
            #expect(try await Self.state(app)["diskCard"]["tooSmall"].bool == true)
            #expect(try await app.element(identifier: "folder-size.card.size")?.text == "Zero bytes")

            // a bigger folder than the last: the size follows the selection, with no pause the user could see
            try await Self.select(app, fx, "Photos")
            try await Self.waitCard(app, "Photos") { $0["name"].string == "Photos" && Self.matches($0["size"].string, "2", "MB") }
        }
    }

    // MARK: the preview pane

    @Test("the preview pane's Size row of a folder says Calculating…, then its size, and follows the folder; a file has no such row")
    func previewRow() async throws {
        let fx = try Self.makeFixture()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // nothing selected: the pane describes the folder you are in — measured without anybody pressing anything
            try await app.waitUntil("the pane shows this folder") { $0.feature("preview")["target"].string == "folder" }
            try await app.waitUntil(timeout: 15, "this folder's size") { Self.matches(Self.previewRows($0)["Size"], "3.2", "GB") }

            // a folder that is not measured yet says so — never the two hyphens of a folder nobody measures
            _ = try await app.command("folder-size.test.hold-walks")
            try await Self.select(app, fx, "Photos")
            try await app.waitUntil("Calculating…") { Self.previewRows($0)["Size"] == "Calculating…" }
            try await app.waitForText(identifier: "preview.row:Size", equals: "Calculating…")
            _ = try await app.command("folder-size.test.release-walks")
            try await app.waitUntil(timeout: 15, "Photos' size") { Self.matches(Self.previewRows($0)["Size"], "2", "MB") }
            // what is on screen is what the state says, in the place the pane's own "--" was (after Where)
            let shown = try await app.elements().text(identifier: "preview.row:Size")
            #expect(Self.matches(shown, "2", "MB"), "\(shown ?? "nothing")")
            #expect(try await app.state().feature("preview")["rows"].array.map { $0["label"].string ?? "" } == ["Created", "Modified", "Where", "Size"])

            // it follows the folder: 1.5 MB arrive inside it
            try await app.waitUntil(timeout: 10, "the folder is being watched") { $0.feature("folder-size")["watch"]["live"].strings.contains(fx.path) }
            try fx.create("Photos/more/new.bin", .sized(1_500_000))
            try await app.waitUntil(timeout: 20, "3.5 MB") { Self.matches(Self.previewRows($0)["Size"], "3.5", "MB") }
            let after = try await app.elements().text(identifier: "preview.row:Size")
            #expect(Self.matches(after, "3.5", "MB"), "the row on screen followed: \(after ?? "nothing")")

            // an empty folder weighs nothing; a file has no Size row (its size is in the line under its name)
            try await Self.select(app, fx, "Empty")
            try await app.waitUntil(timeout: 15, "Zero bytes") { Self.previewRows($0)["Size"] == "Zero bytes" }
            try await Self.select(app, fx, "notes.txt")
            try await app.waitUntil("the file's card") { $0.feature("preview")["title"].string == "notes.txt" }
            #expect(Self.previewRows(try await app.state())["Size"] == nil)
        }
    }

    // MARK: Show Folder Sizes

    @Test("View ▸ Show Folder Sizes (⌥⌘S) fills the Size column of folders, is off by default and is remembered")
    func showFolderSizes() async throws {
        let fx = try Self.makeFixture()
        let userData = try Fixture.make([:], prefix: "se-ud")
        defer { fx.delete(); userData.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            // off by default: a folder says "--", the menu line is there and not ticked, and nothing is walked for the list
            #expect(try await Self.state(app)["showInList"].bool == false)
            let off = try await app.menu(["View", "Show Folder Sizes"], perform: false)
            #expect(off.found && off.enabled && !off.checked, "the View menu has an unticked Show Folder Sizes")
            #expect(try await app.state().menu("View")?.item("Show Folder Sizes")?.key == "opt+cmd+s")
            #expect(try await Self.sizeCell(app, fx, "Documents") == "--")

            // ⌥⌘S: the cells fill in, and the menu line is ticked
            try await app.key("cmd+opt+s")
            try await Self.waitCell(app, fx, "Documents") { $0 == "500 KB" }
            try await Self.waitCell(app, fx, "Photos") { Self.matches($0, "2", "MB") }
            try await Self.waitCell(app, fx, "Movies") { Self.matches($0, "3.2", "GB") }
            try await Self.waitCell(app, fx, "Empty") { $0 == "Zero bytes" }
            #expect(try await Self.sizeCell(app, fx, "notes.txt") == "5 bytes", "a file keeps its own size")
            let on = try await app.menu(["View", "Show Folder Sizes"], perform: false)
            #expect(on.checked)
            #expect(try await Self.state(app)["showInList"].bool == true)
        }

        // a new launch with the same settings: still on, and the column is filled again without touching anything
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            #expect(try await Self.state(app)["showInList"].bool == true, "remembered")
            try await Self.waitCell(app, fx, "Documents") { $0 == "500 KB" }
            // the menu command turns it off again, and the cells go back to "--"
            _ = try await app.menu(["View", "Show Folder Sizes"])
            try await Self.waitCell(app, fx, "Documents") { $0 == "--" }
            #expect(try await Self.state(app)["showInList"].bool == false)
        }
    }

    @Test("sorting by Size uses the real sizes of folders; a folder not measured yet is last in both directions")
    func sortBySize() async throws {
        let fx = try Self.makeFixture()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            #expect(try await app.command("folder-size.test.hold-walks"))
            try await app.key("cmd+opt+s")
            try await app.waitUntil("sizes are on") { $0.feature("folder-size")["showInList"].bool == true }
            // nothing is measured (the walks are held): the file first, the folders — all unmeasured — after it, by name
            try await Self.header(app, "size")
            try await app.waitUntil("sorted by size, biggest first") { $0.pane.sortKey == "size" && !$0.pane.sortAscending }
            try await app.waitUntil("the file is first, the unmeasured folders last") {
                $0.pane.visibleNames == ["notes.txt", "Documents", "Empty", "Movies", "Photos"]
            }
            try await Self.header(app, "size")
            try await app.waitUntil("sorted by size, smallest first") { $0.pane.sortKey == "size" && $0.pane.sortAscending }
            try await app.waitUntil("unmeasured folders are last in this direction too") {
                $0.pane.visibleNames == ["notes.txt", "Documents", "Empty", "Movies", "Photos"]
            }

            // the walks run: the list re-sorts by what they found
            #expect(try await app.command("folder-size.test.release-walks"))
            try await app.waitUntil(timeout: 20, "smallest first, by the real sizes") {
                $0.pane.visibleNames == ["Empty", "notes.txt", "Documents", "Photos", "Movies"]
            }
            try await Self.header(app, "size")
            try await app.waitUntil("biggest first, by the real sizes") {
                $0.pane.sortKey == "size" && !$0.pane.sortAscending && $0.pane.visibleNames == ["Movies", "Photos", "Documents", "notes.txt", "Empty"]
            }
            // sizes off again: the folders go back to what the listing says (no size: first when ascending)
            try await app.key("cmd+opt+s")
            try await app.waitUntil("sizes are off") { $0.feature("folder-size")["showInList"].bool == false }
            try await Self.header(app, "size")  // ascending
            try await app.waitUntil("folders without a size first again") {
                $0.pane.sortAscending && Array($0.pane.visibleNames.prefix(4)).sorted() == ["Documents", "Empty", "Movies", "Photos"]
            }
        }
    }

    // MARK: walks: how many, which, and cancelled

    @Test("at most 3 walks run, visible rows first; a walk for a row that scrolled away is cancelled")
    func walksAreScheduled() async throws {
        var extra: [String: Fixture.Node] = [:]
        for i in 0..<80 { extra[String(format: "dir%03d/f.bin", i)] = .sized(1_000 + i) }
        let fx = try Self.makeFixture(extra: extra)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // the folder the card names is measured at launch: let that walk end before the others are held
            try await Self.waitCard(app, "the folder itself is measured") { $0["size"].string != nil && $0["calculating"].bool == false }
            #expect(try await app.command("folder-size.test.hold-walks"))
            try await app.key("cmd+opt+s")
            try await app.waitUntil("sizes are on") { $0.feature("folder-size")["showInList"].bool == true }

            // held walks all count as started: at most 3, and they are the first folders on screen (the folder the card names was
            // measured the moment the app started, before the hold)
            try await app.waitUntil(timeout: 10, "three walks are running") { $0.feature("folder-size")["running"].strings.count == 3 }
            var folderState = try await Self.state(app)
            let visible = Set(folderState["visibleFolders"].strings)
            #expect(visible.contains("dir000") && !visible.contains("dir079"), "the top of the list is on screen: \(visible.count) folders")
            let running = folderState["running"].strings
            #expect(running == ["dir000", "dir001", "dir002"].map(fx.path), "the first rows on screen are walked first: \(running)")
            #expect(running.allSatisfy { visible.contains(($0 as NSString).lastPathComponent) })
            #expect(folderState["walks"]["peak"].int == 3)
            // the rows say so while they wait
            let waiting = try await Self.sizeCell(app, fx, "dir000")
            #expect(waiting == "Calculating…", "a folder whose walk has not finished says so: \(waiting ?? "nothing")")

            // scroll to the bottom: the walks for the rows that left are cancelled, the ones for the rows that arrived start
            let cancelledBefore = folderState["walks"]["cancelled"].int ?? 0
            // (a click gives the list the keyboard; a ⌘-click takes the selection away again: a selected folder is wanted wherever it is)
            try await app.click(identifier: Self.row(fx, "dir005"))
            try await app.click(identifier: Self.row(fx, "dir005"), modifiers: [.cmd])
            try await app.waitUntil("nothing selected") { $0.pane.selection.isEmpty }
            try await app.key("end")
            try await app.waitUntil(timeout: 10, "the bottom rows are being walked") {
                let now = $0.feature("folder-size")
                let seen = Set(now["visibleFolders"].strings)
                let active = now["running"].strings.map { ($0 as NSString).lastPathComponent }
                return seen.contains("dir079") && !seen.contains("dir000") && !active.isEmpty && active.allSatisfy { seen.contains($0) }
            }
            folderState = try await Self.state(app)
            #expect((folderState["walks"]["cancelled"].int ?? 0) > cancelledBefore, "walks for the rows that scrolled away were cancelled: \(folderState["walks"])")
            // …and they really stopped: the three that waited for rows 0–2 ended early, and no more than three walks wait at the gate
            try await app.waitUntil(timeout: 5, "the cancelled walks ended") { ($0.feature("folder-size")["walks"]["stopped"].int ?? 0) >= 3 }
            let atGate = try await Self.state(app)["walks"]
            #expect((atGate["waitingAtGate"].int ?? 99) <= 3, "a cancelled walk does not go on waiting: \(atGate)")
            #expect(folderState["walks"]["peak"].int == 3, "never more than three at once")
            #expect(folderState["running"].strings.count <= 3)

            // release: what is on screen is measured
            #expect(try await app.command("folder-size.test.release-walks"))
            try await Self.waitCell(app, fx, "dir079") { $0 == "1,079 bytes" || $0 == "1 KB" || $0.hasSuffix("KB") || $0.hasSuffix("bytes") }
            #expect(try await Self.state(app)["walks"]["peak"].int == 3)
        }
    }

    // MARK: live

    @Test("a file added inside a measured folder updates its size on its own, without measuring everything again")
    func liveUpdate() async throws {
        let fx = try Self.makeFixture()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.key("cmd+opt+s")
            try await Self.waitCell(app, fx, "Documents") { $0 == "500 KB" }
            try await Self.waitCell(app, fx, "Photos") { Self.matches($0, "2", "MB") }
            try await Self.select(app, fx, "Documents")
            try await Self.waitCard(app, "the card says 500 KB") { $0["name"].string == "Documents" && $0["size"].string == "500 KB" }
            try await app.waitForText(identifier: "status.selection", equals: "1 selected")

            // a stream that has only just been created is blind for a moment (a user never writes that fast)
            try await app.waitUntil(timeout: 10, "the folder is being watched") { $0.feature("folder-size")["watch"]["live"].strings.contains(fx.path) }
            let before = try await Self.state(app)["walks"]
            let photosBefore = try await Self.state(app)["cells"]["Photos"].string

            // 1.5 MB arrive in a sub-folder of Documents
            try fx.create("Documents/sub/new.bin", .sized(1_500_000))

            // everywhere it is shown: the list's cell, the card, the status bar
            try await Self.waitCell(app, fx, "Documents", timeout: 20) { Self.matches($0, "2", "MB") }
            try await Self.waitCard(app, "the card says 2 MB", timeout: 20) { $0["name"].string == "Documents" && Self.matches($0["size"].string, "2", "MB") }
            try await app.waitUntil(timeout: 20, "the bar counts 2 MB") { Self.matches(Self.barSize($0), "2", "MB") }
            let card = try await Self.state(app)["diskCard"]
            // (2 MB is far too small for the bar of a whole disk: the legend says so instead of naming a slice)
            #expect(card["size"].string?.contains("MB") == true && card["legend"].string == "Too small to show in the bar", "\(card)")

            // only Documents (and the folders above it) were measured again — not Photos, Movies or Empty
            let after = try await Self.state(app)["walks"]
            let again = (after["finished"].int ?? 0) - (before["finished"].int ?? 0)
            #expect(again >= 1 && again <= 3, "Documents (and the folder above it) were measured again, nothing else: \(again) walks")
            #expect(try await Self.state(app)["cells"]["Photos"].string == photosBefore)
            #expect(try await Self.state(app)["watch"]["invalidations"].int ?? 0 >= 1)

            // and it works for a file taken away, too
            try fx.remove("Documents/sub/new.bin")
            try await Self.waitCell(app, fx, "Documents", timeout: 20) { $0 == "500 KB" }
        }
    }

    @Test("a file operation in the app updates the sizes at once: a folder moved into another is counted there")
    func journalUpdate() async throws {
        let fx = try Self.makeFixture()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.key("cmd+opt+s")
            try await Self.waitCell(app, fx, "Photos") { Self.matches($0, "2", "MB") }
            try await Self.waitCell(app, fx, "Empty") { $0 == "Zero bytes" }
            // ⌘C Photos, open Empty, ⌘V: Empty holds a 2 MB copy; back, and the list says so
            try await Self.select(app, fx, "Photos")
            try await app.key("cmd+c")
            try await app.doubleClick(identifier: Self.row(fx, "Empty"))
            try await app.waitUntil("inside Empty") { $0.pane.path == fx.path("Empty") }
            try await app.key("cmd+v")
            try await app.waitUntil("the copy is there") { $0.pane.visibleNames.contains("Photos") }
            try await app.key("cmd+up")
            try await app.waitUntil("back") { $0.pane.path == fx.path }
            try await Self.waitCell(app, fx, "Empty", timeout: 20) { Self.matches($0, "2", "MB") }
        }
    }

    // MARK: leaving, split panes, links and folders nobody may open

    /// (`NSWindow.isVisible` is true for a tab behind another one, so for a long time each of a dozen tabs kept its project measured, X28.)
    @Test("a tab in the background has nothing measured and nothing watched; when it comes back it has the new size")
    func aTabInTheBackgroundRests() async throws {
        let fx = try Self.makeFixture()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Documents")) { app in
            func waitFor(_ roots: [String], _ why: String) async throws {
                try await app.waitUntil(why) { $0.feature("folder-size")["watch"]["roots"].strings == roots }
            }
            let documents = fx.path("Documents"), photos = fx.path("Photos")
            try await Self.waitCard(app, "Documents is measured") { Self.matches($0["size"].string, "500", "KB") }
            try await waitFor([documents], "Documents is watched")

            // another tab in front, on another folder
            try await app.key("cmd+t")
            try await app.waitUntil("a second tab") { $0.tabCount == 2 }
            try await app.key("cmd+up")
            try await app.waitUntil("the folder above") { $0.pane.path == fx.path && $0.pane.visibleNames.contains("Photos") }
            try await app.doubleClick(identifier: Self.row(fx, "Photos"))
            try await app.waitUntil("inside Photos") { $0.pane.path == photos }
            try await Self.waitCard(app, "Photos is measured") { Self.matches($0["size"].string, "2", "MB") }
            try await waitFor([photos], "only the folder of the tab in front is watched")

            // a build writes in the project of the tab behind: nobody measures it
            let before = try await Self.state(app)["walks"]["started"].int ?? -1
            for i in 0..<8 {
                try fx.write("Documents/sub/out-\(i).bin", String(repeating: "x", count: 100_000))
                try await Task.sleep(for: .milliseconds(300))
            }
            try await Task.sleep(for: .seconds(2))
            #expect(try await Self.state(app)["walks"]["started"].int == before, "the folder of a tab in the background is measured")
            #expect(try await Self.state(app)["watch"]["roots"].strings == [photos])

            // back to it: 500 KB and eight new files
            try await app.key("ctrl+tab")
            try await waitFor([documents], "Documents is watched again")
            try await Self.waitCard(app, "its size is the new one") { Self.matches($0["size"].string, "1.3", "MB") }
        }
    }

    @Test("closing one of two panes on the same folder keeps the walks; leaving the folder cancels them")
    func leavingCancels() async throws {
        var extra: [String: Fixture.Node] = ["Plain/readme.txt": "x"]
        for i in 0..<6 { extra["dir\(i)/f.bin"] = .sized(1_000) }
        let fx = try Self.makeFixture(extra: extra)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.waitCard(app, "the folder itself is measured") { $0["size"].string != nil && $0["calculating"].bool == false }
            #expect(try await app.command("folder-size.test.hold-walks"))
            try await app.key("cmd+opt+s")
            try await app.waitUntil(timeout: 10, "three walks are running") { $0.feature("folder-size")["running"].strings.count == 3 }
            let rows = try await Self.state(app)["running"].strings

            // a second pane on the same folder wants the same rows: nothing new, and closing it takes nothing away
            try await app.key("ctrl+cmd+2")
            try await app.waitUntil("two panes") { $0.feature("split")["paneCount"].int == 2 }
            #expect(try await app.command("split.close-pane"))
            try await app.waitUntil("one pane") { $0.feature("split")["paneCount"].int == 1 }
            let kept = try await Self.state(app)
            #expect(kept["running"].strings == rows, "the walks went on: \(kept["walks"])")
            #expect(kept["walks"]["cancelled"].int == 0)

            // into a folder without folders: the walks for the rows left behind are cancelled
            try await app.doubleClick(identifier: Self.row(fx, "Plain"))
            try await app.waitUntil("inside Plain") { $0.pane.path == fx.path("Plain") }
            try await app.waitUntil(timeout: 10, "only the folder we are in is walked") { $0.feature("folder-size")["running"].strings == [fx.path("Plain")] }
            try await app.waitUntil(timeout: 5, "the cancelled walks ended") { ($0.feature("folder-size")["walks"]["stopped"].int ?? 0) >= 3 }
            #expect(try await app.command("folder-size.test.release-walks"))
        }
    }

    @Test("a link to a folder keeps -- and is not measured, a folder nobody may open says so, and a folder changed while you were elsewhere is measured again")
    func linksLockedFoldersAndComingBack() async throws {
        let fx = try Fixture.make(["Real/a.bin": .sized(300_000), "Other/b.bin": .sized(100_000), "Locked/secret.bin": .sized(1_000)])
        defer { fx.delete() }
        try FileManager.default.createSymbolicLink(atPath: fx.path("Link"), withDestinationPath: fx.path("Real"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: fx.path("Locked"))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fx.path("Locked")) }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.key("cmd+opt+s")
            try await Self.waitCell(app, fx, "Real") { $0 == "300 KB" }
            try await Self.waitCell(app, fx, "Other") { $0 == "100 KB" }
            #expect(try await Self.sizeCell(app, fx, "Link") == "--", "the link is not measured through")
            #expect(try await Self.sizeCell(app, fx, "Locked") == "--")

            try await Self.select(app, fx, "Link")
            try await Self.waitCard(app, "a selected link is no selected folder") { $0["kicker"].string == "This folder" }
            try await Self.select(app, fx, "Locked")
            try await Self.waitCard(app, "a folder nobody may open") { $0["name"].string == "Locked" && $0["size"].string == "—" }

            // away, a change in a folder nobody watches meanwhile, and back
            try await app.doubleClick(identifier: Self.row(fx, "Real"))
            try await app.waitUntil("inside Real") { $0.pane.path == fx.path("Real") }
            try await Self.waitCard(app, "Real") { $0["name"].string == "Real" && $0["size"].string == "300 KB" }
            try fx.create("Other/new.bin", .sized(1_000_000))
            try await app.key("cmd+up")
            try await app.waitUntil("back") { $0.pane.path == fx.path }
            try await Self.waitCell(app, fx, "Other", timeout: 20) { Self.matches($0, "1.1", "MB") }
        }
    }

    // MARK: L1's budgets with Show Folder Sizes on

    @Test("100,300 items with Show Folder Sizes on: opening, ⌘A, sorting by Size and Name, End — the main thread stays within L1's budgets")
    func bigFolderWithSizesOn() async throws {
        let fx = try Fixture.make(["small.txt": "x"], prefix: "se-fixture-big")
        defer { fx.delete() }
        try L1_BigFolderTests.makeBigFolder(at: fx.path("Big"))
        let total = L1_BigFolderTests.fileCount + L1_BigFolderTests.folderCount
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.key("cmd+opt+s")
            try await app.waitUntil("sizes are on") { $0.feature("folder-size")["showInList"].bool == true }
            var worst = 0
            func quietly(_ what: String, pause: Int = 1500, budget: Int, _ action: () async throws -> Void) async throws {
                // (twice, with a breath between: the step before ends by reading the state of 100,000 selected rows — half a second on the
                // main thread — and a reset in the same run-loop turn would count that as this step's stall)
                try await app.command("list.debug.reset-stalls")
                try await Task.sleep(for: .milliseconds(300))
                try await app.command("list.debug.reset-stalls")
                try await action()
                try await Task.sleep(for: .milliseconds(pause))
                let perf = try await app.state(light: true).feature("list")["perf"]
                let longest = Int(perf["longestStallMs"].double ?? -1)
                worst = max(worst, longest)
                print("FS1 STALL \(what): longest main-thread stall \(longest) ms")
                // as L1: on a machine busier than half its cores (several worktrees run the suites at once) the budget grows ×2.5
                var load = [Double](repeating: 0, count: 1)
                let busy = getloadavg(&load, 1) == 1 && load[0] > Double(ProcessInfo.processInfo.activeProcessorCount) / 2
                let allowed = busy ? budget * 5 / 2 : budget
                #expect(longest >= 0 && longest < allowed, "\(what): the main thread held \(longest) ms (budget \(allowed) ms\(busy ? ", ×2.5 at load \(load[0])" : ""))")
            }
            try await quietly("open the folder", pause: 3000, budget: 160) { try await app.doubleClick(identifier: "entry:\(fx.path("Big"))") }
            try await app.waitUntil(timeout: 60, light: true, "the whole folder is listed") { $0.pane.visibleCount == total }
            // the folder the card names is measured (100,000 files, off the main thread); sorted by name the rows on screen are files
            try await app.waitUntil(timeout: 60, "the folder itself is measured") { $0.feature("folder-size")["diskCard"]["size"].string != "Calculating…" }
            try await quietly("⌘A", budget: 160) { try await app.key("cmd+a") }
            try await quietly("sort by size, everything selected (every folder is measured for it)", pause: 2500, budget: 160) { try await app.command("list.sort.size") }
            try await quietly("sort by name, everything selected", pause: 2500, budget: 160) { try await app.command("list.sort.name") }
            try await app.click(identifier: try #require(try await app.elements().identifiers(withPrefix: "entry:").first))
            try await quietly("End", budget: 80) { try await app.key("end") }
            try await quietly("sort by size again", pause: 2500, budget: 160) { try await app.command("list.sort.size") }
            // sorted by Size the whole list is wanted: in the end the 300 folders are measured
            try await app.waitUntil(timeout: 90, light: true, "all 300 folders are measured") { ($0.feature("folder-size")["results"].int ?? 0) >= 300 }
            print("FS1 STALL worst with Show Folder Sizes on: \(worst) ms")
        }
    }

    // MARK: a volume's root is measured only when asked

    @Test("a volume's root is not measured on its own: the card says — and offers Calculate, which measures it")
    func volumeRootIsManual() async throws {
        let drives = try Fixture.make(["Samsung T7/Photos/p.bin": .sized(250_000), "Samsung T7/readme.txt": .sized(1_000)], prefix: "se-fixture-volumes")
        defer { drives.delete() }
        try await SuperExplorerApp.withApp(startPath: drives.path("Samsung T7"), env: ["SE_VOLUMES_DIR": drives.path]) { app in
            try await Self.waitCard(app, "the card offers Calculate") { $0["needsCalculate"].bool == true && $0["size"].string == "—" }
            // a moment later still nothing was walked for it (the card is the only thing that could have asked)
            try await Task.sleep(for: .milliseconds(800))
            let walks = try await Self.state(app)["walks"]
            #expect(walks["started"].int == 0, "nothing was measured on its own: \(walks)")
            #expect(try await app.element(identifier: "folder-size.card.calculate") != nil)

            // Calculate: now it is measured like any folder
            try await app.click(identifier: "folder-size.card.calculate")
            try await Self.waitCard(app, "the card says 251 KB") { $0["needsCalculate"].bool == false && $0["size"].string == "251 KB" }

            // a folder inside it is measured on its own as usual
            try await app.click(identifier: "entry:\(drives.path("Samsung T7/Photos"))")
            try await Self.waitCard(app, "Photos") { $0["name"].string == "Photos" && $0["size"].string == "250 KB" }
        }
    }

    // MARK: the pictures

    @Test(
        "Screenshots: the disk card with a selected folder, and the list with folder sizes, light and dark", .needsAwakeDisplay,
        arguments: [Appearance.light, Appearance.dark])
    func screenshots(appearance: Appearance) async throws {
        var extra: [String: Fixture.Node] = [:]
        for (i, name) in ["Projects", "Invoices", "Archive", "Music"].enumerated() { extra["\(name)/a.bin"] = .sized(40_000 * (i + 1) * 17) }
        extra["Music/b.bin"] = .sized(9_000_000)
        let fx = try Self.makeFixture(extra: extra)
        defer { fx.delete() }
        // a big sparse file (it takes no disk) so the folder is a real slice of the bar, like the artboard's 4.9 %
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: fx.path("Movies/m.mov")))
        try handle.truncate(atOffset: 48_000_000_000)
        try handle.close()
        try await SuperExplorerApp.withApp(startPath: fx.path, appearance: appearance) { app in
            try await app.key("cmd+opt+s")
            try await Self.waitCell(app, fx, "Movies") { Self.matches($0, "48", "GB") }
            try await Self.waitCell(app, fx, "Music") { $0.hasSuffix("MB") }
            try await Self.select(app, fx, "Movies")
            try await Self.waitCard(app, "the card names Movies") { $0["name"].string == "Movies" && Self.matches($0["size"].string, "48", "GB") }
            try await Self.shot(app, "FS1-folder-sizes-\(appearance.rawValue)")
        }
    }
}
