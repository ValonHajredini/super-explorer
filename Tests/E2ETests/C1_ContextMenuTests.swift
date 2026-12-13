import AppKit
import E2EKit
import Foundation
import Testing

/// C1 — The right-click menu like Finder's. Every test launches the real `dist/Super Explorer.app` on a fixture and drives it with real
/// right-clicks. A context-menu popup is modal (it would block the driver), so an e2e app builds the menu for the click exactly as it does
/// for a user and keeps it instead of showing it: `features.contextmenu` describes it, and the driver's `menu` verb with the path
/// `["Context Menu", …]` runs its real `NSMenuItem`s.
@Suite("C1 · The right-click menu like Finder's", .serialized)
struct C1_ContextMenuTests {
    // MARK: helpers

    static let tree: [String: Fixture.Node] = [
        "Alpha": .folder, "Alpha/inside.txt": "inside", "a.txt": "a", "b.md": "# b", "Foo.app": .folder, "Foo.app/Contents/Info.plist": "plist",
    ]

    static func row(_ fx: Fixture, _ rel: String) -> String { "entry:\(fx.path(rel))" }

    static func contextMenu(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("contextmenu") }

    /// What a menu of this outline says about the lines that exist today (this story's, the tabs', Quick Look's and I1's Get Info), in order,
    /// with a divider where a block ends — lines other stories add later (Compress, Tags…) are left out, so this keeps holding as they arrive.
    static func ours(_ outline: [String]) -> [String] {
        let known = [
            "Open", "Show ", "Move to Trash", "Get Info", "Rename", "Duplicate", "Make Alias", "Quick Look", "Copy ", "⌥ Copy ", "Cut ", "Paste", "Share", "New Folder",
            "New Text File", "New Markdown File", "as ",
            "Sort By", "-",
        ]
        var out: [String] = []
        for title in outline where known.contains(where: { title.hasPrefix($0) }) {
            if title == "-", out.last == "-" || out.isEmpty { continue }
            out.append(title)
        }
        while out.last == "-" { out.removeLast() }
        return out
    }

    /// Right-click `target` (a real mouse event) and answer the outline of the menu it built.
    @discardableResult
    static func rightClick(_ app: SuperExplorerApp, identifier: String) async throws -> [String] {
        let before = try await contextMenu(app)["popups"].int ?? 0
        try await app.rightClick(identifier: identifier)
        try await app.waitUntil("a context menu was built for the click") { ($0.feature("contextmenu")["popups"].int ?? 0) > before }
        return try await contextMenu(app)["lastOutline"].strings
    }

    /// Right-click empty space below the rows.
    @discardableResult
    static func rightClickBackground(_ app: SuperExplorerApp) async throws -> [String] {
        let before = try await contextMenu(app)["popups"].int ?? 0
        try await app.click(x: 560, y: 580, button: .right)
        try await app.waitUntil("a context menu was built for the click") { ($0.feature("contextmenu")["popups"].int ?? 0) > before }
        return try await contextMenu(app)["lastOutline"].strings
    }

    static func appPath(toOpen path: String) -> String? { NSWorkspace.shared.urlForApplication(toOpen: URL(fileURLWithPath: path))?.path }

