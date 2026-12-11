import AppKit
import E2EKit
import Foundation
import Testing

/// Q1 — Quick Look with Space. The panel is the SYSTEM's `QLPreviewPanel` (a window of its own, rendered by the Quick Look service),
/// so these tests read it through the app's `features.quicklook` state — `visible`, the items it was given, the index and the file it
/// shows — and drive it the way a keyboard would: the driver's keys go to the browser window (Space, ⌘Y, ↓ in the list), and the
/// keys the panel itself owns (← → to step, Space / Esc to close) are sent to it with the `quicklook.test.*` commands. An e2e app is
/// never the active app, so it has no key window and the panel never looks for its controller itself; the panel is then taken over
/// by hand. What the panel would do is tested piecewise: `chainFindsController` walks the responder chain the way the panel does,
/// and `quicklook.test.hand-over` makes the `end…` / `begin…PreviewPanelControl` calls of a key-window change on the real
/// controllers. (Space in a real, active window stays a check by hand.)
@Suite("Q1 · Quick Look with Space", .serialized, .needsAwakeDisplay)
struct Q1_QuickLookTests {
    // MARK: helpers

    static let tree: [String: Fixture.Node] = [
        "a.txt": "alpha", "b.txt": "beta", "c.txt": "gamma", "Dir": .folder, "Dir/inside.txt": "inside",
    ]

    static func row(_ fx: Fixture, _ name: String) -> String { "entry:\(fx.path(name))" }

    static func quickLook(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("quicklook") }

    static func waitOpen(_ app: SuperExplorerApp, showing path: String? = nil, items: [String]? = nil) async throws {
        try await app.waitUntil("the Quick Look panel is open" + (path.map { " on \($0)" } ?? "")) { state in
            let ql = state.feature("quicklook")
            guard ql["visible"].bool == true else { return false }
            if let path, ql["current"].string != path { return false }
            if let items, ql["items"].strings != items { return false }
            return true
        }
    }

    static func waitClosed(_ app: SuperExplorerApp) async throws {
        try await app.waitUntil("the Quick Look panel is closed") { $0.feature("quicklook")["visible"].bool != true }
    }

    /// The panel's own key (it is the key window while it is open, so the keyboard reaches it, not the browser window).
    static func panelKey(_ app: SuperExplorerApp, _ name: String) async throws {
        let performed = try await app.command("quicklook.test.\(name)")
        #expect(performed, "the panel's test key \(name) ran")
    }

    // MARK: Space opens the panel, Space closes it

    @Test("Space opens the system Quick Look panel for the selection; Space, ⌘Y or File ▸ Close Quick Look closes it")
    func spaceOpensAndCloses() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // the responder chain of the file view ends at the window's controller: that is where the panel finds its controller
            #expect(try await Self.quickLook(app)["chainFindsController"].bool == true)
            // nothing selected: Quick Look is about the folder the window shows (Finder), with Finder's shortcut in the File menu
            let folderName = URL(fileURLWithPath: fx.path).lastPathComponent
            let folderLine = try await app.menu(["File", "Quick Look “\(folderName)”"], perform: false)
            #expect(folderLine.found && folderLine.enabled)
            #expect(try await app.state().menu("File")?.items.contains { $0.title.hasPrefix("Quick Look") && $0.key == "cmd+y" } == true)
            _ = try await app.key("space")
            try await Self.waitOpen(app, showing: fx.path, items: [fx.path])
            #expect(try await app.state().pane.selection.isEmpty)
            _ = try await app.key("space")
            try await Self.waitClosed(app)

            // one file selected: Space opens the panel on it
            let a = fx.path("a.txt")
            try await app.click(identifier: Self.row(fx, "a.txt"))
            try await app.waitUntil("a.txt is selected") { $0.pane.selectedNames == ["a.txt"] }
            _ = try await app.key("space")
            try await Self.waitOpen(app, showing: a, items: [a])
            var ql = try await Self.quickLook(app)
            #expect(ql["index"].int == 0)
            #expect(ql["dataSourceIsOurs"].bool == true)
            // opening Quick Look never changes the selection
            #expect(try await app.state().pane.selectedNames == ["a.txt"])

