import E2EKit
import Foundation
import Testing

/// V2 — Column view. Every test launches the real `dist/Super Explorer.app` on a fixture and drives Finder's column browser
/// (`NSBrowser`) with real mouse and key events; assertions read the pane state and the view's `testState`
/// (`features.column-view`: the columns with their folders, names, selection, widths, and the preview).
@Suite("V2 · Column view")
struct V2_ColumnViewTests {
    static let tree: [String: Fixture.Node] = [
        "Projects/api-server/src/auth/auth.module.ts": .sized(1_800),
        "Projects/api-server/src/auth/auth.service.ts": .sized(7_000),
        "Projects/api-server/src/auth/jwt.guard.ts": .sized(2_000),
        "Projects/api-server/src/common/index.ts": "export {}\n",
        "Projects/api-server/src/users": .folder,
        "Projects/api-server/src/main.ts": .sized(900),
        "Projects/api-server/package.json": .sized(1_400),
        "Projects/api-server/logo.png": .data(makePNG(width: 320, height: 200)),
        "Projects/mobile-app": .folder,
        "Projects/scripts": .folder,
        "Projects/README.md": "# projects\n",
        "Projects/Tool.app/Contents/Info.plist": "plist",
        "Projects/.env": "SECRET=1",
        "Desktop": .folder,
        "Documents": .folder,
        "notes.md": .sized(6_000),
        "budget.xlsx": .sized(42_000),
    ]
    /// Finder order, hidden files dropped.
    static let rootNames = ["budget.xlsx", "Desktop", "Documents", "notes.md", "Projects"]
    static let projectsNames = ["api-server", "mobile-app", "README.md", "scripts", "Tool.app"]

    static func entry(_ path: String) -> String { "entry:\(path)" }