    static func appName(_ path: String) -> String { FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: "") }

    // MARK: Finder's order and grouping

    @Test("a file's menu is Finder's: Open · Open With, Move to Trash, Get Info · Rename · Duplicate · Make Alias · Quick Look, Copy (⌥ Copy as Pathname) · Share")
    func fileMenu() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let menu = try await Self.rightClick(app, identifier: Self.row(fx, "a.txt"))
            #expect(
                Self.ours(menu) == [
                    "Open", "Open With", "-", "Move to Trash", "-", "Get Info", "Rename", "Duplicate", "Make Alias", "Quick Look “a.txt”", "-", "Copy “a.txt”",
                    "⌥ Copy “a.txt” as Pathname", "Cut “a.txt”", "Share…",
                ], "\(menu)")
            // Move to Trash is in the top block, right under Open — Finder's place for it, not the bottom
            let open = try #require(menu.firstIndex(of: "Open With"))
            let trash = try #require(menu.firstIndex(of: "Move to Trash"))
            #expect(menu[open + 1] == "-" && trash == open + 2)
            // the lines that are not about opening are the system's or the other stories': they carry their symbol
            let described = try await Self.contextMenu(app)["last"].array
            #expect(described.first { $0["title"].string == "Open" }?["hasImage"].bool == true)
            #expect(described.first { $0["title"].string == "Move to Trash" }?["hasImage"].bool == true)
            // the alternate is a real ⌥ alternate item behind Copy
            let copy = try #require(described.firstIndex { $0["title"].string == "Copy “a.txt”" })
            #expect(described[copy + 1]["alternate"].bool == true)
        }
    }

    @Test("a folder: Open · Open in New Tab / Window, Move to Trash, Rename · Duplicate · Make Alias, Copy · Share; no Open With")
    func folderMenu() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let menu = try await Self.rightClick(app, identifier: Self.row(fx, "Alpha"))
            let ours = Self.ours(menu)
            // Open in New Tab / Window (the tabs feature's lines) sit right under Open, in the same block
            #expect(
                ours == [
                    "Open", "Open in New Tab", "Open in New Window", "-", "Move to Trash", "-", "Get Info", "Rename", "Duplicate", "Make Alias",
                    "Quick Look “Alpha”",
                    "-", "Copy “Alpha”", "⌥ Copy “Alpha” as Pathname", "Cut “Alpha”", "Share…", "-", "Open Terminal Here",
                ], "\(menu)")
            #expect(!menu.contains("Open With"), "a folder is opened, not opened with an app")
            // Open does what a double-click does
            #expect(try await app.menu(["Context Menu", "Open"]).performed)
            try await app.waitUntil("Alpha is open") { $0.pane.path == fx.path("Alpha") }
        }
    }

    @Test("Open in New Tab / Window are in the top block for folders only, worded for one or several, and open a real tab")
    func newTabAndWindow() async throws {
        let fx = try Fixture.make(Self.tree.merging(["Beta": .folder]) { a, _ in a })
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            var menu = try await Self.rightClick(app, identifier: Self.row(fx, "Alpha"))
            // right under Open, before the divider — once each (the tabs feature owns the lines and the commands)
            #expect(Array(Self.ours(menu).prefix(4)) == ["Open", "Open in New Tab", "Open in New Window", "-"], "\(menu)")
            #expect(menu.filter { $0.hasPrefix("Open in New") }.count == 2, "\(menu)")
            let described = try await Self.contextMenu(app)["last"].array
            #expect(described.first { $0["title"].string == "Open in New Tab" }?["hasImage"].bool == true)
            // two folders: plural wording
            try await app.click(identifier: Self.row(fx, "Alpha"))
            try await app.click(identifier: Self.row(fx, "Beta"), modifiers: [.cmd])
            try await app.waitUntil("both selected") { Set($0.pane.selectedNames) == ["Alpha", "Beta"] }
            menu = try await Self.rightClick(app, identifier: Self.row(fx, "Beta"))
            #expect(menu.contains("Open in New Tabs") && menu.contains("Open in New Windows"), "\(menu)")
            // a file in the selection takes them away
            try await app.click(identifier: Self.row(fx, "a.txt"), modifiers: [.cmd])
            try await app.waitUntil("a file joined") { $0.pane.selection.count == 3 }
            menu = try await Self.rightClick(app, identifier: Self.row(fx, "a.txt"))
            #expect(!menu.contains { $0.hasPrefix("Open in New") }, "\(menu)")
            // the line opens a real tab on the folder
            try await app.click(identifier: Self.row(fx, "Alpha"))
            try await app.waitUntil("only Alpha is selected") { $0.pane.selectedNames == ["Alpha"] }
            menu = try await Self.rightClick(app, identifier: Self.row(fx, "Alpha"))
            #expect(try await app.menu(["Context Menu", "Open in New Tab"]).performed)
            try await app.waitUntil("Alpha is open in a second tab") { $0.focusedWindow?.tabs.count == 2 }
            #expect(try await app.state().focusedWindow?.tabTitles == [fx.name, "Alpha"])

            // two folders from the first tab: each new tab goes right after the one opened before it, so the tabs keep the selection's
            // order (opened one by one from the first tab, Beta would land before Alpha), and the last one shows
            try await app.key("cmd+shift+[")
            try await app.waitUntil("the first tab shows") { $0.focusedWindow?.activeTab?.index == 0 }
            try await app.click(identifier: Self.row(fx, "Alpha"))
            try await app.click(identifier: Self.row(fx, "Beta"), modifiers: [.cmd])
            try await app.waitUntil("both folders selected") { Set($0.pane.selectedNames) == ["Alpha", "Beta"] }
            _ = try await Self.rightClick(app, identifier: Self.row(fx, "Beta"))
            #expect(try await app.menu(["Context Menu", "Open in New Tabs"]).performed)
            try await app.waitUntil("two more tabs") { $0.focusedWindow?.tabs.count == 4 }
            let window = try #require(try await app.state().focusedWindow)
            #expect(window.tabTitles == [fx.name, "Alpha", "Beta", "Alpha"], "\(window.tabTitles)")
            #expect(window.activeTab?.index == 2, "the last folder of the selection shows")
        }
    }

    @Test("a package is a file that has Show Package Contents; an application has no Open With")
    func packageMenu() async throws {
        let fx = try Fixture.make(Self.tree.merging(["Notes.pages": .folder]) { a, _ in a })
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            var menu = try await Self.rightClick(app, identifier: Self.row(fx, "Foo.app"))
            #expect(Array(Self.ours(menu).prefix(3)) == ["Open", "Show Package Contents", "-"], "\(menu)")
            #expect(!menu.contains("Open With"), "an application is opened, not opened with")
            // Open launches it (recorded, never launched under e2e) …
            #expect(try await app.menu(["Context Menu", "Open"]).performed)
            try await app.waitUntil("the app was asked to open") { $0.opened == [fx.path("Foo.app")] }
            #expect(try await app.state().pane.path == fx.path, "a package is never entered by Open")
            // … and Show Package Contents goes inside
            menu = try await Self.rightClick(app, identifier: Self.row(fx, "Foo.app"))
            #expect(try await app.menu(["Context Menu", "Show Package Contents"]).performed)
            try await app.waitUntil("inside the package") { $0.pane.path == fx.path("Foo.app") }
            try await app.waitUntil("its contents are listed") { $0.pane.visibleNames == ["Contents"] }
            // a document package keeps Open With
            try await app.key("cmd+up")
            try await app.waitUntil("back in the fixture") { $0.pane.path == fx.path }
            menu = try await Self.rightClick(app, identifier: Self.row(fx, "Notes.pages"))
            #expect(menu.contains("Open With") && menu.contains("Show Package Contents"), "\(menu)")
        }
    }

    @Test("the background: New Folder / Text / Markdown, as Icons · List · Columns, Sort By; nothing for a selection")
    func backgroundMenu() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.click(identifier: Self.row(fx, "a.txt"))
            try await app.waitUntil("a.txt is selected") { $0.pane.selectedNames == ["a.txt"] }
            let menu = try await Self.rightClickBackground(app)
            try await app.waitUntil("nothing is selected: the click on empty space clears it") { $0.pane.selection.isEmpty }
            let ours = Self.ours(menu)
            #expect(Array(ours.prefix(4)) == ["New Folder", "New Text File", "New Markdown File", "-"], "\(menu)")
            #expect(ours.contains("as List") && ours.contains("Sort By"), "\(menu)")
            for forSelection in ["Open", "Move to Trash", "Rename", "Duplicate", "Make Alias"] { #expect(!menu.contains(forSelection), "\(forSelection)") }
            #expect(!menu.contains { $0.hasPrefix("Share") })

            // the view modes: the current one ticked, the ones not built yet dimmed (like the toolbar's switch)
            let described = try await Self.contextMenu(app)["last"].array
            let list = try #require(described.first { $0["title"].string == "as List" })
            #expect(list["checked"].bool == true && list["enabled"].bool == true)

            // Sort By ▸ — the sort the pane has is ticked; choosing Size sorts by size, Descending reverses it
            let sortBy = try #require(described.first { $0["title"].string == "Sort By" })
            let sortTitles = sortBy["submenu"].array.map { $0["title"].string ?? "-" }
            #expect(["Name", "Kind", "Date Modified", "Size"].allSatisfy(sortTitles.contains) && sortTitles.suffix(2) == ["Ascending", "Descending"], "\(sortTitles)")
            #expect(sortBy["submenu"].array.first { $0["title"].string == "Name" }?["checked"].bool == true)
            #expect(try await app.menu(["Context Menu", "Sort By", "Size"]).performed)
            try await app.waitUntil("sorted by size") { $0.pane.json["sort"]["key"].string == "size" }
            _ = try await Self.rightClickBackground(app)
            #expect(try await app.menu(["Context Menu", "Sort By", "Descending"]).performed)
            try await app.waitUntil("descending") { $0.pane.json["sort"]["ascending"].bool == false }
        }
    }

    @Test("right-clicking an unselected item selects it first; one of several selected keeps them all")
    func rightClickSelects() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.click(identifier: Self.row(fx, "a.txt"))
            try await app.waitUntil("a.txt is selected") { $0.pane.selectedNames == ["a.txt"] }
            // another item: the selection moves to it, and the menu is about it
            var menu = try await Self.rightClick(app, identifier: Self.row(fx, "b.md"))
            #expect(try await app.state().pane.selectedNames == ["b.md"])
            #expect(menu.contains("Copy “b.md”"), "\(menu)")
            // several selected, right-click one of them: all stay selected and the menu says so
            try await app.click(identifier: Self.row(fx, "a.txt"))
            try await app.click(identifier: Self.row(fx, "b.md"), modifiers: [.cmd])
            try await app.waitUntil("both selected") { Set($0.pane.selectedNames) == ["a.txt", "b.md"] }
            menu = try await Self.rightClick(app, identifier: Self.row(fx, "b.md"))
            #expect(Set(try await app.state().pane.selectedNames) == ["a.txt", "b.md"])
            #expect(menu.contains("Copy 2 Items") && menu.contains("⌥ Copy 2 Items as Pathnames"), "\(menu)")
            #expect(menu.contains("Open With"), "two documents can still be opened with an app")
        }
    }

    // MARK: Open With

    @Test("Open With ▸ lists the apps macOS says, the default first and marked, then the others, then Other…")
    func openWith() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let truthDefault = try #require(Self.appPath(toOpen: fx.path("a.txt")))
            _ = try await Self.rightClick(app, identifier: Self.row(fx, "a.txt"))
            let described = try await Self.contextMenu(app)["last"].array
            let openWith = try #require(described.first { $0["title"].string == "Open With" })
            let sub = openWith["submenu"].array
            let titles = sub.map { $0["separator"].bool == true ? "-" : ($0["title"].string ?? "?") }
            #expect(titles.first == "\(Self.appName(truthDefault)) (default)", "the default app macOS opens a .txt with comes first: \(titles)")
            #expect(titles[1] == "-" && titles.last == "Other…" && titles[titles.count - 2] == "-", "\(titles)")
            let others = Array(titles.dropFirst(2).dropLast(2))
            #expect(!others.contains(Self.appName(truthDefault)), "the default is not listed twice")
            #expect(Set(others).count == others.count, "one entry per app: \(others)")
            #expect(others == others.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, "sorted the way Finder sorts: \(others)")
            #expect(sub.dropLast().dropFirst().allSatisfy { $0["separator"].bool == true || $0["hasImage"].bool == true }, "every app carries its icon")

            // choosing the default opens the file with exactly that app
            #expect(try await app.menu(["Context Menu", "Open With", "\(Self.appName(truthDefault)) (default)"]).performed)
            try await app.waitUntil("opened with the default app") { $0.feature("openwith")["opened"].array.count == 1 }
            let opened = try await app.state().feature("openwith")["opened"].array
            #expect(opened[0]["app"].string == truthDefault && opened[0]["paths"].strings == [fx.path("a.txt")])
            // choosing another one
            if let other = others.first, let otherPath = sub.first(where: { $0["title"].string == other })?["id"].string?.dropFirst("openwith.app:".count) {
                _ = try await Self.rightClick(app, identifier: Self.row(fx, "a.txt"))
                #expect(try await app.menu(["Context Menu", "Open With", other]).performed)
                try await app.waitUntil("opened with the other app") { $0.feature("openwith")["opened"].array.count == 2 }
                #expect(try await app.state().feature("openwith")["opened"].array[1]["app"].string == String(otherPath))
            }
        }
    }

    @Test("Open With a mix of files offers the apps that open all of them; Other… asks for an app in /Applications")
    func openWithSeveralAndOther() async throws {
        let fx = try Fixture.make(Self.tree.merging(["c.png": .data(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))]) { a, _ in a })
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // two files of one kind share their list
            try await app.click(identifier: Self.row(fx, "a.txt"))
            try await app.click(identifier: Self.row(fx, "b.md"), modifiers: [.cmd])
            try await app.waitUntil("both selected") { Set($0.pane.selectedNames) == ["a.txt", "b.md"] }
            _ = try await Self.rightClick(app, identifier: Self.row(fx, "b.md"))
            let both = try #require(try await Self.contextMenu(app)["last"].array.first { $0["title"].string == "Open With" })
            let bothApps = Set(both["submenu"].array.compactMap { $0["id"].string }.filter { $0.hasPrefix("openwith.app:") })
            // … and never an app that can open only one of them: a PNG's default (an image viewer) cannot take the text file
            try await app.click(identifier: Self.row(fx, "c.png"), modifiers: [.cmd])
            try await app.waitUntil("three selected") { Set($0.pane.selectedNames) == ["a.txt", "b.md", "c.png"] }
            _ = try await Self.rightClick(app, identifier: Self.row(fx, "c.png"))
            let mixed = try #require(try await Self.contextMenu(app)["last"].array.first { $0["title"].string == "Open With" })
            let mixedApps = Set(mixed["submenu"].array.compactMap { $0["id"].string }.filter { $0.hasPrefix("openwith.app:") })
            #expect(mixedApps.isSubset(of: bothApps), "an app that opens all three also opens the first two")
            let pngDefault = Self.appPath(toOpen: fx.path("c.png"))
            let txtDefault = Self.appPath(toOpen: fx.path("a.txt"))
            if pngDefault != txtDefault, let pngDefault {
                #expect(!mixed["submenu"].array.contains { $0["title"].string?.hasSuffix("(default)") == true }, "two different defaults: none is marked")
                _ = pngDefault
            }

            // Other… opens a panel in /Applications for these files; Cancel opens nothing
            #expect(try await app.menu(["Context Menu", "Open With", "Other…"]).performed)
            try await app.waitUntil("the panel is up") { $0.feature("openwith")["picker"]["directory"].string == "/Applications" }
            let files = try await app.state().feature("openwith")["picker"]["files"].strings
            #expect(Set(files) == [fx.path("a.txt"), fx.path("b.md"), fx.path("c.png")])
            #expect(try await app.command("openwith.picker.cancel"))
            try await app.waitUntil("the panel is gone") { $0.feature("openwith")["picker"].isNull }
            #expect(try await app.state().feature("openwith")["opened"].array.isEmpty, "cancelling opens nothing")
        }
    }

    // MARK: aliases and symbolic links

    /// A folder with a real folder, a file, symlinks (good and broken) and Finder aliases, built on disk by the test.
    static func linkFixture() throws -> Fixture {
        let fx = try Fixture.make([
            "Real folder": .folder, "Real folder/inner.txt": "inside", "target.txt": "target", "plain.txt": "p", "Elsewhere": .folder,
        ])
        let fm = FileManager.default
        try fm.createSymbolicLink(atPath: fx.path("Folder link"), withDestinationPath: fx.path("Real folder"))
        try fm.createSymbolicLink(atPath: fx.path("File link.txt"), withDestinationPath: fx.path("target.txt"))
        try fm.createSymbolicLink(atPath: fx.path("Broken link"), withDestinationPath: fx.path("nowhere"))
        for (name, target) in [("Folder alias", "Real folder"), ("File alias.txt", "target.txt")] {
            let data = try URL(fileURLWithPath: fx.path(target)).bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
            try URL.writeBookmarkData(data, to: URL(fileURLWithPath: fx.path(name)))
        }
        return fx
    }

    @Test("aliases and symbolic links read “Alias”; opening one opens what it points at; a broken one says so")
    func aliasesResolve() async throws {
        let fx = try Self.linkFixture()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // Kind says Alias for symlinks and Finder aliases alike, to a folder or a file
            let els = try await app.elements()
            for name in ["Folder link", "File link.txt", "Broken link", "Folder alias", "File alias.txt"] {
                #expect(els.cells(ofRow: Self.row(fx, name)).contains("Alias"), "\(name): \(els.cells(ofRow: Self.row(fx, name)))")
            }
            #expect(els.cells(ofRow: Self.row(fx, "Real folder")).contains("Folder"))
            #expect(!els.cells(ofRow: Self.row(fx, "plain.txt")).contains("Alias"))

            // a link to a folder goes to the folder; so does a Finder alias
            try await app.doubleClick(identifier: Self.row(fx, "Folder link"))
            try await app.waitUntil("the original folder is open") { $0.pane.path == fx.path("Real folder") }
            try await app.key("cmd+up")
            try await app.waitUntil("back") { $0.pane.path == fx.path }
            try await app.doubleClick(identifier: Self.row(fx, "Folder alias"))
            try await app.waitUntil("the alias leads to the original too") { $0.pane.path == fx.path("Real folder") && $0.pane.visibleNames == ["inner.txt"] }
            try await app.key("cmd+up")
            try await app.waitUntil("back again") { $0.pane.path == fx.path }

            // a link to a file opens the file it points at
            try await app.doubleClick(identifier: Self.row(fx, "File link.txt"))
            try await app.waitUntil("the original file was opened") { $0.opened == [fx.path("target.txt")] }
            try await app.doubleClick(identifier: Self.row(fx, "File alias.txt"))
            try await app.waitUntil("the original again, through the alias") { $0.opened == [fx.path("target.txt"), fx.path("target.txt")] }

            // a broken link says so in plain words
            try await app.doubleClick(identifier: Self.row(fx, "Broken link"))
            try await app.waitUntil("an alert explains") { $0.feature("fileops")["alert"]["title"].string?.contains("can’t be opened because the original item can’t be found") == true }
            let alert = try await app.state().feature("fileops")["alert"]
            #expect(alert["title"].string == "The alias “Broken link” can’t be opened because the original item can’t be found.")
            #expect(try await app.command("fileops.alert.button-1"))
            try await app.waitUntil("dismissed") { $0.feature("fileops")["alert"].isNull }
            #expect(try await app.state().pane.path == fx.path, "nothing was entered")
        }
    }

    @Test("a link's menu has Show Original (⌘R) after Make Alias, which goes to the original and selects it; no Open With")
    func showOriginal() async throws {
        let fx = try Self.linkFixture()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let menu = try await Self.rightClick(app, identifier: Self.row(fx, "File link.txt"))
            let ours = Self.ours(menu)
            #expect(Array(ours.prefix(3)) == ["Open", "-", "Move to Trash"], "\(menu)")
            #expect(!menu.contains("Open With"), "the original is what would open, not the link")
            // Finder's place: right after Make Alias, before Quick Look
            let makeAlias = try #require(ours.firstIndex(of: "Make Alias"), "\(menu)")
            #expect(Array(ours[makeAlias...].prefix(3)) == ["Make Alias", "Show Original", "Quick Look “File link.txt”"], "\(menu)")
            // ⌘R, from the File menu too
            let item = try await app.menu(["File", "Show Original"], perform: false)
            #expect(item.found && item.enabled)
            try await app.doubleClick(identifier: Self.row(fx, "Real folder"))
            try await app.waitUntil("inside the folder") { $0.pane.path == fx.path("Real folder") }
            try await app.key("cmd+up")
            try await app.waitUntil("up") { $0.pane.path == fx.path }
            try await app.click(identifier: Self.row(fx, "Folder alias"))
            try await app.waitUntil("the alias is selected") { $0.pane.selectedNames == ["Folder alias"] }
            try await app.key("cmd+r")
            try await app.waitUntil("the original is shown, selected, in its own folder") { $0.pane.path == fx.path && $0.pane.selectedNames == ["Real folder"] }
            // a plain file has no Show Original
            try await app.click(identifier: Self.row(fx, "plain.txt"))
            try await app.waitUntil("plain selected") { $0.pane.selectedNames == ["plain.txt"] }
            #expect(try await app.menu(["File", "Show Original"], perform: false).enabled == false)
        }
    }

    @Test("Make Alias (the menu line and ⌃⌘A) puts a Finder alias next to the item, selected, that opens the original")
    func makeAlias() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let menu = try await Self.rightClick(app, identifier: Self.row(fx, "a.txt"))
            // Finder's place: after Duplicate, in the Rename block
            let duplicate = try #require(menu.firstIndex(of: "Duplicate"))
            #expect(menu[duplicate + 1] == "Make Alias", "\(menu)")
            #expect(try await app.menu(["Context Menu", "Make Alias"]).performed)
            try await app.waitUntil("the alias is there, selected") { $0.pane.selectedNames == ["a.txt alias"] }
            #expect(try await app.elements().cells(ofRow: Self.row(fx, "a.txt alias")).contains("Alias"))
            // it is a real alias: opening it opens the original
            try await app.doubleClick(identifier: Self.row(fx, "a.txt alias"))
            try await app.waitUntil("the original was opened") { $0.opened == [fx.path("a.txt")] }
            // File ▸ Make Alias, ⌃⌘A — a folder this time; a second alias of the same item never replaces the first
            #expect(try await app.menu(["File", "Make Alias"], perform: false).found)
            for expected in ["Alpha alias", "Alpha alias 2"] {
                try await app.click(identifier: Self.row(fx, "Alpha"))
                try await app.waitUntil("Alpha selected") { $0.pane.selectedNames == ["Alpha"] }
                try await app.key("ctrl+cmd+a")
                try await app.waitUntil("\(expected) is there, selected") { $0.pane.selectedNames == [expected] }
            }
            try await app.doubleClick(identifier: Self.row(fx, "Alpha alias"))
            try await app.waitUntil("the folder alias leads into the folder") { $0.pane.path == fx.path("Alpha") }
        }
    }

    // MARK: Copy as Pathname, Share, Services

    @Test("⌥ Copy as Pathname puts the paths on the clipboard as text — from the menu and from ⌥⌘C")
    func copyAsPathname() async throws {
        let fx = try Fixture.make(Self.tree)
        let name = "se.test.\(UUID().uuidString.prefix(8))"
        defer { fx.delete() }
        // opened by name where it is used, as Finder would: a pasteboard is not Sendable
        @Sendable func pasteboard() -> NSPasteboard { NSPasteboard(name: NSPasteboard.Name(name)) }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_PASTEBOARD": name]) { app in
            try await app.click(identifier: Self.row(fx, "a.txt"))
            try await app.click(identifier: Self.row(fx, "b.md"), modifiers: [.cmd])
            try await app.waitUntil("both selected") { Set($0.pane.selectedNames) == ["a.txt", "b.md"] }
            _ = try await Self.rightClick(app, identifier: Self.row(fx, "b.md"))
            #expect(try await app.menu(["Context Menu", "Copy 2 Items as Pathnames"]).performed)
            try await app.waitUntil("the text is on the clipboard") { _ in pasteboard().string(forType: .string) != nil }
            #expect(pasteboard().string(forType: .string) == "\(fx.path("a.txt"))\n\(fx.path("b.md"))")

            // the Edit menu has it as the ⌥ alternate of Copy, ⌥⌘C
            let alternate = try await app.menu(["Edit", "Copy as Pathname"], perform: false)
            #expect(alternate.found && alternate.enabled, "Edit ▸ Copy as Pathname exists and follows the selection")
            pasteboard().clearContents()
            try await app.click(identifier: Self.row(fx, "Alpha"))
            try await app.waitUntil("Alpha selected") { $0.pane.selectedNames == ["Alpha"] }
            try await app.key("cmd+opt+c")
            try await app.waitUntil("Alpha's path is on the clipboard") { _ in pasteboard().string(forType: .string) == fx.path("Alpha") }
        }
    }

    @Test("Share ▸ is the system's item; for Services the window supplies the selected files and the system appends them itself")
    func shareAndServices() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            var state = try await Self.contextMenu(app)
            #expect(state["servicesRequestor"].bool == false, "nothing selected: no service has anything to work on")
            _ = try await Self.rightClick(app, identifier: Self.row(fx, "a.txt"))
            state = try await Self.contextMenu(app)
            let described = state["last"].array
            let share = try #require(described.first { $0["title"].string?.hasPrefix("Share") == true })
            #expect(share["hasImage"].bool == true, "Share carries its icon")
            // no hand-made Services line: AppKit appends the services that apply when the menu opens (a made-up submenu stays empty)
            #expect(!state["lastOutline"].strings.contains("Services"), "\(state["lastOutline"].strings)")
            // Finder's last line of ours — before blocks other stories add after it (T1's Tags ▸, DS1's Add to Drop Stack), which
            // `ours` leaves out
            #expect(Self.ours(state["lastOutline"].strings).last?.hasPrefix("Share") == true, "\(state["lastOutline"].strings)")
            // the window answers a service's request for the selected files, in both pasteboard types
            #expect(state["servicesRequestor"].bool == true)
            #expect(try await app.command("contextmenu.services.probe"))
            let probe = try await Self.contextMenu(app)["servicesProbe"]
            #expect(probe["fileURL"].strings == [fx.path("a.txt")] && probe["filenames"].strings == [fx.path("a.txt")], "\(probe)")
        }
    }

    @Test("the real popup: the menu opens for a moment with our lines in it (the system asks the window for the files meanwhile) and closes")
    func realPopup() async throws {
        let fx = try Fixture.make(["Invoices": .folder, "budget.xlsx": .sized(42_000), "notes.md": .sized(6_000), "readme.txt": .sized(900)])
        defer { fx.delete() }
        // the picture of the open menu (its own window, taken by the app): what the system draws and appends is only visible there
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let picture = root.appendingPathComponent("docs/screenshots/C1-context-menu-popup.png").path
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_POPUP_CAPTURE": picture]) { app in
            try await app.click(identifier: Self.row(fx, "notes.md"))
            try await app.waitUntil("selected") { $0.pane.selectedNames == ["notes.md"] }
            #expect(try await app.command("contextmenu.popup-probe"))
            let probe = try await Self.contextMenu(app)["popupProbe"]
            #expect(Array(probe["outline"].strings.prefix(4)) == ["Open", "Open With", "-", "Move to Trash"], "\(probe)")
            // the app is still there and answers: the system's calls into the window while the menu was up did not trip anything
            #expect(try await app.state().pane.selectedNames == ["notes.md"])
        }
    }

    // MARK: screenshots

    @Test("screenshot: a folder with aliases and symbolic links (arrow badge, Kind “Alias”), a file selected — light and dark", arguments: [Appearance.light, Appearance.dark])
    func screenshot(appearance: Appearance) async throws {
        let fx = try Fixture.make([
            "Invoices": .folder, "Photos": .folder, "Archive": .folder, "budget.xlsx": .sized(42_000), "invoice-2026-11.pdf": .sized(184_000),
            "notes.md": .sized(6_000), "readme.txt": .sized(900),
        ])
        defer { fx.delete() }
        let fm = FileManager.default
        try fm.createSymbolicLink(atPath: fx.path("Invoices (link)"), withDestinationPath: fx.path("Invoices"))
        try fm.createSymbolicLink(atPath: fx.path("Latest invoice.pdf"), withDestinationPath: fx.path("invoice-2026-11.pdf"))
        let data = try URL(fileURLWithPath: fx.path("Photos")).bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
        try URL.writeBookmarkData(data, to: URL(fileURLWithPath: fx.path("Photos alias")))
        try await SuperExplorerApp.withApp(startPath: fx.path, appearance: appearance) { app in
            try await app.click(identifier: Self.row(fx, "notes.md"))
            try await app.waitUntil("selected") { $0.pane.selectedNames == ["notes.md"] }
            // the right-click that built the menu the other tests read (the popup itself is modal and, drawn by the system, not part of a
            // window picture: the menu is checked through its items, see above)
            let menu = try await Self.rightClick(app, identifier: Self.row(fx, "notes.md"))
            #expect(menu.first == "Open")
            try await app.screenshot(appearance == .dark ? "C1-context-menu-dark" : "C1-context-menu")
        }
    }
}