            // Finder's wording while it is open; Space closes it
            let closeLine = try await app.menu(["File", "Close Quick Look “a.txt”"], perform: false)
            #expect(closeLine.found && closeLine.enabled)
            _ = try await app.key("space")
            try await Self.waitClosed(app)
            let openLine = try await app.menu(["File", "Quick Look “a.txt”"], perform: false)
            #expect(openLine.found && openLine.enabled)

            // ⌘Y is the File menu's key equivalent (Finder's), and toggles
            #expect(try await app.key("cmd+y") == "menu")
            try await Self.waitOpen(app, showing: a)
            #expect(try await app.key("cmd+y") == "menu")
            try await Self.waitClosed(app)

            // the menu line itself, and the command the preview pane's "Open Full Size" button runs
            let viaMenu = try await app.menu(["File", "Quick Look “a.txt”"])
            #expect(viaMenu.performed)
            try await Self.waitOpen(app, showing: a)
            #expect(try await app.menu(["File", "Close Quick Look “a.txt”"]).performed)
            try await Self.waitClosed(app)
            #expect(try await app.state().commandIDs.contains("quicklook.toggle"))
            #expect(try await app.command("quicklook.toggle"))
            try await Self.waitOpen(app, showing: a)
            #expect(try await app.command("quicklook.toggle"))
            try await Self.waitClosed(app)