    /// Open the app in column view on a fixture.
    static func withColumns<T: Sendable>(
        _ fx: Fixture, home: Fixture? = nil, userData: String? = nil, appearance: Appearance = .light,
        _ body: (SuperExplorerApp) async throws -> T
    ) async throws -> T {
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home?.path, userData: userData, appearance: appearance) { app in
            try await app.key("cmd+3")
            try await app.waitUntil("the column view") { $0.pane.viewMode == "column" && $0.columns.folders.count == 1 }
            return try await body(app)
        }
    }

    // MARK: ⌘3, the toolbar and the menu

    @Test("⌘3, View ▸ as Columns and the view switch show Finder's columns; the preview pane steps aside")
    func entersColumnView() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            #expect(try await app.state().pane.viewMode == "list")
            // View ▸ as Columns is in the menu bar with ⌘3, unchecked while the list shows
            let item = try await app.menu(["View", "as Columns"], perform: false)
            #expect(item.found && item.enabled && !item.checked)
            // in Finder's block of views (as Icons · as List · as Columns · as Gallery), not with Make Icons Bigger / Smaller
            let viewMenu = try #require(try await app.state().menu("View")).items
            let at = try #require(viewMenu.firstIndex { $0.title == "as Columns" })
            #expect(viewMenu[at].key == "cmd+3")
            let before = viewMenu[..<at].reversed().prefix { !$0.isSeparator }.map(\.title)
            let after = viewMenu[(at + 1)...].prefix { !$0.isSeparator }.map(\.title)
            #expect(before.contains("as Icons") && (before + after).allSatisfy { $0.hasPrefix("as ") }, "the views' group: \(before.reversed()) · as Columns · \(after)")

            // the toolbar's view switch: the Columns segment is a real, enabled radio button
            let columns = try await app.state().feature("view-layout")["lines"].array.first { $0["title"].string == "as Columns" }
            #expect(columns?["enabled"].bool == true, "the Columns line is a real, enabled line of the View and layout menu")
            try await app.chooseView("Columns")
            try await app.waitUntil("column view via the toolbar") { $0.pane.viewMode == "column" }
            let state = try await app.state()
            #expect(state.columns.folders == [fx.path], "one column: the folder the pane was in")
            #expect(state.columns.names(0) == Self.rootNames)
            #expect(state.columns.hidesPreviewPane, "the view previews the selection itself, so the preview pane steps aside")
            let els = try await app.elements()
            #expect(try await app.state().feature("view-layout")["checkedViews"].strings == ["as Columns"], "Columns is the selected view")
            #expect(try await app.menu(["View", "as Columns"], perform: false).checked)
            // the columns live in the space the glass chrome leaves: right of the sidebar, above the status bar
            let browser = try #require(els.with(identifier: "column-view")?.frame)
            let sidebar = try #require(els.with(identifier: "sidebar")?.frame)
            let status = try #require(els.with(identifier: "statusbar")?.frame)
            #expect(browser.minX >= sidebar.maxX - 1, "the first column starts where the sidebar ends: \(browser) / \(sidebar)")
            #expect(browser.maxY <= status.minY + 1, "the columns end above the status bar: \(browser) / \(status)")

            // back to the list through the same switch, then ⌘3 again
            try await app.chooseView("List")
            try await app.waitUntil("list again") { $0.pane.viewMode == "list" }
            try await app.key("cmd+3")
            try await app.waitUntil("columns again") { $0.pane.viewMode == "column" && $0.columns.folders == [fx.path] }
            _ = try await app.waitForElement("the browser") { $0.identifier == "column-view" }
        }
    }

    // MARK: columns, selection and the preview

    @Test("selecting folders opens columns; the pane follows; a file shows a preview column")
    func clickThroughFoldersAndPreviewAFile() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        let p = { @Sendable (rel: String) -> String in fx.path(rel) }

        try await Self.withColumns(fx, home: home) { app in
            // click a folder: its contents are the next column; the pane stays in the folder it is selected in
            try await app.click(identifier: Self.entry(p("Projects")))
            try await app.waitUntil("Projects open") { $0.columns.folders == [fx.path, p("Projects")] }
            var s = try await app.state()
            #expect(s.columns.names(1) == Self.projectsNames)
            #expect(s.columns.selected(0) == ["Projects"] && s.columns.selected(1) == [])
            #expect(s.pane.path == fx.path && s.pane.selectedNames == ["Projects"])
            #expect(s.focusedWindow?.title == fx.name)

            try await app.click(identifier: Self.entry(p("Projects/api-server")))
            try await app.waitUntil("api-server open") { $0.columns.folders.count == 3 }
            s = try await app.state()
            #expect(s.pane.path == p("Projects") && s.pane.selectedNames == ["api-server"])
            #expect(s.focusedWindow?.title == "Projects", "the title follows the folder of the deepest selected column")
            #expect(s.columns.names(2) == ["logo.png", "package.json", "src"])

            try await app.click(identifier: Self.entry(p("Projects/api-server/src")))
            try await app.waitUntil("src open") { $0.columns.folders.count == 4 }
            try await app.click(identifier: Self.entry(p("Projects/api-server/src/auth")))
            try await app.waitUntil("auth open") { $0.columns.folders.count == 5 }
            s = try await app.state()
            #expect(s.pane.path == p("Projects/api-server/src") && s.pane.selectedNames == ["auth"])
            #expect(s.columns.names(4) == ["auth.module.ts", "auth.service.ts", "jwt.guard.ts"])
            #expect(s.columns.preview == nil, "a folder has no preview column")

            // a file: the last column is its preview (big picture, name, kind – size, dates)
            let service = p("Projects/api-server/src/auth/auth.service.ts")
            try await app.click(identifier: Self.entry(service))
            try await app.waitUntil("preview of auth.service.ts") { $0.columns.preview?.name == "auth.service.ts" }
            s = try await app.state()
            #expect(s.pane.path == p("Projects/api-server/src/auth") && s.pane.selection == [service])
            #expect(s.columns.folders.count == 5, "the preview is the browser's last column but lists no folder")
            let preview = try #require(s.columns.preview)
            #expect(preview.summary.hasSuffix("– 7 KB"), "Finder's wording: kind – size (\(preview.summary))")
            #expect(preview.created.isEmpty == false && preview.modified.hasPrefix("Today"), "dates: \(preview.created) / \(preview.modified)")
            // the status bar follows the selection
            let els = try await app.elements()
            #expect(els.text(identifier: "status.item-count") == "3 items")
            #expect(els.text(identifier: "status.selection") == "1 selected")
            #expect(s.focusedWindow?.title == "auth")
            try await app.screenshot("V2-column-view")
        }
    }

    @Test("dark mode")
    func darkScreenshot() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await Self.withColumns(fx, home: home, appearance: .dark) { app in
            try await app.click(identifier: Self.entry(fx.path("Projects")))
            try await app.waitUntil("Projects open") { $0.columns.folders.count == 2 }
            try await app.click(identifier: Self.entry(fx.path("Projects/api-server")))
            try await app.waitUntil("api-server open") { $0.columns.folders.count == 3 }
            // a picture is previewed as itself: its Quick Look thumbnail, at its own proportions
            try await app.click(identifier: Self.entry(fx.path("Projects/api-server/logo.png")))
            try await app.waitUntil("the picture's own preview") { $0.columns.preview?.name == "logo.png" && $0.columns.preview?.thumbnail == true }
            #expect(try await app.state().columns.preview?.summary.hasPrefix("PNG") == true)
            try await app.screenshot("V2-column-view-dark")
        }
    }

    // MARK: keyboard

    @Test("← → ↑ ↓ move between and within columns like Finder; ⌘↓ opens; type-select; ⌘↑ and ⌘[ follow")
    func keyboard() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        let p = { @Sendable (rel: String) -> String in fx.path(rel) }

        try await Self.withColumns(fx, home: home) { app in
            // ↓ with nothing selected picks the first entry, then walks down; the pane follows
            try await app.key("down")
            try await app.waitUntil("first entry") { $0.pane.selectedNames == ["budget.xlsx"] }
            for _ in 0..<4 { try await app.key("down") }
            try await app.waitUntil("Projects selected") { $0.pane.selectedNames == ["Projects"] && $0.columns.folders.count == 2 }
            try await app.key("down")  // clamped at the last entry
            #expect(try await app.state().pane.selectedNames == ["Projects"])
            try await app.key("up")
            try await app.waitUntil("up") { $0.pane.selectedNames == ["notes.md"] }
            try await app.key("down")

            // → enters the selected folder and selects its first item
            try await app.key("right")
            try await app.waitUntil("into Projects") { $0.pane.path == p("Projects") && $0.pane.selectedNames == ["api-server"] }
            try await app.key("right")
            try await app.waitUntil("into api-server") {
                $0.pane.path == p("Projects/api-server") && $0.pane.selectedNames == ["logo.png"] && $0.columns.preview?.name == "logo.png"
            }
            // → on a file does nothing: it is already the last column
            try await app.key("right")
            #expect(try await app.state().pane.selectedNames == ["logo.png"])
            try await app.key("down")
            try await app.key("down")
            try await app.waitUntil("src selected") { $0.pane.selectedNames == ["src"] }
            try await app.key("right")
            try await app.waitUntil("into src") { $0.pane.path == p("Projects/api-server/src") && $0.pane.selectedNames == ["auth"] }

            // ← goes back one column, with the folder we came from selected
            try await app.key("left")
            try await app.waitUntil("back to api-server") { $0.pane.path == p("Projects/api-server") && $0.pane.selectedNames == ["src"] }
            try await app.key("left")
            try await app.waitUntil("back to Projects") { $0.pane.path == p("Projects") && $0.pane.selectedNames == ["api-server"] }
            try await app.key("left")
            try await app.waitUntil("back to the first column") { $0.pane.path == fx.path && $0.pane.selectedNames == ["Projects"] }

            // ← in the first column does nothing, as in Finder: there is no column to its left (↑ after it is answered by the
            // same column, so by then the ← has been dealt with)
            try await app.key("left")
            try await app.key("up")
            try await app.waitUntil("← did nothing; ↑ walked up the first column") {
                $0.pane.path == fx.path && $0.pane.selectedNames == ["notes.md"] && $0.columns.folders.first == fx.path
            }
            try await app.key("down")
            try await app.waitUntil("Projects again") { $0.pane.selectedNames == ["Projects"] }

            // ⌘↑ in the first column goes up: the columns start over, the old first column selected in the new one
            let parent = (fx.path as NSString).deletingLastPathComponent
            try await app.key("cmd+up")
            try await app.waitUntil("went up") { $0.pane.path == parent && $0.columns.folders.first == parent }
            var s = try await app.state()
            #expect(s.pane.selection == [fx.path])
            // the new first column lists /private/tmp (big, and busy under a parallel e2e run): its row is selected once that
            // listing has arrived
            try await app.waitUntil("the old first column selected in the new one") { $0.columns.selected(0) == [fx.name] }
            // ⌘[ returns to where the pane was
            try await app.key("cmd+[")
            try await app.waitUntil("back") { $0.pane.path == fx.path && $0.columns.folders.first == parent }

            // ⌘↓ opens a folder (Return renames, as in Finder): the pane goes into it, nothing selected there yet
            try await app.click(identifier: Self.entry(p("Projects")))
            try await app.waitUntil("Projects selected") { $0.pane.selectedNames == ["Projects"] }
            try await app.key("cmd+down")
            try await app.waitUntil("⌘↓ opened Projects") { $0.pane.path == p("Projects") && $0.pane.selection.isEmpty }
            s = try await app.state()
            // (the first column is still the folder above the fixture, which ⌘↑ went up to earlier)
            let here = try #require(s.columns.folders.firstIndex(of: fx.path))
            #expect(s.columns.selected(here) == ["Projects"] && s.columns.selected(here + 1) == [])
            // ⌘↑ goes to the enclosing folder with this one selected
            try await app.key("cmd+up")
            try await app.waitUntil("enclosing") { $0.pane.path != p("Projects") && $0.pane.selection.contains(p("Projects")) }

            // type-select jumps within the focused column (accents and case ignored by Finder's compare)
            try await app.click(identifier: Self.entry(p("budget.xlsx")))
            try await app.waitUntil("budget selected") { $0.pane.selectedNames == ["budget.xlsx"] }
            try await app.type("no")
            try await app.waitUntil("type-select notes.md") { $0.pane.selectedNames == ["notes.md"] }
            // ⌘O on a file hands it to the system
            try await app.key("cmd+o")
            try await app.waitUntil("notes.md opened") { $0.opened.contains(p("notes.md")) }
        }
    }

    // MARK: mouse

    @Test("double-click opens a file, enters a folder and opens a package; right-click selects its own column")
    func mouse() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        let p = { @Sendable (rel: String) -> String in fx.path(rel) }

        try await Self.withColumns(fx, home: home) { app in
            try await app.doubleClick(identifier: Self.entry(p("notes.md")))
            try await app.waitUntil("notes.md opened") { $0.opened == [p("notes.md")] }
            #expect(try await app.state().pane.path == fx.path, "opening a file does not move the pane")

            try await app.doubleClick(identifier: Self.entry(p("Projects")))
            try await app.waitUntil("Projects entered") { $0.pane.path == p("Projects") && $0.pane.selection.isEmpty }
            #expect(try await app.state().opened == [p("notes.md")], "a folder is entered, not opened")

            // a package is a file: it opens with its app, shows a preview and is never entered
            try await app.click(identifier: Self.entry(p("Projects/Tool.app")))
            try await app.waitUntil("Tool.app previewed") { $0.columns.preview?.name == "Tool.app" }
            var s = try await app.state()
            #expect(s.columns.folders == [fx.path, p("Projects")], "no column of its contents")
            #expect(s.columns.preview?.kind == "Application")
            try await app.doubleClick(identifier: Self.entry(p("Projects/Tool.app")))
            try await app.waitUntil("Tool.app opened") { $0.opened.last == p("Projects/Tool.app") }
            #expect(try await app.state().pane.path == p("Projects"))

            // right-click selects the row in ITS OWN column (here an earlier one) and the pane follows it
            try await app.click(identifier: Self.entry(p("Projects/api-server")))
            try await app.waitUntil("api-server open") { $0.columns.folders.count == 3 }
            try await app.rightClick(identifier: Self.entry(p("Projects/README.md")))
            try await app.waitUntil("README.md selected by the right-click") {
                $0.pane.path == p("Projects") && $0.pane.selectedNames == ["README.md"] && $0.columns.preview?.name == "README.md"
            }
            s = try await app.state()
            #expect(s.columns.folders == [fx.path, p("Projects")], "the columns to its right were replaced")
            // the menu is the shared one, built for the item that was right-clicked. The real one is modal and keys do not reach it:
            // a click outside (on the status bar) closes it and is swallowed.
            #expect(s.columns.menu.contains("Rename") && s.columns.menu.contains("Move to Trash"), "\(s.columns.menu)")
            // (on the item count, which does nothing when clicked — never a fixed point: in the middle of the bar are the path's
            // crumbs, which are buttons, and where they are depends on the window's width)
            try await app.click(identifier: "status.item-count")

            // ⌘-click adds to the selection of a column; no folder column opens for several items
            // (the menu fades out first and swallows clicks meanwhile: click until one lands)
            for _ in 0..<20 {
                try await app.click(identifier: Self.entry(p("Desktop")))
                if try await app.state().pane.selectedNames == ["Desktop"] { break }
            }
            try await app.waitUntil("Desktop") { $0.pane.selectedNames == ["Desktop"] }
            try await app.click(identifier: Self.entry(p("notes.md")), modifiers: [.cmd])
            try await app.waitUntil("two selected") { Set($0.pane.selectedNames) == ["Desktop", "notes.md"] }
            s = try await app.state()
            #expect(s.pane.path == fx.path && s.columns.folders == [fx.path] && s.columns.preview == nil)
            #expect(try await app.elements().text(identifier: "status.selection") == "2 selected")

            // dragging a row by its name starts a real file drag: the files themselves are on the drag pasteboard (MS1: from the
            // empty rest of a row a drag selects rows and carries nothing)
            try await app.click(identifier: Self.entry(p("notes.md")))
            try await app.waitUntil("notes.md selected") { $0.pane.selectedNames == ["notes.md"] }
            let row = try #require(try await app.element(identifier: Self.entry(p("notes.md"))))
            try await app.drag(fromX: row.frame.minX + 40, fromY: row.frame.midY, toX: row.frame.midX + 30, toY: row.frame.midY + 120)
            try await app.waitUntil("the drag put the file on the pasteboard") { $0.columns.dragged == [p("notes.md")] }
        }
    }

    // MARK: rename in place

    @Test("Return renames in the row's own column (extension left out of the selection); Esc cancels; a file arriving keeps the field")
    func renameInPlace() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        let p = { @Sendable (rel: String) -> String in fx.path(rel) }
        let rename = { @Sendable (app: SuperExplorerApp) async throws -> JSONValue in try await app.state().feature("fileops")["rename"] }

        try await Self.withColumns(fx, home: home) { app in
            try await app.click(identifier: Self.entry(p("notes.md")))
            try await app.waitUntil("notes.md selected") { $0.pane.selectedNames == ["notes.md"] }
            try await app.key("return")
            try await app.waitUntil("renaming notes.md") { $0.feature("fileops")["rename"]["path"].string == p("notes.md") }
            var r = try await rename(app)
            #expect(r["text"].string == "notes.md" && r["selectionStart"].int == 0 && r["selectionLength"].int == 5, "\(r)")
            // the field sits on the row it renames
            var els = try await app.elements()
            let field = try #require(try await app.state().columns.renameField, "an editable field while renaming")
            let row = try #require(els.with(identifier: Self.entry(p("notes.md"))))
            #expect(field.minX >= row.frame.minX && field.maxX <= row.frame.maxX + 1, "\(field) in \(row.frame)")
            #expect(abs(field.midY - row.frame.midY) < 3, "\(field) on \(row.frame)")
            // over the name, not over the icon (Finder keeps the icon in sight): the row's icon ends 34 pt in
            #expect(field.minX >= row.frame.minX + 34, "the field starts after the icon: \(field) in \(row.frame)")

            try await app.key("escape")
            try await app.waitUntil("cancelled") { $0.feature("fileops")["rename"].isNull }
            #expect(Self.exists(p("notes.md")))
            #expect(try await app.state().columns.renameField == nil, "the field is taken away again")

            // a file arriving in the folder does not end the rename, and the field stays on its row
            try await app.key("return")
            try await app.waitUntil("renaming again") { !$0.feature("fileops")["rename"].isNull }
            try await app.type("half")
            try fx.write("aaa-new.txt", "x")
            try await app.waitUntil("the new file is listed") { $0.columns.names(0).contains("aaa-new.txt") }
            r = try await rename(app)
            #expect(r["path"].string == p("notes.md") && r["text"].string == "half.md", "still editing, with what was typed: \(r)")
            els = try await app.elements()
            let moved = try #require(try await app.state().columns.renameField)
            let movedRow = try #require(els.with(identifier: Self.entry(p("notes.md"))))
            #expect(moved.minY > field.minY + 10, "the row moved down for the new file")
            #expect(abs(moved.midY - movedRow.frame.midY) < 3, "the field followed its row down: \(moved) on \(movedRow.frame)")
            try await app.key("escape")
            try await app.waitUntil("cancelled again") { $0.feature("fileops")["rename"].isNull }

            // an item in a deeper column is renamed in THAT column; Return commits, the item stays selected under its new name
            try await app.click(identifier: Self.entry(p("Projects")))
            try await app.waitUntil("Projects open") { $0.columns.folders.count == 2 }
            try await app.click(identifier: Self.entry(p("Projects/README.md")))
            try await app.waitUntil("README.md selected") { $0.pane.selectedNames == ["README.md"] && $0.pane.path == p("Projects") }
            try await app.key("return")
            try await app.waitUntil("renaming README.md") { $0.feature("fileops")["rename"]["path"].string == p("Projects/README.md") }
            els = try await app.elements()
            let deep = try #require(try await app.state().columns.renameField)
            let deepRow = try #require(els.with(identifier: Self.entry(p("Projects/README.md"))))
            #expect(deep.minX > 220, "in the second column: \(deep)")
            #expect(abs(deep.midY - deepRow.frame.midY) < 3 && deep.minX >= deepRow.frame.minX, "\(deep) on \(deepRow.frame)")
            try await app.type("ABOUT")
            try await app.key("return")
            try await app.waitUntil("renamed") { $0.pane.selectedNames == ["ABOUT.md"] && $0.columns.names(1).contains("ABOUT.md") }
            #expect(Self.exists(p("Projects/ABOUT.md")) && !Self.exists(p("Projects/README.md")))
            #expect(try await app.state().feature("fileops")["rename"].isNull)
        }
    }

    static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    // MARK: Back, Up, the sidebar

    @Test("Back, Forward and Up rebuild the columns; the first column stays while the pane is inside it, else starts over")
    func backForwardUpAndTheSidebar() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome(["Documents/report.txt": "r"])
        defer { fx.delete(); home.delete() }
        let p = { @Sendable (rel: String) -> String in fx.path(rel) }

        try await Self.withColumns(fx, home: home) { app in
            try await app.doubleClick(identifier: Self.entry(p("Projects")))
            try await app.waitUntil("in Projects") { $0.pane.path == p("Projects") }
            try await app.doubleClick(identifier: Self.entry(p("Projects/api-server")))
            try await app.waitUntil("in api-server") { $0.pane.path == p("Projects/api-server") }
            #expect(try await app.state().columns.folders == [fx.path, p("Projects"), p("Projects/api-server")])

            // Back: the pane returns to Projects and the columns are rebuilt from the first column down to it
            try await app.key("cmd+[")
            try await app.waitUntil("back to Projects") { $0.pane.path == p("Projects") }
            var s = try await app.state()
            #expect(s.columns.folders.first == fx.path, "still inside the first column's folder: it stays")
            #expect(s.columns.folders.contains(p("Projects")))
            try await app.key("cmd+[")
            try await app.waitUntil("back to the start") { $0.pane.path == fx.path }
            s = try await app.state()
            // Back brings the folder back with the selection it was left with (N1): Projects, the folder we went into — so its column
            // shows after the first, as a selected folder's always does
            #expect(s.pane.selectedNames == ["Projects"], "\(s.pane.selectedNames)")
            #expect(s.columns.folders == [fx.path, p("Projects")], "\(s.columns.folders)")
            try await app.key("cmd+]")
            try await app.waitUntil("forward") { $0.pane.path == p("Projects") }
            s = try await app.state()
            #expect(s.columns.folders.first == fx.path && s.columns.folders.contains(p("Projects")))

            // Up: the folder we came from is selected in the parent column
            try await app.key("cmd+up")
            try await app.waitUntil("up") { $0.pane.path == fx.path && $0.pane.selectedNames == ["Projects"] }

            // a sidebar folder OUTSIDE the first column starts the columns over from it
            try await app.click(identifier: "sidebar:\(home.path("Documents"))")
            try await app.waitUntil("sidebar Documents") { $0.pane.path == home.path("Documents") }
            s = try await app.state()
            #expect(s.columns.folders == [home.path("Documents")])
            #expect(s.columns.names(0) == ["report.txt"])

            // Up from the first column: the columns start over from the parent, the old first column selected in it
            try await app.key("cmd+up")
            try await app.waitUntil("up past the first column") { $0.pane.path == home.path && $0.columns.folders.first == home.path }
            s = try await app.state()
            #expect(s.columns.selected(0) == ["Documents"], "the old first column is selected in the new one")
        }
    }

    // MARK: live updates

    @Test("a change on disk refreshes only the column it is in and keeps the selection")
    func liveUpdates() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        let p = { @Sendable (rel: String) -> String in fx.path(rel) }

        try await Self.withColumns(fx, home: home) { app in
            try await app.click(identifier: Self.entry(p("Projects")))
            try await app.waitUntil("Projects") { $0.columns.folders.count == 2 }
            try await app.click(identifier: Self.entry(p("Projects/api-server")))
            try await app.waitUntil("api-server") { $0.columns.folders.count == 3 }
            try await app.click(identifier: Self.entry(p("Projects/api-server/package.json")))
            try await app.waitUntil("preview") { $0.columns.preview?.name == "package.json" }
            // let the first listings and the watchers settle, then take the baseline
            try await Task.sleep(for: .milliseconds(900))
            let before = try await app.state().columns
            let deep = p("Projects/api-server")

            // a file appears in the deepest folder: its column lists it, the others are not reloaded, the selection stays
            try fx.write("Projects/api-server/zzz-new.txt", "new")
            try await app.waitUntil("the new file shows") { $0.columns.names(2).contains("zzz-new.txt") }
            var s = try await app.state()
            #expect(s.columns.names(2) == ["logo.png", "package.json", "src", "zzz-new.txt"])
            #expect(s.columns.reloads(deep) > before.reloads(deep), "the affected column reloaded")
            #expect(s.columns.reloads(p("Projects")) == before.reloads(p("Projects")), "the others did not")
            #expect(s.columns.reloads(fx.path) == before.reloads(fx.path))
            #expect(s.columns.names(0) == before.names(0) && s.columns.names(1) == before.names(1))
            #expect(s.pane.selectedNames == ["package.json"] && s.columns.preview?.name == "package.json")
            #expect(s.columns.folders == before.folders)

            // a file disappears
            try fx.remove("Projects/api-server/zzz-new.txt")
            try await app.waitUntil("the new file is gone") { !$0.columns.names(2).contains("zzz-new.txt") }

            // the selected file is renamed away: the selection drops and the preview goes
            try fx.rename("Projects/api-server/package.json", to: "Projects/api-server/package.old")
            try await app.waitUntil("the selection dropped") { $0.pane.selection.isEmpty && $0.columns.preview == nil }
            s = try await app.state()
            #expect(s.columns.names(2) == ["logo.png", "package.old", "src"])

            // a change in an earlier column (the first one) refreshes it, and the deeper columns stay
            try fx.write("zzz-top.md", "top")
            try await app.waitUntil("the root column lists the new file") { $0.columns.names(0).contains("zzz-top.md") }
            s = try await app.state()
            #expect(s.columns.folders == before.folders)
            #expect(s.columns.selected(0) == ["Projects"] && s.columns.selected(1) == ["api-server"])
        }
    }

    // MARK: hidden files and packages

    @Test("hidden files follow Show Hidden Files in every column; the browser keeps its selection")
    func hiddenFiles() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        let p = { @Sendable (rel: String) -> String in fx.path(rel) }

        try await Self.withColumns(fx, home: home) { app in
            try await app.click(identifier: Self.entry(p("Projects")))
            try await app.waitUntil("Projects") { $0.columns.folders.count == 2 }
            try await app.click(identifier: Self.entry(p("Projects/api-server")))
            try await app.waitUntil("api-server") { $0.columns.folders.count == 3 }
            try await app.click(identifier: Self.entry(p("Projects/api-server/package.json")))
            try await app.waitUntil("preview") { $0.columns.preview?.name == "package.json" }
            #expect(try await app.state().columns.names(1).contains(".env") == false)

            try await app.key("cmd+shift+.")
            try await app.waitUntil(".env shows") { $0.columns.names(1).contains(".env") }
            var s = try await app.state()
            #expect(s.columns.selected(1) == ["api-server"] && s.pane.selectedNames == ["package.json"], "the selection survives the reload")
            #expect(s.columns.preview?.name == "package.json")
            try await app.key("cmd+shift+.")
            try await app.waitUntil(".env hidden again") { !$0.columns.names(1).contains(".env") }
            s = try await app.state()
            #expect(s.pane.selectedNames == ["package.json"])
        }
    }

    // MARK: widths

    @Test("columns resize by dragging; ⌥-drag resizes all of them; widths are remembered across launches")
    func widthsAreResizableAndRemembered() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        let userData = "/private/tmp/se-ud-v2-\(UUID().uuidString.lowercased().prefix(8))"
        try FileManager.default.createDirectory(atPath: userData, withIntermediateDirectories: true)
        defer { fx.delete(); home.delete(); try? FileManager.default.removeItem(atPath: userData) }
        let p = { @Sendable (rel: String) -> String in fx.path(rel) }

        try await Self.withColumns(fx, home: home, userData: userData) { app in
            try await app.click(identifier: Self.entry(p("Projects")))
            try await app.waitUntil("Projects") { $0.columns.folders.count == 2 }
            try await app.click(identifier: Self.entry(p("Projects/api-server")))
            try await app.waitUntil("api-server") { $0.columns.folders.count == 3 }
            var s = try await app.state()
            let start = s.columns.widths
            #expect(start.count == 3 && Set(start).count == 1, "new columns start at one standard width: \(start)")

            // a plain drag of the first column's handle resizes that column alone
            let handle = try #require(s.columns.handle(0))
            try await app.drag(fromX: handle.x, fromY: handle.y, toX: handle.x + 80, toY: handle.y)
            try await app.waitUntil("the first column is wider") { ($0.columns.widths.first ?? 0) > start[0] + 40 }
            s = try await app.state()
            #expect(s.columns.widths[1] == start[1] && s.columns.widths[2] == start[2], "the others did not move: \(s.columns.widths)")
            let afterPlain = s.columns.widths
            try await app.waitUntil("the width is saved") { $0.columns.savedWidths.first == afterPlain[0] }

            // ⌥-drag resizes all the columns together
            let second = try #require(s.columns.handle(1))
            try await app.drag(fromX: second.x, fromY: second.y, toX: second.x - 50, toY: second.y, modifiers: [.opt])
            try await app.waitUntil("all columns resized") { st in
                let w = st.columns.widths
                return w.count == 3 && Set(w.map { Int($0.rounded()) }).count == 1 && w[0] != afterPlain[0]
            }
            s = try await app.state()
            let finalWidths = s.columns.widths
            try await app.waitUntil("saved") { $0.columns.savedWidths.prefix(3).map { Int($0.rounded()) } == finalWidths.map { Int($0.rounded()) } }
            let saved = try await app.state().columns.savedWidths

            // a new launch with the same settings folder: the folder remembers its view (V1's per-folder view) and the columns
            // come back at the remembered widths
            await app.quit()
            // this test is about the settings, not the session (N2): without it the window would come back where it was left
            try? FileManager.default.removeItem(atPath: userData + "/settings/session.json")
            try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData) { again in
                try await again.waitUntil("column view, remembered for this folder") { $0.pane.viewMode == "column" && $0.columns.folders.count == 1 }
                try await again.click(identifier: Self.entry(p("Projects")))
                try await again.waitUntil("Projects") { $0.columns.folders.count == 2 }
                let widths = try await again.state().columns.widths
                #expect(Int(widths[0].rounded()) == Int(saved[0].rounded()), "remembered: \(widths) vs \(saved)")
                #expect(Int(widths[1].rounded()) == Int(saved[1].rounded()))
            }
        }
    }

    // MARK: big folders

    @Test("a folder of thousands of entries stays windowed; type-select jumps far down; a file arriving keeps the scrolled row")
    func bigFolder() async throws {
        var tree: [String: Fixture.Node] = ["notes.md": "# notes"]
        for i in 1...5_000 { tree["Big/file-\(String(format: "%04d", i)).txt"] = "" }
        let fx = try Fixture.make(tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        try await Self.withColumns(fx, home: home) { app in
            try await app.click(identifier: Self.entry(fx.path("Big")))
            try await app.waitUntil("the big folder opens") { $0.columns.folders.count == 2 && $0.columns.names(1).count == 5_000 }
            // only the rows on screen exist as rows to the driver (it reports what is visible)
            let rows = try await app.elements().identifiers(withPrefix: "entry:\(fx.path("Big"))/")
            #expect(rows.count < 100, "\(rows.count) rows in the accessibility tree")
            // → goes into the folder and picks its first file; ↓ walks down it
            try await app.key("right")
            try await app.waitUntil("the first file") { $0.pane.selectedNames == ["file-0001.txt"] && $0.columns.preview?.name == "file-0001.txt" }
            try await app.key("down")
            try await app.waitUntil("the second file") { $0.pane.selectedNames == ["file-0002.txt"] }
            // type-select jumps 4,000 rows down at once, and the column scrolls to it
            try await app.type("file-4321")
            try await app.waitUntil("type-select reached it") { $0.pane.selectedNames == ["file-4321.txt"] && $0.columns.preview?.name == "file-4321.txt" }
            let row = try await app.waitForElement("the row is on screen") { $0.identifier == "entry:\(fx.path("Big/file-4321.txt"))" }
            #expect(row.frame.height > 0)
            let visible = try await app.elements().identifiers(withPrefix: "entry:\(fx.path("Big"))/")
            #expect(visible.count < 100, "still windowed: \(visible.count) rows in the accessibility tree")

            // a file arriving while the column is scrolled 4,000 rows down: the column neither jumps back to the top nor
            // loses its selection — the selected row is still on screen (one row further down; type-select left it at the column's
            // foot, so the column follows it there)
            try fx.write("Big/aaa-first.txt", "x")
            try await app.waitUntil("the new file is listed") { $0.columns.names(1).count == 5_001 }
            let s = try await app.state()
            #expect(s.pane.selectedNames == ["file-4321.txt"] && s.columns.preview?.name == "file-4321.txt")
            let after = try await app.waitForElement("the selected row is still on screen") { $0.identifier == "entry:\(fx.path("Big/file-4321.txt"))" }
            #expect(after.selected && abs(after.frame.minY - row.frame.minY) <= row.frame.height + 1, "\(row.frame) → \(after.frame)")
        }
    }
}

