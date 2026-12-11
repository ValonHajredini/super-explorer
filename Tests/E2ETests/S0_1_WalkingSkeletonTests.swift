import E2EKit
import ImageIO
import Foundation
import Testing

/// S0.1 — Open Super Explorer and browse your folders. Every test launches the real `dist/Super Explorer.app` on a fixture
/// (`SE_HOME` = a fixture too, so no real folder of the developer is ever shown) and drives it through the in-process
/// test driver: real mouse / key events, the real menu bar, the real accessibility tree.
@Suite("S0.1 · Open Super Explorer and browse your folders")
struct S0_1_WalkingSkeletonTests {
    /// Finder order puts folders among files: Alpha, Beta, budget.xlsx, Foo.app, invoice…, notes.md.
    static let tree: [String: Fixture.Node] = [
        "Alpha": .folder,
        "Alpha/inside.txt": "inside",
        "Beta": .folder,
        "Foo.app": .folder,
        "budget.xlsx": .sized(42_000),
        "invoice-2026-11.pdf": .sized(184_000),
        "notes.md": .sized(6_000),
        ".secret": "hidden",
    ]
    static let visibleNames = ["Alpha", "Beta", "budget.xlsx", "Foo.app", "invoice-2026-11.pdf", "notes.md"]

    static func entry(_ fx: Fixture, _ name: String) -> String { "entry:\(fx.path(name))" }

    // MARK: the window