            // a folder is previewed too (Quick Look shows its icon and facts)
            try await app.click(identifier: Self.row(fx, "Dir"))
            try await app.waitUntil("Dir is selected") { $0.pane.selectedNames == ["Dir"] }
            _ = try await app.key("space")
            try await Self.waitOpen(app, showing: fx.path("Dir"))
            ql = try await Self.quickLook(app)
            #expect(ql["items"].strings == [fx.path("Dir")])
            _ = try await app.key("space")
            try await Self.waitClosed(app)
        }
    }

    @Test("the right-click menu offers Quick Look with the item's name; several items are counted")
    func contextMenuLine() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // the menu a real right-click builds (an e2e app keeps it instead of showing it: `features.contextmenu`, C1)
            func rightClick(_ name: String) async throws -> [String] {
                let before = try await app.state().feature("contextmenu")["popups"].int ?? 0
                try await app.rightClick(identifier: Self.row(fx, name))
                try await app.waitUntil("a context menu was built") { ($0.feature("contextmenu")["popups"].int ?? 0) > before }
                return try await app.state().feature("contextmenu")["lastOutline"].strings
            }
            // a plain click first: in a window that has had no click yet (an e2e window is never key) a ⌘-click replaces the selection
            // instead of adding to it — measured, with or without a right-click before it
            try await app.click(identifier: Self.row(fx, "b.txt"))
            try await app.waitUntil("b.txt is selected") { $0.pane.selectedNames == ["b.txt"] }
            var menu = try await rightClick("b.txt")
            #expect(try await app.state().pane.selectedNames == ["b.txt"])
            #expect(menu.contains("Quick Look “b.txt”"), "\(menu)")
            try await app.click(identifier: Self.row(fx, "c.txt"), modifiers: [.cmd])
            try await app.waitUntil("b and c are selected") { Set($0.pane.selectedNames) == ["b.txt", "c.txt"] }
            menu = try await rightClick("c.txt")
            #expect(menu.contains("Quick Look 2 Items"), "\(menu)")
            // and the File menu counts them too
            #expect(try await app.menu(["File", "Quick Look 2 Items"], perform: false).found)
        }
    }

    // MARK: several items

    @Test("with several items selected the panel steps through exactly those with ← and →, and the selection stays")
    func severalItemsStep() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let (a, c) = (fx.path("a.txt"), fx.path("c.txt"))
            try await app.click(identifier: Self.row(fx, "a.txt"))
            try await app.click(identifier: Self.row(fx, "c.txt"), modifiers: [.cmd])
            try await app.waitUntil("a and c are selected") { Set($0.pane.selectedNames) == ["a.txt", "c.txt"] }
            _ = try await app.key("space")
            try await Self.waitOpen(app, showing: a, items: [a, c])  // b.txt (between them) is not part of it
            #expect(try await Self.quickLook(app)["index"].int == 0)

            try await Self.panelKey(app, "right")
            try await app.waitUntil("the panel shows c.txt") { $0.feature("quicklook")["current"].string == c }
            #expect(try await Self.quickLook(app)["index"].int == 1)
            try await Self.panelKey(app, "right")  // wraps
            try await app.waitUntil("the panel is back on a.txt") { $0.feature("quicklook")["current"].string == a }
            try await Self.panelKey(app, "left")  // wraps the other way
            try await app.waitUntil("the panel shows c.txt again") { $0.feature("quicklook")["current"].string == c }

            // stepping through the items did not touch the selection
            #expect(Set(try await app.state().pane.selectedNames) == ["a.txt", "c.txt"])
            // closing with the panel's own Space leaves both selected
            try await Self.panelKey(app, "space")
            try await Self.waitClosed(app)
            #expect(Set(try await app.state().pane.selectedNames) == ["a.txt", "c.txt"])
        }
    }

    // MARK: one item follows the arrow keys

    @Test("with one item selected the arrow keys move the selection and the panel follows; Esc closes")
    func singleItemFollowsTheSelection() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let (a, b, c) = (fx.path("a.txt"), fx.path("b.txt"), fx.path("c.txt"))
            try await app.click(identifier: Self.row(fx, "a.txt"))
            try await app.waitUntil("a.txt is selected") { $0.pane.selectedNames == ["a.txt"] }
            _ = try await app.key("space")
            try await Self.waitOpen(app, showing: a, items: [a])

            // ↓ typed in the panel (the key window while it is open): the panel hands it to the list, which moves the selection
            try await Self.panelKey(app, "down")
            try await app.waitUntil("b.txt is selected") { $0.pane.selectedNames == ["b.txt"] }
            try await Self.waitOpen(app, showing: b, items: [b])
            // ↓ with the list focused behind the panel (the browser window is key again): the same
            _ = try await app.key("down")
            try await app.waitUntil("c.txt is selected") { $0.pane.selectedNames == ["c.txt"] }
            try await Self.waitOpen(app, showing: c, items: [c])
            try await Self.panelKey(app, "up")
            try await app.waitUntil("b.txt is selected again") { $0.pane.selectedNames == ["b.txt"] }
            try await Self.waitOpen(app, showing: b, items: [b])

            // clicking another file shows that file
            try await app.click(identifier: Self.row(fx, "a.txt"))
            try await Self.waitOpen(app, showing: a, items: [a])

            // deselecting everything (⌘-click the selected row) shows the folder itself, as in Finder; selecting again shows the file
            try await app.click(identifier: Self.row(fx, "a.txt"), modifiers: [.cmd])
            try await app.waitUntil("nothing is selected") { $0.pane.selection.isEmpty }
            try await Self.waitOpen(app, showing: fx.path, items: [fx.path])
            try await app.click(identifier: Self.row(fx, "c.txt"))
            try await Self.waitOpen(app, showing: c, items: [c])

            // Esc, typed in the panel, closes it
            try await Self.panelKey(app, "escape")
            try await Self.waitClosed(app)
            #expect(try await app.state().pane.selectedNames == ["c.txt"])

            // Esc with the keyboard in the browser window (after a click there the panel is no longer the key window) closes it too
            _ = try await app.key("space")
            try await Self.waitOpen(app, showing: c, items: [c])
            #expect(try await app.key("escape") == "router")
            try await Self.waitClosed(app)
            #expect(try await app.state().pane.selectedNames == ["c.txt"])
            // … and with the panel closed Esc is not Quick Look's
            #expect(try await app.key("escape") != "router")
            #expect(try await Self.quickLook(app)["visible"].bool != true)
        }
    }

    // MARK: the folder changes under the panel

    @Test("a file deleted while it is on show leaves the panel on the folder; a file written to is drawn again")
    func liveUpdates() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let (a, b) = (fx.path("a.txt"), fx.path("b.txt"))
            try await app.click(identifier: Self.row(fx, "a.txt"))
            try await app.waitUntil("a.txt is selected") { $0.pane.selectedNames == ["a.txt"] }
            _ = try await app.key("space")
            try await Self.waitOpen(app, showing: a, items: [a])

            // another app saves the file: same item, drawn again
            #expect(try await Self.quickLook(app)["refreshes"].int == 0)
            try fx.write("a.txt", "alpha, and a second line that makes the file longer")
            try await app.waitUntil("the panel drew a.txt again") { ($0.feature("quicklook")["refreshes"].int ?? 0) >= 1 }
            #expect(try await Self.quickLook(app)["current"].string == a)
            // a change to a file that is NOT on show draws nothing again
            let before = try await Self.quickLook(app)["refreshes"].int
            try fx.write("b.txt", "beta, longer")
            _ = try await app.waitForElement("b.txt's row shows its new size") { $0.text == "12 bytes" }
            #expect(try await Self.quickLook(app)["refreshes"].int == before)

            // the file is deleted (by another app): nothing is selected any more, and the panel shows the folder — never a dead file
            try fx.remove("a.txt")
            try await app.waitUntil("a.txt left the list and the selection") { !$0.pane.visibleNames.contains("a.txt") && $0.pane.selection.isEmpty }
            try await Self.waitOpen(app, showing: fx.path, items: [fx.path])
            // the next file the user picks is shown
            try await app.click(identifier: Self.row(fx, "b.txt"))
            try await Self.waitOpen(app, showing: b, items: [b])
            try await Self.panelKey(app, "space")
            try await Self.waitClosed(app)
        }
    }

    // MARK: several windows

    @Test("the panel shows the window that has it: another window takes it over with its own selection, and closing that window closes it")
    func panelFollowsTheWindow() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let (a, b, dir) = (fx.path("a.txt"), fx.path("b.txt"), fx.path("Dir"))
            try await app.click(identifier: Self.row(fx, "a.txt"))
            try await app.waitUntil("a.txt is selected") { $0.pane.selectedNames == ["a.txt"] }
            _ = try await app.key("space")
            try await Self.waitOpen(app, showing: a, items: [a])
            #expect(try await Self.quickLook(app)["window"].int == 0)

            // a second window on the same folder, with another selection (c.txt, then ↓ = Dir; the key also makes it the focused window)
            #expect(try await app.key("cmd+n") == "menu")  // File ▸ New Window
            try await app.waitUntil("two windows") { $0.windows.count == 2 }
            try await app.click(identifier: Self.row(fx, "c.txt"), window: 1)
            _ = try await app.key("down", window: 1)
            try await app.waitUntil("Dir is selected in the second window") { $0.windows[1].activeTab?.activePane?.selectedNames == ["Dir"] }
            // a selection made in a window that does not have the panel changes nothing in it
            #expect(try await Self.quickLook(app)["items"].strings == [a])

            // the second window becomes the key window: the panel is handed over (end on the first, begin on the second)
            #expect(try await app.command("quicklook.test.hand-over"))
            try await Self.waitOpen(app, showing: dir, items: [dir])
            var ql = try await Self.quickLook(app)
            #expect(ql["window"].int == 1 && ql["dataSourceIsOurs"].bool == true)
            // … and now the FIRST window's selection is none of the panel's business
            try await app.click(identifier: Self.row(fx, "c.txt"), window: 0)
            _ = try await app.key("up", window: 0)
            try await app.waitUntil("b.txt is selected in the first window") { $0.windows[0].activeTab?.activePane?.selectedNames == ["b.txt"] }
            #expect(try await Self.quickLook(app)["items"].strings == [dir])

            // back to the first window, with AppKit's calls in the other order (begin on the new window before end on the old one):
            // the late `end` of the old window must not take the panel away from the new one
            #expect(try await app.command("quicklook.test.hand-over-late"))
            try await Self.waitOpen(app, showing: b, items: [b])
            ql = try await Self.quickLook(app)
            #expect(ql["window"].int == 0 && ql["dataSourceIsOurs"].bool == true)

            // closing the window that has the panel closes the panel (Finder); the other window stays
            #expect(try await app.key("cmd+w", window: 0) == "menu")
            try await app.waitUntil("one window is left") { $0.windows.count == 1 }
            try await Self.waitClosed(app)
            #expect(try await Self.quickLook(app)["items"].strings.isEmpty)
        }
    }

    @Test("in an empty folder Space shows the folder itself")
    func emptyFolder() async throws {
        let fx = try Fixture.make(["Empty": .folder])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Empty")) { app in
            try await app.waitUntil("the empty folder is listed") { $0.pane.loadState == "loaded" && $0.pane.visibleNames.isEmpty }
            _ = try await app.key("space")
            try await Self.waitOpen(app, showing: fx.path("Empty"), items: [fx.path("Empty")])
            #expect(try await app.menu(["File", "Close Quick Look “Empty”"], perform: false).found)
            _ = try await app.key("space")
            try await Self.waitClosed(app)
        }
    }

    // MARK: Space and type-to-select

    @Test("a space typed in the middle of a name belongs to the name (type-to-select), not to Quick Look")
    func spaceWhileTypingAName() async throws {
        let fx = try Fixture.make(["my file.txt": "1", "my notes.txt": "2", "myth.txt": "3", "zebra.txt": "4"])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.click(identifier: Self.row(fx, "zebra.txt"))
            try await app.waitUntil("zebra.txt is selected") { $0.pane.selectedNames == ["zebra.txt"] }
            try await app.type("my")
            try await app.waitUntil("“my” found my file.txt") { $0.pane.selectedNames == ["my file.txt"] }
            // "my" + Space + "n" = "my n": the list jumps to my notes.txt and no panel opens
            #expect(try await app.key("space") == "responder")
            try await app.type("n")
            try await app.waitUntil("“my n” found my notes.txt") { $0.pane.selectedNames == ["my notes.txt"] }
            #expect(try await Self.quickLook(app)["visible"].bool != true)
            // After the system's type-to-select pause (about a second of real time — there is nothing to poll for) the name is
            // finished, and Space is Quick Look's again: the usual "type the name, look at the file".
            try await Task.sleep(for: .seconds(2))
            _ = try await app.key("space")
            try await Self.waitOpen(app, showing: fx.path("my notes.txt"), items: [fx.path("my notes.txt")])
            _ = try await app.key("space")
            try await Self.waitClosed(app)
        }
    }

    // MARK: Space belongs to a text field

    @Test("Space typed into the rename field is a space — it never opens the panel or triggers type-to-select")
    func spaceInATextField() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.click(identifier: Self.row(fx, "b.txt"))
            try await app.waitUntil("b.txt is selected") { $0.pane.selectedNames == ["b.txt"] }
            _ = try await app.key("return")  // Finder: Return renames
            try await app.waitUntil("b.txt is being renamed") { $0.feature("fileops")["rename"]["path"].string == fx.path("b.txt") }
            #expect(try await app.key("space") == "responder")  // not the key router's: the field editor takes it
            try await app.waitUntil("the space went into the name") { $0.feature("fileops")["rename"]["text"].string?.contains(" ") == true }
            #expect(try await Self.quickLook(app)["visible"].bool != true)
            // Esc cancels the rename; the name is untouched, and now Space is Quick Look's again
            _ = try await app.key("escape")
            try await app.waitUntil("the rename is over") { $0.feature("fileops")["rename"].isNull }
            #expect(FileManager.default.fileExists(atPath: fx.path("b.txt")))
            _ = try await app.key("space")
            try await Self.waitOpen(app, showing: fx.path("b.txt"))
        }
    }

    @Test("Space belongs to a control outside the file pane while it has the keyboard")
    func spaceOutsideThePane() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.click(identifier: Self.row(fx, "a.txt"))
            try await app.waitUntil("a.txt is selected") { $0.pane.selectedNames == ["a.txt"] }
            // a control outside the pane has the keyboard (a toolbar button under Full Keyboard Access, say): Space is its own
            _ = try await app.command("quicklook.test.focus-outside")
            #expect(try await app.key("space") == "responder")
            #expect(try await Self.quickLook(app)["visible"].bool != true)
            // the keyboard back in the list: Space is Quick Look's again
            _ = try await app.command("quicklook.test.focus-pane")
            _ = try await app.key("space")
            try await Self.waitOpen(app, showing: fx.path("a.txt"))
        }
    }

    // MARK: the zoom animation

    @Test("the panel opens out of the row's icon")
    func zoomSourceIsTheRowIcon() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.click(identifier: Self.row(fx, "c.txt"))
            try await app.waitUntil("c.txt is selected") { $0.pane.selectedNames == ["c.txt"] }
            _ = try await app.key("space")
            try await Self.waitOpen(app, showing: fx.path("c.txt"))
            let source = try await Self.quickLook(app)["source"]
            let (x, y, w, h) = (source["x"].double ?? -1, source["y"].double ?? -1, source["width"].double ?? 0, source["height"].double ?? 0)
            let row = try #require(try await app.element(identifier: Self.row(fx, "c.txt")))
            // a small icon at the row's leading edge, inside the row (window coordinates, origin top-left)
            #expect((12...40).contains(w) && (12...40).contains(h), "icon size \(w)×\(h)")
            #expect(y >= row.frame.minY && y + h <= row.frame.maxY, "icon \(y)…\(y + h) in row \(row.frame.minY)…\(row.frame.maxY)")
            #expect(x >= row.frame.minX && x < row.frame.minX + 80, "icon x \(x) near the row's leading edge \(row.frame.minX)")
            _ = try await app.key("space")
            try await Self.waitClosed(app)
        }
    }

    @Test("in the icon view the panel opens out of the tile's picture and the arrow keys move between tiles")
    func iconView() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            _ = try await app.key("cmd+1")
            try await app.waitUntil("the pane shows icons") { $0.pane.viewMode == "icon" }
            let (a, b) = (fx.path("a.txt"), fx.path("b.txt"))
            try await app.click(identifier: Self.row(fx, "a.txt"))
            try await app.waitUntil("a.txt is selected") { $0.pane.selectedNames == ["a.txt"] }
            #expect(try await app.key("space") == "router")
            try await Self.waitOpen(app, showing: a, items: [a])
            // the zoom starts at the tile's picture: inside the tile, in its upper part, bigger than a list icon
            let source = try await Self.quickLook(app)["source"]
            let (x, y, w, h) = (source["x"].double ?? -1, source["y"].double ?? -1, source["width"].double ?? 0, source["height"].double ?? 0)
            let tile = try #require(try await app.element(identifier: Self.row(fx, "a.txt")))
            #expect(w >= 32 && h >= 32, "picture size \(w)×\(h)")
            #expect(x >= tile.frame.minX && x + w <= tile.frame.maxX, "picture \(x)…\(x + w) in tile \(tile.frame.minX)…\(tile.frame.maxX)")
            #expect(y >= tile.frame.minY && y + h <= tile.frame.maxY, "picture \(y)…\(y + h) in tile \(tile.frame.minY)…\(tile.frame.maxY)")
            // → typed in the panel goes to the grid, which selects the next tile; the panel follows
            try await Self.panelKey(app, "right")
            try await app.waitUntil("b.txt is selected") { $0.pane.selectedNames == ["b.txt"] }
            try await Self.waitOpen(app, showing: b, items: [b])
            try await Self.panelKey(app, "space")
            try await Self.waitClosed(app)
        }
    }

    // MARK: screenshots

    @Test("screenshot: the panel over the window, light and dark", arguments: [Appearance.light, Appearance.dark])
    func screenshots(appearance: Appearance) async throws {
        let fx = try Fixture.make(["Reports": .folder, "Sketches": .folder, "notes.txt": "Quarterly notes\n\n- ship Quick Look\n- review the sidebar\n"])
        defer { fx.delete() }
        try fx.create("photo.png", .data(try Self.samplePNG()))
        try await SuperExplorerApp.withApp(startPath: fx.path, appearance: appearance) { app in
            try await app.click(identifier: Self.row(fx, "photo.png"))
            try await app.waitUntil("photo.png is selected") { $0.pane.selectedNames == ["photo.png"] }
            _ = try await app.key("space")
            try await Self.waitOpen(app, showing: fx.path("photo.png"))
            // the picture is drawn by the Quick Look service in another process: there is nothing to poll for, give it a moment
            try await Task.sleep(for: .seconds(1.5))
            let name = appearance == .dark ? "Q1-quick-look-dark" : "Q1-quick-look"
            let windowShot = try await app.screenshot(name)
            let state = try await app.state()
            let userData = try #require(state.json["app"]["userData"].string)
            let panelPicture = URL(fileURLWithPath: userData).appendingPathComponent("quicklook-panel.png")
            // `screencapture -l` now and then writes nothing for a window under load (the compositor's "could not create
            // image from window"): ask again a few times before calling it a failure
            for _ in 0..<4 where !FileManager.default.fileExists(atPath: panelPicture.path) {
                _ = try await app.command("quicklook.test.capture-panel")
                if FileManager.default.fileExists(atPath: panelPicture.path) { break }
                try await Task.sleep(for: .milliseconds(500))
            }
            let said = (try? String(contentsOf: panelPicture.deletingPathExtension().appendingPathExtension("txt"), encoding: .utf8)) ?? "-"
            try #require(
                FileManager.default.fileExists(atPath: panelPicture.path),
                "the compositor did not capture the Quick Look panel in 4 tries (screen asleep or locked: \(Display.isUnavailable)); last try: \(said)")
            let w = try #require(state.focusedWindow)
            let p = state.feature("quicklook")["frame"]
            let panelFrame = CGRect(x: p["x"].double ?? 0, y: p["y"].double ?? 0, width: p["width"].double ?? 0, height: p["height"].double ?? 0)
            try Self.compose(
                window: windowShot, windowFrame: CGRect(x: w.x, y: w.y, width: w.width, height: w.height), panel: panelPicture,
                panelFrame: panelFrame, into: windowShot)
            // keep the raw capture of the panel next to it
            let raw = windowShot.deletingLastPathComponent().appendingPathComponent("\(name)-panel.png")
            try? FileManager.default.removeItem(at: raw)
            try FileManager.default.copyItem(at: panelPicture, to: raw)
            _ = try await app.key("space")
            try await Self.waitClosed(app)
        }
    }

    /// A 640 × 400 gradient with a sun, so the panel has a picture to show (and is smaller than the window in the screenshot).
    static func samplePNG() throws -> Data {
        let (w, h) = (640, 400)
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSGradient(colors: [NSColor(calibratedRed: 0.98, green: 0.62, blue: 0.35, alpha: 1), NSColor(calibratedRed: 0.25, green: 0.30, blue: 0.62, alpha: 1)])?
            .draw(in: NSRect(x: 0, y: 0, width: w, height: h), angle: 90)
        NSColor(calibratedWhite: 1, alpha: 0.9).setFill()
        NSBezierPath(ovalIn: NSRect(x: 430, y: 230, width: 110, height: 110)).fill()
        NSColor(calibratedRed: 0.12, green: 0.16, blue: 0.30, alpha: 1).setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: w, height: 95)).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    /// The window's picture with the panel's picture laid over its middle (both are captures of one window each — the screen itself
    /// is never captured, and `screencapture -l <app window>` cannot include a second window). The panel is drawn at its real size
    /// with a shadow, centred on the window; `windowFrame` / `panelFrame` are in screen points.
    static func compose(window windowPicture: URL, windowFrame: CGRect, panel panelPicture: URL, panelFrame: CGRect, into output: URL) throws {
        let windowImage = try #require(NSBitmapImageRep(data: Data(contentsOf: windowPicture))?.cgImage)
        let panelImage = try #require(NSBitmapImageRep(data: Data(contentsOf: panelPicture))?.cgImage)
        let scale = CGFloat(windowImage.width) / windowFrame.width
        let context = try #require(
            CGContext(
                data: nil, width: windowImage.width, height: windowImage.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(windowImage, in: CGRect(x: 0, y: 0, width: windowImage.width, height: windowImage.height))
        let size = CGSize(width: panelFrame.width * scale, height: panelFrame.height * scale)
        let origin = CGPoint(x: (CGFloat(windowImage.width) - size.width) / 2, y: (CGFloat(windowImage.height) - size.height) / 2)
        context.setShadow(offset: CGSize(width: 0, height: -14), blur: 36, color: CGColor(gray: 0, alpha: 0.4))
        context.draw(panelImage, in: CGRect(origin: origin, size: size))
        let result = try #require(context.makeImage())
        let png = try #require(NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:]))
        try png.write(to: output)
    }
}