// MARK: reading the view's test state

/// `features.column-view`, typed.
struct ColumnsSnapshot: Sendable {
    let json: JSONValue
    struct Preview: Sendable {
        let name: String, kind: String, summary: String, created: String, modified: String, thumbnail: Bool
    }
    private var columnList: [JSONValue] { json["columns"].array }
    var folders: [String] { columnList.compactMap { $0["folder"].string } }
    func names(_ column: Int) -> [String] { columnList.indices.contains(column) ? columnList[column]["names"].strings : [] }
    func selected(_ column: Int) -> [String] { columnList.indices.contains(column) ? columnList[column]["selected"].strings : [] }
    var widths: [Double] { columnList.compactMap { $0["width"].double } }
    var savedWidths: [Double] { json["savedWidths"].array.compactMap(\.double) }
    func handle(_ column: Int) -> (x: Double, y: Double)? {
        guard columnList.indices.contains(column), let x = columnList[column]["resizeHandle"]["x"].double,
            let y = columnList[column]["resizeHandle"]["y"].double
        else { return nil }
        return (x, y)
    }
    func reloads(_ folder: String) -> Int { json["reloads"][folder].int ?? 0 }
    var hidesPreviewPane: Bool { json["hidesPreviewPane"].bool ?? false }
    /// What the last drag out of the browser put on the pasteboard.
    var dragged: [String] { json["dragged"].strings }
    /// The rename field's frame in window coordinates (top-left origin), while a name is edited.
    var renameField: CGRect? {
        let r = json["renameField"]
        guard let x = r["x"].double, let y = r["y"].double, let w = r["width"].double, let h = r["height"].double else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }
    /// Why the last column's folder cannot be listed, while its column says so.
    var message: String? { json["message"].string }
    /// The titles of the menu the last right-click built.
    var menu: [String] { json["menu"].strings }
    var preview: Preview? {
        let p = json["preview"]
        guard let name = p["name"].string else { return nil }
        return Preview(
            name: name, kind: p["kind"].string ?? "", summary: p["summary"].string ?? "", created: p["created"].string ?? "",
            modified: p["modified"].string ?? "", thumbnail: p["thumbnail"].bool ?? false)
    }
}

extension AppState {
    var columns: ColumnsSnapshot { ColumnsSnapshot(json: feature("column-view")) }
}