    /// A size the way the system words it (the app and this process share the user's region).
    static func size(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: bytes)
    }

    @Test("launches into one window like the Main artboard")
    func windowMatchesTheArtboard() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            let state = try await app.state()
            #expect(state.windows.count == 1)
            let window = try #require(state.focusedWindow)
            #expect(window.tabs.count == 1 && window.tabs[0].panes.count == 1)
            #expect(window.title == fx.name, "the folder name is the title")
            #expect(state.pane.path == fx.path && state.pane.viewMode == "list")
            #expect(state.pane.visibleNames == Self.visibleNames)

            try await app.waitForElement("the last row") { $0.identifier == Self.entry(fx, "notes.md") }
            let els = try await app.elements()

            // toolbar: back / forward / up, and the view switch placeholder
            #expect(els.with(identifier: "toolbar.go.back")?.enabled == false, "nothing to go back to yet")
            #expect(els.with(identifier: "toolbar.go.forward")?.enabled == false)
            #expect(els.with(identifier: "toolbar.go.enclosing")?.enabled == true)
            let switchLabels = els.filter { $0.role == "AXRadioButton" }.map(\.label)
            #expect(switchLabels == ["Icons", "List", "Columns"])
            #expect(els.first { $0.role == "AXRadioButton" && $0.label == "List" }?.value == "1", "List is the selected view")

            // sidebar: Favorites with the fixture home as Home, in order
            let favorites = Array(els.identifiers(withPrefix: "sidebar:").prefix(5))  // the Favorites section comes first; Locations follows (SB1)
            #expect(
                favorites == [
                    "sidebar:\(home.path)", "sidebar:\(home.path("Desktop"))", "sidebar:\(home.path("Documents"))",
                    "sidebar:\(home.path("Downloads"))", "sidebar:/Applications",
                ])
            let titles = favorites.compactMap { els.with(identifier: $0)?.text }
            #expect(titles == [home.name, "Desktop", "Documents", "Downloads", "Applications"])

            // list: columns, real rows
            #expect(els.filter { $0.role == "AXColumnHeader" }.map(\.label) == ["Name", "Date Modified", "Kind", "Size"])
            #expect(els.identifiers(withPrefix: "entry:").count == Self.visibleNames.count)
            let alpha = els.cells(ofRow: Self.entry(fx, "Alpha"))
            #expect(alpha.first == "Alpha" && alpha.contains("Folder") && alpha.last == "--", "folders show the placeholder size: \(alpha)")
            let invoice = els.cells(ofRow: Self.entry(fx, "invoice-2026-11.pdf"))
            #expect(invoice.count == 4, "four cells: \(invoice)")
            #expect(invoice.first == "invoice-2026-11.pdf" && invoice.last == Self.size(184_000), "\(invoice)")
            #expect(invoice.dropFirst().first?.hasPrefix("Today at ") == true, "Date Modified reads like Finder's (Today at …): \(invoice)")
            #expect(els.cells(ofRow: Self.entry(fx, "budget.xlsx")).last == Self.size(42_000))

            // status bar
            #expect(els.text(identifier: "status.item-count") == "6 items")
            #expect(els.with(identifier: "status.selection") == nil, "no selection, no '… selected'")
        }
    }

    @Test("every feature is found by the loader and registers through the registry")
    func featuresAreDiscoveredNotHardCoded() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let state = try await app.state()
            for feature in ["Favorites", "ItemCount", "Navigation", "ListView", "ViewSwitch", "ShowHidden"] {
                #expect(state.featureClasses.contains("SuperExplorer.\(feature)Feature"), "missing \(feature)Feature in \(state.featureClasses)")
            }
            for command in ["go.back", "go.forward", "go.enclosing", "file.open", "go.home", "view.toggle-hidden"] {
                #expect(state.commandIDs.contains(command), "command \(command) is not registered")
            }
        }
    }

    // MARK: opening things

    @Test("double-click, ⌘O and ⌘↓ open a folder; a file opens in its default app")
    func opening() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // double-click
            try await app.doubleClick(identifier: Self.entry(fx, "Alpha"))
            try await app.waitUntil("Alpha opens") { $0.pane.path == fx.path("Alpha") }
            #expect(try await app.state().pane.visibleNames == ["inside.txt"])
            try await app.menu(["Go", "Enclosing Folder"])
            try await app.waitUntil("back in the fixture") { $0.pane.path == fx.path }

            // select + ⌘O (Return renames since F1 — Finder's way; the rename itself is tested in F1_FileOpsTests)
            try await app.click(identifier: Self.entry(fx, "Beta"))
            try await app.waitUntil("Beta selected") { $0.pane.selectedNames == ["Beta"] }
            try await app.key("cmd+o")
            try await app.waitUntil("⌘O opens Beta") { $0.pane.path == fx.path("Beta") }
            try await app.key("cmd+up")
            try await app.waitUntil("up again") { $0.pane.path == fx.path }

            // select + ⌘↓
            try await app.click(identifier: Self.entry(fx, "Alpha"))
            try await app.key("cmd+down")
            try await app.waitUntil("⌘↓ opens Alpha") { $0.pane.path == fx.path("Alpha") }
            try await app.key("cmd+up")
            try await app.waitUntil("up again") { $0.pane.path == fx.path }

            // a file goes to the default app (nothing is launched under e2e: the request is recorded)
            try await app.doubleClick(identifier: Self.entry(fx, "notes.md"))
            try await app.waitUntil("notes.md is handed to the default app") { $0.opened.contains(fx.path("notes.md")) }
            #expect(try await app.state().pane.path == fx.path, "a file is not entered")
        }
    }

    @Test("Up selects the folder you came from; Back and Forward walk the history")
    func upBackForward() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.doubleClick(identifier: Self.entry(fx, "Alpha"))
            try await app.waitUntil("in Alpha") { $0.pane.path == fx.path("Alpha") }
            #expect(try await app.state().pane.canGoBack)

            // ⌘↑ goes up and leaves Alpha selected
            try await app.key("cmd+up")
            try await app.waitUntil("up from Alpha") { $0.pane.path == fx.path && $0.pane.selectedNames == ["Alpha"] }
            let rowSelected = try await app.element(identifier: Self.entry(fx, "Alpha"))?.selected
            #expect(rowSelected == true, "the row is drawn selected, not just recorded as selected")

            // toolbar Back → Alpha, toolbar Forward → the fixture again
            try await app.click(identifier: "toolbar.go.back")
            try await app.waitUntil("back to Alpha") { $0.pane.path == fx.path("Alpha") }
            #expect(try await app.element(identifier: "toolbar.go.forward")?.enabled == true)
            try await app.click(identifier: "toolbar.go.forward")
            try await app.waitUntil("forward to the fixture") { $0.pane.path == fx.path }

            // the same with ⌘[ and ⌘]
            try await app.key("cmd+[")
            try await app.waitUntil("⌘[") { $0.pane.path == fx.path("Alpha") }
            try await app.key("cmd+]")
            try await app.waitUntil("⌘]") { $0.pane.path == fx.path }
            #expect(try await app.element(identifier: "toolbar.go.forward")?.enabled == false, "nothing ahead any more")

            // the toolbar's Up button
            try await app.click(identifier: "toolbar.go.enclosing")
            try await app.waitUntil("toolbar Up") { $0.pane.path == (fx.path as NSString).deletingLastPathComponent }
            #expect(try await app.state().pane.selectedNames == [fx.name])
        }
    }

    @Test("sidebar Favorites navigate and the current one is highlighted")
    func sidebarNavigates() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome(["Documents/report.txt": "r", "Projects": .folder])
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            try await app.click(identifier: "sidebar:\(home.path("Documents"))")
            try await app.waitUntil("Documents opens") { $0.pane.path == home.path("Documents") }
            #expect(try await app.state().pane.visibleNames == ["report.txt"])
            try await app.waitForText(identifier: "status.item-count", equals: "1 item")

            // the highlighted row is the one the pane is in
            func highlighted() async throws -> [String] {
                let els = try await app.elements()
                // the selected AXRow of the sidebar outline holds the row's text node
                let outline = els.firstIndex { $0.role == "AXOutline" }.map { Array(els[$0...]) } ?? []
                var result: [String] = []
                for (i, e) in outline.enumerated() where e.role == "AXRow" && e.selected {
                    if let text = outline[(i + 1)...].first(where: { $0.identifier.hasPrefix("sidebar:") }) { result.append(text.identifier) }
                }
                return result
            }
            #expect(try await highlighted() == ["sidebar:\(home.path("Documents"))"])

            try await app.click(identifier: "sidebar:\(home.path)")
            try await app.waitUntil("Home opens") { $0.pane.path == home.path }
            #expect(try await app.state().pane.visibleNames == ["Desktop", "Documents", "Downloads", "Projects"])
            #expect(try await highlighted() == ["sidebar:\(home.path)"])

            try await app.click(identifier: "sidebar:\(home.path("Downloads"))")
            try await app.waitUntil("Downloads opens") { $0.pane.path == home.path("Downloads") }
            try await app.waitForText(identifier: "status.item-count", equals: "0 items")

            // away from every Favorite nothing is highlighted
            try await app.key("cmd+up")
            try await app.waitUntil("up to home") { $0.pane.path == home.path }
            try await app.click(identifier: Self.entry(home, "Projects"), count: 2)
            try await app.waitUntil("Projects opens") { $0.pane.path == home.path("Projects") }
            #expect(try await highlighted().isEmpty)
        }
    }

    // MARK: the list follows the disk

    @Test("a change made while the folder's watcher is still starting is not lost")
    func changeDuringWatcherStartup() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        // the FSEvents stream starts 1.5 s late (an e2e-only seam): for that long a change makes no event at all
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_WATCH_START_DELAY_MS": "1500"]) { app in
            try await app.waitUntil("initial listing") { $0.pane.visibleNames == Self.visibleNames }
            try fx.write("made-while-blind.txt", "x")
            // no event can ever come for it; the listing's own check of the folder's stamp (≈ 0.5 s after its first
            // listing) finds it
            try await app.waitUntil(timeout: 4, "the file made while the watcher was blind appears") {
                $0.pane.visibleNames.contains("made-while-blind.txt")
            }
        }
    }

    @Test("the list updates by itself when files are created, renamed or deleted elsewhere")
    func liveUpdates() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.waitUntil("initial listing") { $0.pane.visibleNames == Self.visibleNames }

            // created by "another app" (this test process): no action in the UI
            let created = Date()
            try fx.write("fresh-file.txt", "hello")
            try await app.waitUntil(timeout: 3, "the new file appears") { $0.pane.visibleNames.contains("fresh-file.txt") }
            let latency = Date().timeIntervalSince(created)
            print("S0.1 live update latency (create): \(String(format: "%.2f", latency)) s")
            #expect(latency < 1.5, "FSEvents are coalesced at 150 ms; this took \(latency) s")
            try await app.waitForText(identifier: "status.item-count", equals: "7 items")
            let cells = try await app.elements().cells(ofRow: Self.entry(fx, "fresh-file.txt"))
            #expect(cells.first == "fresh-file.txt" && cells.last == Self.size(5), "\(cells)")

            // renamed
            try fx.rename("fresh-file.txt", to: "renamed.txt")
            try await app.waitUntil(timeout: 3, "the rename shows") {
                $0.pane.visibleNames.contains("renamed.txt") && !$0.pane.visibleNames.contains("fresh-file.txt")
            }

            // grows: the size column follows a write
            try fx.write("renamed.txt", "hello, world")
            try await waitForCell(app, row: Self.entry(fx, "renamed.txt"), last: Self.size(12))

            // deleted
            try fx.remove("renamed.txt")
            try await app.waitUntil(timeout: 3, "the file disappears") { !$0.pane.visibleNames.contains("renamed.txt") }
            try await app.waitForText(identifier: "status.item-count", equals: "6 items")

            // a selected file that is deleted drops out of the selection
            try await app.click(identifier: Self.entry(fx, "notes.md"))
            try await app.waitUntil("notes.md selected") { $0.pane.selectedNames == ["notes.md"] }
            try fx.remove("notes.md")
            try await app.waitUntil(timeout: 3, "the deleted file leaves the selection") {
                !$0.pane.visibleNames.contains("notes.md") && $0.pane.selection.isEmpty
            }

            // a folder shown in another place is watched too: changes inside Alpha show once we are in it
            try await app.doubleClick(identifier: Self.entry(fx, "Alpha"))
            try await app.waitUntil("in Alpha") { $0.pane.path == fx.path("Alpha") }
            try fx.write("Alpha/second.txt", "2")
            try await app.waitUntil(timeout: 3, "a file created in the shown subfolder") { $0.pane.visibleNames.contains("second.txt") }
        }
    }

    private func waitForCell(_ app: SuperExplorerApp, row: String, last expected: String) async throws {
        let deadline = Date().addingTimeInterval(3)
        var seen: [String] = []
        while Date() < deadline {
            seen = try await app.elements().cells(ofRow: row)
            if seen.last == expected { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("the row \(row) never showed \(expected); last cells \(seen)")
    }

    // MARK: hidden files and packages

    @Test("hidden files are hidden until asked for; packages are files")
    func hiddenAndPackages() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let state = try await app.state()
            #expect(!state.pane.visibleNames.contains(".secret"))
            #expect(state.pane.showHidden == false)

            // View ▸ Show Hidden Files toggles it (and shows its checkmark)
            let before = try await app.menu(["View", "Show Hidden Files"], perform: false)
            #expect(before.enabled && !before.checked)
            try await app.menu(["View", "Show Hidden Files"])
            try await app.waitUntil("hidden files show") { $0.pane.visibleNames.contains(".secret") && $0.pane.showHidden }
            #expect(try await app.menu(["View", "Show Hidden Files"], perform: false).checked)
            try await app.key("cmd+shift+.")
            try await app.waitUntil("⇧⌘. hides them again") { !$0.pane.visibleNames.contains(".secret") }

            // Foo.app is a package: listed with the files, kind Application, no size, opens instead of being entered
            let cells = try await app.elements().cells(ofRow: Self.entry(fx, "Foo.app"))
            #expect(cells.first == "Foo.app" && cells.contains("Application") && cells.last == "--", "\(cells)")
            try await app.doubleClick(identifier: Self.entry(fx, "Foo.app"))
            try await app.waitUntil("the package is handed to NSWorkspace") { $0.opened.contains(fx.path("Foo.app")) }
            let after = try await app.state()
            #expect(after.pane.path == fx.path, "a package is never entered: \(after.pane.path)")
            #expect(after.pane.canGoBack == false)
        }
    }

    // MARK: status bar and selection

    @Test("the status bar counts items and selected items; click, ⌘-click, ⇧-click and arrows select")
    func statusBarAndSelection() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.waitForText(identifier: "status.item-count", equals: "6 items")

            try await app.click(identifier: Self.entry(fx, "Beta"))
            try await app.waitUntil("click selects") { $0.pane.selectedNames == ["Beta"] }
            try await app.waitForText(identifier: "status.selection", equals: "1 selected")

            try await app.click(identifier: Self.entry(fx, "notes.md"), modifiers: [.cmd])
            try await app.waitUntil("⌘-click adds") { Set($0.pane.selectedNames) == ["Beta", "notes.md"] }
            try await app.waitForText(identifier: "status.selection", equals: "2 selected")

            try await app.click(identifier: Self.entry(fx, "Alpha"))
            try await app.click(identifier: Self.entry(fx, "Foo.app"), modifiers: [.shift])
            try await app.waitUntil("⇧-click selects a range") { Set($0.pane.selectedNames) == ["Alpha", "Beta", "budget.xlsx", "Foo.app"] }
            try await app.waitForText(identifier: "status.selection", equals: "4 selected")

            // arrows move the selection
            try await app.click(identifier: Self.entry(fx, "Beta"))
            try await app.key("down")
            try await app.waitUntil("↓ moves to the next row") { $0.pane.selectedNames == ["budget.xlsx"] }
            try await app.key("up")
            try await app.key("up")
            try await app.waitUntil("↑↑ moves to the first row") { $0.pane.selectedNames == ["Alpha"] }

            // ⌘A selects everything the list shows
            try await app.key("cmd+a")
            try await app.waitUntil("⌘A") { Set($0.pane.selectedNames) == Set(Self.visibleNames) }
            try await app.waitForText(identifier: "status.selection", equals: "6 selected")

            // clicking the empty space below the rows clears the selection
            let list = try #require(try await app.element(identifier: "list"))
            try await app.click(x: list.frame.midX, y: list.frame.maxY - 40)
            try await app.waitUntil("empty click clears") { $0.pane.selection.isEmpty }
            let els = try await app.elements()
            #expect(els.with(identifier: "status.selection") == nil)
        }
    }

    @Test("the menu bar is built from the registered commands and validates them")
    func menuBar() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome(["Documents/report.txt": "r"])
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            // the standard Apple menu bar, with Finder's shortcuts
            let state = try await app.state()
            #expect(state.mainMenu.map(\.title) == ["Super Explorer", "File", "Edit", "View", "Go", "Window", "Help"])
            let appMenu = try #require(state.menu("Super Explorer"))
            for title in ["About Super Explorer", "Settings…", "Services", "Hide Super Explorer", "Hide Others", "Show All", "Quit Super Explorer"] {
                #expect(appMenu.item(title) != nil, "App menu has \(title)")
            }
            #expect(appMenu.item("Settings…")?.key == "cmd+,")
            #expect(appMenu.item("Hide Super Explorer")?.key == "cmd+h" && appMenu.item("Hide Others")?.key == "opt+cmd+h")
            #expect(appMenu.item("Quit Super Explorer")?.key == "cmd+q")
            let edit = try #require(state.menu("Edit"))
            #expect(edit.item("Undo")?.key == "cmd+z" && edit.item("Redo")?.key == "shift+cmd+z")
            #expect(edit.item("Cut")?.key == "cmd+x" && edit.item("Copy")?.key == "cmd+c" && edit.item("Paste")?.key == "cmd+v")
            #expect(edit.item("Select All")?.key == "cmd+a")
            let view = try #require(state.menu("View"))
            #expect(view.item("Show Hidden Files")?.key == "shift+cmd+.")
            #expect(view.item("Hide Sidebar")?.key == "ctrl+cmd+s")
            // AppKit owns this item and its shortcut (Globe-F, ⌃⌘F as the alternate): one visible item, whatever its key
            #expect(view.items.filter { $0.title == "Enter Full Screen" }.count == 1, "one Enter Full Screen, not AppKit's alternates too")
            let go = try #require(state.menu("Go"))
            let goKeys = Dictionary(uniqueKeysWithValues: go.items.filter { !$0.isSeparator }.map { ($0.title, $0.key) })
            #expect(goKeys["Back"] == "cmd+[" && goKeys["Forward"] == "cmd+]" && goKeys["Enclosing Folder"] == "cmd+up")
            #expect(goKeys["Home"] == "shift+cmd+h" && goKeys["Desktop"] == "shift+cmd+d" && goKeys["Documents"] == "shift+cmd+o")
            #expect(goKeys["Downloads"] == "opt+cmd+l" && goKeys["Applications"] == "shift+cmd+a")
            #expect(state.menu("File")?.item("Close Window")?.key == "cmd+w")
            #expect(state.windowsMenuIsSystemOne && state.helpMenuIsSystemOne && state.servicesMenuIsSet, "system-managed Window / Help / Services menus")

            // View ▸ Hide Sidebar (⌃⌘S) is the split view's own toggle; its title follows the state
            #expect(try await app.state().focusedWindow?.sidebarCollapsed == false)
            try await app.menu(["View", "Hide Sidebar"])
            try await app.waitUntil("the sidebar collapses") { $0.focusedWindow?.sidebarCollapsed == true }
            #expect(try await app.menu(["View", "Show Sidebar"], perform: false).found, "the item now reads Show Sidebar")
            try await app.key("ctrl+cmd+s")
            try await app.waitUntil("⌃⌘S brings it back") { $0.focusedWindow?.sidebarCollapsed == false }

            // App menu ▸ Settings… (⌘,) opens the Settings window
            try await app.menu(["Super Explorer", "Settings…"])
            try await app.waitUntil("the Settings window opens") { $0.otherWindows.contains("Settings") }

            // dimmed while they have nothing to do
            var back = try await app.menu(["Go", "Back"], perform: false)
            #expect(back.found && !back.enabled, "Back is dimmed at the start")
            #expect(try await app.menu(["Go", "Forward"], perform: false).enabled == false)
            #expect(try await app.menu(["File", "Open"], perform: false).enabled == false, "Open needs a selection")
            #expect(try await app.menu(["Go", "Enclosing Folder"], perform: false).enabled)

            // they wake up with the selection / history
            try await app.click(identifier: Self.entry(fx, "Beta"))
            try await app.waitUntil("Beta selected") { $0.pane.selectedNames == ["Beta"] }
            #expect(try await app.menu(["File", "Open"], perform: false).enabled)
            try await app.menu(["File", "Open"])
            try await app.waitUntil("File ▸ Open enters Beta") { $0.pane.path == fx.path("Beta") }
            back = try await app.menu(["Go", "Back"], perform: false)
            #expect(back.enabled)
            try await app.menu(["Go", "Back"])
            try await app.waitUntil("Go ▸ Back") { $0.pane.path == fx.path }

            // the Go menu has the Favorites too
            try await app.menu(["Go", "Documents"])
            try await app.waitUntil("Go ▸ Documents") { $0.pane.path == home.path("Documents") }
            try await app.key("cmd+shift+h")
            try await app.waitUntil("⇧⌘H goes Home") { $0.pane.path == home.path }

            // a command can also be run by id
            #expect(try await app.command("go.back"))
            try await app.waitUntil("command go.back") { $0.pane.path == home.path("Documents") }
        }
    }

    // MARK: native window behaviour

    @Test("the app is linked against the macOS 26+ SDK (or macOS runs it without Liquid Glass)")
    func builtForLiquidGlass() throws {
        let sdk = try #require(SuperExplorerApp.builtAgainstSDK(), "cannot read LC_BUILD_VERSION of the app binary")
        #expect(sdk.major >= 26, "the binary is stamped sdk \(sdk.major).\(sdk.minor): macOS runs it in compatibility mode, without Liquid Glass")
    }

    @Test("the window is a standard macOS window: customisable toolbar, tab group, restoration and frame autosave off in tests")
    func nativeWindowBehaviour() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let window = try #require(try await app.state().focusedWindow)
            #expect(window.toolbarCustomizable, "right-click the toolbar ▸ Customize Toolbar…")
            #expect(window.tabbingIdentifier == "app.superexplorer.browser", "windows can join one native tab group (N2)")
            // an e2e app starts clean: it neither restores windows nor touches the developer's saved state
            #expect(!window.isRestorable && window.frameAutosaveName == "")
        }
    }

    @Test("quit and relaunch: the window comes back in the folder it was showing")
    func restoration() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        // AppKit keeps the saved window state per bundle id in a system-managed place this test cannot reach: it leaves it clean
        // by closing its window before the last quit (a state with no windows restores nothing)
        // start clean: a run that crashed half-way may have left a saved window behind; opening it and closing it empties the state
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_RESTORE": "1"]) { app in
            try await app.waitUntil("a window") { !$0.windows.isEmpty }
            try await app.menu(["File", "Close Window"])
            try await app.waitUntil("closed") { $0.windows.isEmpty }
        }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_RESTORE": "1"]) { app in
            let window = try #require(try await app.state().focusedWindow)
            #expect(window.isRestorable && window.frameAutosaveName == "app.superexplorer.browser-window")
            try await app.doubleClick(identifier: Self.entry(fx, "Alpha"))
            try await app.waitUntil("in Alpha") { $0.pane.path == fx.path("Alpha") }
            try await Task.sleep(for: .milliseconds(500))  // AppKit writes the state a moment after the change
        }  // ⌘Q
        // the second launch is told another start folder: the saved window wins
        try await SuperExplorerApp.withApp(startPath: fx.path("Beta"), env: ["SE_RESTORE": "1"]) { app in
            try await app.waitUntil(timeout: 8, "the window is restored in Alpha") { $0.pane.path == fx.path("Alpha") }
            #expect(try await app.state().windows.count == 1, "restored, not duplicated")
            try await app.menu(["File", "Close Window"])
            try await app.waitUntil("the window is closed") { $0.windows.isEmpty }
        }
    }

    // MARK: appearance

    @Test("light mode: the window as the user sees it")
    func lightScreenshot() async throws {
        try await screenshotRun(appearance: .light, name: "S0.1-walking-skeleton")
    }

    @Test("dark mode: the same window, dark")
    func darkScreenshot() async throws {
        try await screenshotRun(appearance: .dark, name: "S0.1-walking-skeleton-dark")
    }

    private func screenshotRun(appearance: Appearance, name: String) async throws {
        let fx = try Fixture.make(Self.tree, prefix: "se-fixture")
        let home = try Fixture.makeHome(["Projects": .folder])
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, appearance: appearance) { app in
            try await app.waitForText(identifier: "status.item-count", equals: "6 items")
            try await app.click(identifier: Self.entry(fx, "budget.xlsx"))
            try await app.waitForText(identifier: "status.selection", equals: "1 selected")

            // the window really is in the pinned appearance (the app follows macOS; the e2e client pins it)
            let window = try #require(try await app.state().focusedWindow)
            #expect(window.appearance == (appearance == .dark ? "NSAppearanceNameDarkAqua" : "NSAppearanceNameAqua"))

            let file = try await app.screenshot(name)
            // glass and vibrancy only exist in the compositor's picture; the in-process fallback is flat
            let method = await app.lastScreenshotMethod
            let note = await app.lastScreenshotNote ?? ""
            #expect(
                method == .compositor || ProcessInfo.processInfo.environment["SE_ALLOW_FLAT_SCREENSHOTS"] == "1",
                "the screenshot was taken with \(String(describing: method)), not by the compositor: no Liquid Glass in it. \(note)")
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
            #expect(size > 20_000, "the screenshot at \(file.path) looks empty (\(size) bytes)")

            // and it is dark / light where it counts: the empty part of the list (system colours, so this follows macOS)
            let brightness = try #require(Self.brightness(inPNG: file, atFractionX: 0.6, y: 0.7), "cannot read \(file.path)")
            if appearance == .dark {
                #expect(brightness < 0.25, "the empty list should be dark, its brightness is \(brightness)")
            } else {
                #expect(brightness > 0.85, "the empty list should be light, its brightness is \(brightness)")
            }
        }
    }

    /// Perceived brightness (0…1) of one pixel of a PNG, given as fractions of its width and height (the picture has the display's own scale).
    private static func brightness(inPNG url: URL, atFractionX fx: Double, y fy: Double) -> Double? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            let pixel = image.cropping(to: CGRect(x: Int(Double(image.width) * fx), y: Int(Double(image.height) * fy), width: 1, height: 1))
        else { return nil }
        var rgba = [UInt8](repeating: 0, count: 4)
        let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard drawn else { return nil }
        return (0.2126 * Double(rgba[0]) + 0.7152 * Double(rgba[1]) + 0.0722 * Double(rgba[2])) / 255
    }
}
