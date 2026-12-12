import E2EKit
import Foundation
import Testing

/// T1 · Colour tags. The real Finder tags (the `com.apple.metadata:_kMDItemUserTags` extended attribute Finder itself keeps) on
/// fixture files made with `URLResourceValues.tagNames`, shown and changed through the real window: dots on the tiles, the sidebar's
/// Tags section, a pane that lists every file with a tag, File ▸ Tags… and its popover. Spotlight does not index `/private/tmp`, so the
/// tag index is the e2e stand-in `SE_SPOTLIGHT_ROOT` (a folder walk — see CLAUDE.md ▸ Tags).
enum Tagging {
    /// Tag a file the way Finder does (the system's own setter). `colors` restores the digit of a custom tag afterwards: the setter writes
    /// every name that is not one of the seven standard ones with colour 0.
    static func set(_ names: [String], on path: String, colors: [String: Int] = [:]) throws {
        var url = URL(fileURLWithPath: path)
        var values = URLResourceValues()
        values.tagNames = names
        try url.setResourceValues(values)
        guard !colors.isEmpty else { return }
        let standard = ["Gray": 1, "Green": 2, "Purple": 3, "Blue": 4, "Yellow": 5, "Red": 6, "Orange": 7]
        let raws = names.map { "\($0)\n\(colors[$0] ?? standard[$0] ?? 0)" }
        let data = try PropertyListSerialization.data(fromPropertyList: raws, format: .binary, options: 0)
        let status = data.withUnsafeBytes { setxattr(path, "com.apple.metadata:_kMDItemUserTags", $0.baseAddress, data.count, 0, 0) }
        if status != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// What the file's tags are on disk now (names, as Finder shows them).
    static func names(_ path: String) -> [String] {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
    }

    /// The raw `Name\nN` strings of the attribute.
    static func raw(_ path: String) -> [String] {
        let attribute = "com.apple.metadata:_kMDItemUserTags"
        let size = getxattr(path, attribute, nil, 0, 0, 0)
        guard size > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard getxattr(path, attribute, &buffer, size, 0, 0) == size else { return [] }
        return ((try? PropertyListSerialization.propertyList(from: Data(buffer), format: nil)) as? [String]) ?? []
    }
}

extension SuperExplorerApp {
    func tagsState() async throws -> JSONValue { try await state().feature("tags") }

    /// The dots a view shows for `path`: colour names, left to right (`[]` = none shown).
    func dots(for path: String) async throws -> [String] {
        try await tagsState()["dots"].array.first { $0["path"].string == path }?["dots"].strings ?? []
    }
}

@Suite("T1 · Colour tags", .serialized)
struct TagsTests {
    static let tree: [String: Fixture.Node] = [
        "Red one.txt": "a", "Many.txt": "b", "Work.txt": "c", "Plain.txt": "d", "Both.txt": "e", "Sub/Deep.txt": "f", "Folder": .folder,
    ]

    /// A folder with files wearing tags: one red, four coloured (only three dots), a custom red "Urgent" with a colourless "Clients",
    /// the same two on another file, and one deeper in a subfolder.
    static func makeTagged() throws -> Fixture {
        let fx = try Fixture.make(tree)
        try Tagging.set(["Red"], on: fx.path("Red one.txt"))
        try Tagging.set(["Red", "Orange", "Blue", "Green"], on: fx.path("Many.txt"))
        try Tagging.set(["Urgent", "Clients"], on: fx.path("Work.txt"), colors: ["Urgent": 6])
        try Tagging.set(["Clients"], on: fx.path("Both.txt"))
        try Tagging.set(["Urgent"], on: fx.path("Sub/Deep.txt"), colors: ["Urgent": 6])
        return fx
    }

    static func entry(_ fx: Fixture, _ name: String) -> String { "entry:\(fx.path(name))" }

    /// Tags is the sidebar's last section — under the Drop Stack card (DS1), Favorites and Locations — so in a window of the default
    /// height its last rows are scrolled out of view, and a row that is not drawn is not there for the driver either. A taller window
    /// shows every tag (what the user gets by scrolling the sidebar).
    static func showEveryTag(_ app: SuperExplorerApp, last name: String = "Urgent") async throws {
        try await app.setWindowHeight(940)
        try await app.waitForElement("the row of \(name), the last tag, is on screen") { $0.identifier == "sidebar.tag:\(name)" }
    }

    static func showIcons(_ app: SuperExplorerApp) async throws {
        try await app.click(label: "Icons", role: "AXRadioButton")
        try await app.waitUntil("the pane shows icons") { $0.pane.viewMode == "icon" }
    }

    @Test("a tagged file wears its coloured dots in the icon view: at most three, none for a colourless tag, read by VoiceOver")
    func dotsInTheIconView() async throws {
        let fx = try Self.makeTagged()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_SPOTLIGHT_ROOT": fx.path]) { app in
            try await Self.showIcons(app)
            try await app.waitUntil("the dots arrive") { $0.feature("tags")["dots"].array.count >= 3 }
            let path = { (name: String) in fx.path(name) }
            #expect(try await app.dots(for: path("Red one.txt")) == ["Red"])
            #expect(try await app.dots(for: path("Many.txt")) == ["Red", "Orange", "Blue"], "at most three, in the order of the tags")
            #expect(try await app.dots(for: path("Work.txt")) == ["Red"], "Urgent is a red tag, Clients has no colour")
            #expect(try await app.dots(for: path("Both.txt")) == [], "a tag without a colour draws no dot")
            #expect(try await app.dots(for: path("Plain.txt")) == [])
            let els = try await app.elements()
            #expect(els.with(identifier: Self.entry(fx, "Many.txt"))?.value.contains("Tags: Red, Orange, Blue, Green") == true)
            #expect(els.with(identifier: Self.entry(fx, "Work.txt"))?.value.contains("Tags: Urgent, Clients") == true)
            #expect(els.with(identifier: Self.entry(fx, "Plain.txt"))?.value.contains("Tags") == false)
            try await app.screenshot("T1-tags-icons")
        }
    }

    @Test("following a folder's tags does not list the folder again: its tiles load once, not twice")
    func followingTagsDoesNotRelist() async throws {
        let fx = try Self.makeTagged()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_SPOTLIGHT_ROOT": fx.path]) { app in
            try await Self.showIcons(app)
            try await app.waitUntil("the dots arrive and the folder is followed") {
                $0.feature("tags")["dots"].array.count >= 3 && $0.feature("tags")["store"]["folders"].array.count == 1
            }
            // the folder listed once for the pane (a second listing reloads every tile and asks Quick Look for every thumbnail again);
            // wait past the watcher's one verification (500 ms) so a late re-list would show
            try await Task.sleep(for: .milliseconds(1_200))
            let listings = try await app.state().feature("tags")["store"]["listings"]
            let counts = listings.object.values.compactMap { $0.int }
            #expect(counts.count == 1 && counts.first == 1, "the folder was listed \(counts) times, once is the pane's own: \(listings)")
        }
    }

    @Test("only the folder on screen is followed: walking into a subfolder and away lets the first one's watch go (S0.1's promise)")
    func walkingAwayLetsTheWatchGo() async throws {
        let fx = try Self.makeTagged()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_SPOTLIGHT_ROOT": fx.path]) { app in
            try await Self.showIcons(app)
            try await app.waitUntil("the dots arrive and the folder is followed") {
                $0.feature("tags")["dots"].array.count >= 3 && $0.feature("tags")["store"]["folders"].array.count == 1
            }
            #expect(try await app.state().watchedFolders == 1)

            try await app.doubleClick(identifier: Self.entry(fx, "Sub"))
            try await app.waitUntil("Sub is shown and its tags are followed instead") {
                $0.pane.path == fx.path("Sub") && $0.feature("tags")["store"]["folders"].array.map(\.string) == [fx.path("Sub")]
            }
            // the folder we left is cached for an instant Back, but holds no FSEvents stream — tags or not
            try await app.waitUntil("one watch") { $0.watchedFolders == 1 }

            try await app.key("cmd+[")
            try await app.waitUntil("back, the dots are there again and the folder is followed again") {
                $0.pane.path == fx.path && $0.feature("tags")["dots"].array.count >= 3
                    && $0.feature("tags")["store"]["folders"].array.map(\.string) == [fx.path]
            }
            // Back brings the selection back (Sub — N1), and the preview pane (P1) counts a selected folder's items live: that one
            // watch more is the card's, not the tags', and it goes with the selection
            try await app.waitUntil("the folder on screen, and Sub for the card that counts it") {
                $0.pane.selection == [fx.path("Sub")] && $0.feature("preview")["countedFolder"].string == fx.path("Sub") && $0.watchedFolders == 2
            }
            try await app.click(identifier: Self.entry(fx, "Plain.txt"))
            try await app.waitUntil("a file is selected: no folder is counted") {
                $0.pane.selection == [fx.path("Plain.txt")] && $0.feature("preview")["countedFolder"] == .null
            }
            #expect(try await app.state().watchedFolders == 1)
        }
    }

    // MARK: the sidebar and a tag's list

    /// The sidebar rows drawn selected, by their `sidebar.tag:` identifiers.
    static func highlightedTags(_ app: SuperExplorerApp) async throws -> [String] {
        let els = try await app.elements()
        guard let outline = els.firstIndex(where: { $0.role == "AXOutline" && $0.identifier == "sidebar" }) else { return [] }
        let rows = Array(els[outline...])
        var result: [String] = []
        for (i, e) in rows.enumerated() where e.role == "AXRow" && e.selected {
            if let text = rows[(i + 1)...].first(where: { $0.identifier.hasPrefix("sidebar") }), text.identifier.hasPrefix("sidebar.tag:") {
                result.append(text.identifier)
            }
        }
        return result
    }

    @Test("the sidebar lists the seven colours and the named tags in use, in their colour; a click lists every file with that tag; Back and Esc close it")
    func sidebarAndTheTagList() async throws {
        let fx = try Self.makeTagged()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_SPOTLIGHT_ROOT": fx.path]) { app in
            // the section: Finder's colours in Finder's order, then what is in use (the most files first), each in its colour
            try await app.waitUntil("the named tags are listed") { $0.feature("tags")["sidebar"].array.count == 9 }
            let rows = try await app.tagsState()["sidebar"].array
            #expect(rows.compactMap { $0["name"].string } == ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray", "Clients", "Urgent"])
            try await app.waitUntil("Urgent is red") {
                $0.feature("tags")["sidebar"].array.first { $0["name"].string == "Urgent" }?["color"].string == "Red"
            }
            #expect(try await app.tagsState()["sidebar"].array.first { $0["name"].string == "Clients" }?["color"].string == "none")
            #expect(try await app.tagsState()["index"].string == "walk")
            try await Self.showEveryTag(app)
            var els = try await app.elements()
            #expect(els.identifiers(withPrefix: "sidebar.tag:").count == 9)

            // a click: the pane lists every file that carries the tag, wherever it is below the stand-in index's root
            try await app.click(identifier: "sidebar.tag:Urgent")
            try await app.waitUntil("the list of Urgent") { $0.pane.visibleNames == ["Deep.txt", "Work.txt"] }
            #expect(try await app.tagsState()["pane"]["tag"].string == "Urgent")
            #expect(try await app.state().pane.canGoBack, "Back leaves the list")
            #expect(try await Self.highlightedTags(app) == ["sidebar.tag:Urgent"])
            try await app.waitForText(identifier: "tags.banner.title", equals: "Files tagged “Urgent”")
            try await app.waitForText(identifier: "tags.banner.count", equals: "2 items")
            try await app.waitForText(identifier: "status.item-count", equals: "2 items")

            // the files can be selected and opened like any other
            try await app.click(identifier: Self.entry(fx, "Work.txt"))
            try await app.waitUntil("selected") { $0.pane.selectedNames == ["Work.txt"] }
            try await app.doubleClick(identifier: Self.entry(fx, "Sub/Deep.txt"))
            try await app.waitUntil("opened") { $0.opened.contains(fx.path("Sub/Deep.txt")) }

            // Back closes the list first, and then the folder is exactly where it was
            try await app.key("cmd+[")
            try await app.waitUntil("the folder is back") { $0.feature("tags")["pane"]["tag"] == .null && $0.pane.visibleNames.contains("Plain.txt") }
            #expect(try await app.state().pane.path == fx.path)
            #expect(try await app.state().pane.canGoBack == false)
            #expect(try await Self.highlightedTags(app) == [])

            // a colour: Red lists what wears red, and Escape closes the list as well
            try await app.click(identifier: "sidebar.tag:Red")
            try await app.waitUntil("the list of Red") { $0.pane.visibleNames == ["Many.txt", "Red one.txt"] }
            try await app.click(identifier: Self.entry(fx, "Red one.txt"))
            try await app.waitUntil("picked in the list") { $0.pane.selectedNames == ["Red one.txt"] }
            try await app.key("escape")
            try await app.waitUntil("closed by Escape") { $0.feature("tags")["pane"]["tag"] == .null }
            #expect(try await app.state().pane.path == fx.path)
            // Escape leaves the list by Back's rule: the file picked in it lives in this folder, so it is still selected here
            #expect(try await app.state().pane.selectedNames == ["Red one.txt"])

            // going somewhere else (a folder, the sidebar) ends the list; Back then goes where history says
            try await app.doubleClick(identifier: Self.entry(fx, "Sub"))
            try await app.waitUntil("in Sub") { $0.pane.folderName == "Sub" }
            try await app.click(identifier: "sidebar.tag:Urgent")
            try await app.waitUntil("the list of Urgent over Sub") { $0.pane.visibleNames == ["Deep.txt", "Work.txt"] }
            try await app.key("cmd+[")
            try await app.waitUntil("Sub again") { $0.feature("tags")["pane"]["tag"] == .null && $0.pane.folderName == "Sub" }
            try await app.key("cmd+[")
            try await app.waitUntil("the first folder again") { $0.pane.path == fx.path }
            try await app.click(identifier: "sidebar.tag:Blue")
            try await app.waitUntil("the list of Blue") { $0.pane.visibleNames == ["Many.txt"] }
            try await app.click(identifier: "sidebar:\(try await app.state().feature("favorites")["items"].array.first?["path"].string ?? "")")
            try await app.waitUntil("navigated away") { $0.feature("tags")["pane"]["tag"] == .null && $0.pane.path != fx.path }
            els = try await app.elements()
        }
    }

    // MARK: File ▸ Tags… and its popover

    static func selectOnly(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String) async throws {
        try await app.click(identifier: Self.entry(fx, name))
        try await app.waitUntil("\(name) is selected") { $0.pane.selectedNames == [name] }
    }

    @Test("File ▸ Tags… opens a popover on the selection: type a tag and press Return, pick one from the list, remove one — the file's real tags change")
    func thePopover() async throws {
        let fx = try Self.makeTagged()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_SPOTLIGHT_ROOT": fx.path]) { app in
            // nothing selected: the menu line is dimmed
            let none = try await app.menu(["File", "Tags…"], perform: false)
            #expect(none.found && !none.enabled, "Tags… needs a selection")

            try await Self.selectOnly(app, fx, "Plain.txt")
            let item = try await app.menu(["File", "Tags…"], perform: false)
            #expect(item.enabled)
            try await app.menu(["File", "Tags…"])
            try await app.waitUntil("the popover is open") { $0.feature("tags")["popover"]["open"].bool == true }
            #expect(try await app.tagsState()["popover"]["title"].string == "Tags for “Plain.txt”")
            #expect(try await app.tagsState()["popover"]["tokens"].strings == [])

            // type a new tag and press Return: a token, and the tag is on the file
            try await app.popoverType("Project")
            try await app.popoverKey("return")
            try await app.waitUntil("Project is on the file") { _ in Tagging.names(fx.path("Plain.txt")) == ["Project"] }
            #expect(try await app.tagsState()["popover"]["tokens"].strings == ["Project"])

            // the list under the field: pick a colour with a click
            let row = try #require(try await app.popoverElement(identifier: "tags.popover.row:Green"))
            #expect(row.value == "off")
            try await app.popoverClick(identifier: "tags.popover.row:Green")
            try await app.waitUntil("Green is on the file") { _ in Set(Tagging.names(fx.path("Plain.txt"))) == ["Project", "Green"] }
            #expect(try await app.popoverElement(identifier: "tags.popover.row:Green")?.value == "on")
            #expect(Tagging.raw(fx.path("Plain.txt")).contains("Green\n2"), "a standard tag keeps its colour digit on disk: \(Tagging.raw(fx.path("Plain.txt")))")

            // a second click on a tag the file has takes it off ...
            try await app.popoverClick(identifier: "tags.popover.row:Green")
            try await app.waitUntil("Green is gone") { _ in Tagging.names(fx.path("Plain.txt")) == ["Project"] }
            #expect(try await app.popoverElement(identifier: "tags.popover.row:Green")?.value == "off")

            // ... and so does Delete in the field (it removes the last token)
            try await app.popoverClick(identifier: "tags.popover.row:Blue")
            try await app.waitUntil("Blue is on the file") { _ in Set(Tagging.names(fx.path("Plain.txt"))) == ["Project", "Blue"] }
            try await app.popoverKey("delete")
            try await app.waitUntil("Blue is gone") { _ in Tagging.names(fx.path("Plain.txt")) == ["Project"] }
            #expect(try await app.tagsState()["popover"]["tokens"].strings == ["Project"])
            #expect(try await app.popoverElement(identifier: "tags.popover.row:Blue")?.value == "off")
            try await app.popoverScreenshot("T1-tags-popover")
        }
    }

    // MARK: right-click ▸ Tags ▸ (C1's menu, block `tags`)

    static func menuStates(_ app: SuperExplorerApp) async throws -> [String: String] {
        var states: [String: String] = [:]
        for item in try await app.tagsState()["menu"].array { states[item["title"].string ?? ""] = item["state"].string }
        return states
    }

    /// Right-click a row (a real mouse event) and wait for the menu it built — an e2e app does not show it; the driver reaches it as
    /// `["Context Menu", …]`. Answers the menu's outline.
    @discardableResult
    static func rightClick(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String) async throws -> [String] {
        let before = try await app.state().feature("contextmenu")["popups"].int ?? 0
        try await app.rightClick(identifier: Self.entry(fx, name))
        try await app.waitUntil("the menu was built") { ($0.feature("contextmenu")["popups"].int ?? 0) > before }
        return try await app.state().feature("contextmenu")["lastOutline"].strings
    }

    /// No `com.apple.metadata:_kMDItemUserTags` attribute at all (not an empty list).
    static func hasNoTagAttribute(_ path: String) -> Bool {
        getxattr(path, "com.apple.metadata:_kMDItemUserTags", nil, 0, 0, 0) < 0 && errno == ENOATTR
    }

    @Test("right-click ▸ Tags ▸ the colours as checkmark lines (a dash for some): choosing one tags every selected file, choosing it again takes it off")
    func theContextMenu() async throws {
        let fx = try Self.makeTagged()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_SPOTLIGHT_ROOT": fx.path]) { app in
            let outline = try await Self.rightClick(app, fx, "Plain.txt")
            #expect(outline.suffix(2) == ["-", "Tags"], "Tags ▸ is the menu's last block, after a divider: \(outline)")
            let titles = try await app.tagsState()["menu"].array.compactMap { $0["title"].string }
            #expect(titles == ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray", "Tags…"], "seven colours, then Tags…: \(titles)")
            #expect(try await app.tagsState()["menu"].array.dropLast().allSatisfy { $0["hasImage"].bool == true }, "each colour line carries its colour chip")
            #expect(try await Self.menuStates(app).values.allSatisfy { $0 == "off" })
            // the background menu has no Tags ▸ (nothing is selected)
            try await app.click(x: 560, y: 580, button: .right)
            try await app.waitUntil("the background menu was built") { !$0.feature("contextmenu")["lastOutline"].strings.contains("Tags") }

            // one click on a colour tags the file; the real tag is on disk
            try await Self.rightClick(app, fx, "Plain.txt")
            #expect(try await app.menu(["Context Menu", "Tags", "Red"]).performed)
            try await app.waitUntil("Plain.txt is red") { _ in Tagging.names(fx.path("Plain.txt")) == ["Red"] }
            try await Self.rightClick(app, fx, "Plain.txt")
            #expect(try await Self.menuStates(app)["Red"] == "on")
            #expect(try await app.menu(["Context Menu", "Tags", "Red"], perform: false).checked)
            // the same line again takes it off — and the attribute goes with the last tag, not an empty list
            #expect(try await app.menu(["Context Menu", "Tags", "Red"]).performed)
            // (waited for, not read once: the write is the system's setter — which leaves an empty list — and then the removal)
            try await app.waitUntil("Plain.txt is untagged and the tag attribute is removed") { _ in
                Tagging.names(fx.path("Plain.txt")).isEmpty && Self.hasNoTagAttribute(fx.path("Plain.txt"))
            }

            // two files, only one of them red: a dash; choosing the line gives the other one the tag too
            try await app.click(identifier: Self.entry(fx, "Red one.txt"))
            try await app.click(identifier: Self.entry(fx, "Plain.txt"), modifiers: [.cmd])
            try await app.waitUntil("two selected") { Set($0.pane.selectedNames) == ["Red one.txt", "Plain.txt"] }
            try await Self.rightClick(app, fx, "Plain.txt")
            #expect(try await app.state().pane.selectedNames.count == 2, "right-clicking one of the selected files keeps both")
            #expect(try await Self.menuStates(app)["Red"] == "mixed")
            #expect(try await app.menu(["Context Menu", "Tags", "Red"]).performed)
            try await app.waitUntil("both are red") { _ in Tagging.names(fx.path("Plain.txt")) == ["Red"] && Tagging.names(fx.path("Red one.txt")) == ["Red"] }

            // a file's own named tags are listed (and ticked) too, with their colour; it keeps them when a colour is added
            try await Self.rightClick(app, fx, "Work.txt")
            let states = try await Self.menuStates(app)
            #expect(states["Urgent"] == "on" && states["Clients"] == "on" && states["Red"] == "off", "\(states)")
            #expect(try await app.menu(["Context Menu", "Tags", "Blue"]).performed)
            try await app.waitUntil("Work.txt is blue too") { _ in Set(Tagging.names(fx.path("Work.txt"))) == ["Urgent", "Clients", "Blue"] }
            #expect(Tagging.raw(fx.path("Work.txt")).contains("Urgent\n6"), "Urgent kept its red: \(Tagging.raw(fx.path("Work.txt")))")

            // "Tags…" opens the popover on the right-clicked file
            try await Self.rightClick(app, fx, "Both.txt")
            #expect(try await app.menu(["Context Menu", "Tags", "Tags…"]).performed)
            try await app.waitUntil("the popover is open") { $0.feature("tags")["popover"]["open"].bool == true }
            #expect(try await app.tagsState()["popover"]["title"].string == "Tags for “Both.txt”")
            #expect(try await app.tagsState()["popover"]["tokens"].strings == ["Clients"])
        }
    }

    @Test("⌘Z undoes a tag edit in Finder's words (\"Undo Add Tag “Blue”\"), puts back exactly what the files held, and ⇧⌘Z does it again")
    func undoAndRedo() async throws {
        let fx = try Self.makeTagged()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_SPOTLIGHT_ROOT": fx.path]) { app in
            // two files, one with a custom red tag: add Blue to both
            try await app.click(identifier: Self.entry(fx, "Work.txt"))
            try await app.click(identifier: Self.entry(fx, "Plain.txt"), modifiers: [.cmd])
            try await app.waitUntil("two selected") { Set($0.pane.selectedNames) == ["Work.txt", "Plain.txt"] }
            try await Self.rightClick(app, fx, "Plain.txt")
            #expect(try await app.menu(["Context Menu", "Tags", "Blue"]).performed)
            try await app.waitUntil("both are blue") { _ in Tagging.names(fx.path("Plain.txt")) == ["Blue"] && Tagging.names(fx.path("Work.txt")).contains("Blue") }
            try await app.waitUntil("Edit ▸ Undo names it") { $0.feature("undo")["undoTitle"].string == "Undo Add Tag “Blue”" }

            #expect(try await app.command("edit.undo"))
            // an undo that takes the last tag off leaves no attribute (waited for: the setter's empty list, then the removal)
            try await app.waitUntil("Blue is off both again") { _ in Self.hasNoTagAttribute(fx.path("Plain.txt")) && !Tagging.names(fx.path("Work.txt")).contains("Blue") }
            try await app.waitUntil("the step is finished") { $0.feature("undo")["busy"].bool == false }
            #expect(Tagging.raw(fx.path("Work.txt")) == ["Urgent\n6", "Clients\n0"], "exactly what it held, custom colour and all: \(Tagging.raw(fx.path("Work.txt")))")
            // the list follows: Plain.txt has no dot any more (rows wearing dots, L1's seam)
            try await app.waitUntil("the dots follow") { !$0.feature("list")["accessories"].strings.contains("Plain.txt") }
            // (Undo and Redo are dimmed while a step is being written, like U1's: `canRedo` is "offered and not busy")
            try await app.waitUntil("Redo is offered") { $0.feature("undo")["redoTitle"].string == "Redo Add Tag “Blue”" && $0.feature("undo")["canRedo"].bool == true }

            #expect(try await app.command("edit.redo"))
            try await app.waitUntil("Blue is back on both") { _ in Tagging.names(fx.path("Plain.txt")) == ["Blue"] && Tagging.names(fx.path("Work.txt")).contains("Blue") }
            try await app.waitUntil("Undo is offered again") { $0.feature("undo")["canUndo"].bool == true }

            // a file whose tags changed since is left alone by the undo
            try Tagging.set(["Green"], on: fx.path("Plain.txt"))
            #expect(try await app.command("edit.undo"))
            try await app.waitUntil("the undo ran") { ($0.feature("tags")["store"]["undoRestores"].int ?? 0) >= 3 }
            try await app.waitUntil("Work.txt lost Blue") { _ in !Tagging.names(fx.path("Work.txt")).contains("Blue") }
            #expect(Tagging.names(fx.path("Plain.txt")) == ["Green"], "changed since: not touched")

            // and a step none of whose files still holds what the edit left can never apply: it leaves the history (U1's "stale")
            try await app.waitUntil("Redo is offered") { $0.feature("undo")["canRedo"].bool == true }
            try Tagging.set(["Yellow"], on: fx.path("Work.txt"))
            #expect(try await app.command("edit.redo"))
            try await app.waitUntil("the step is gone from both sides") {
                ($0.feature("tags")["store"]["undoRestores"].int ?? 0) >= 4 && $0.feature("undo")["canRedo"].bool == false
                    && $0.feature("undo")["canUndo"].bool == false && $0.feature("undo")["busy"].bool == false
            }
            #expect(Tagging.names(fx.path("Work.txt")) == ["Yellow"] && Tagging.names(fx.path("Plain.txt")) == ["Green"], "nothing was written")
        }
    }

    @Test("a file whose tags cannot be written (locked) is left as it was and the sheet says why in plain words")
    func aLockedFileSaysWhy() async throws {
        let fx = try Self.makeTagged()
        let locked = fx.path("Red one.txt")
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked)
            fx.delete()
        }
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked)
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_SPOTLIGHT_ROOT": fx.path]) { app in
            try await Self.rightClick(app, fx, "Red one.txt")
            #expect(try await app.menu(["Context Menu", "Tags", "Blue"]).performed)
            try await app.waitUntil("the sheet says why") { $0.feature("sidebar")["alert"]["title"].string != nil }
            let alert = try await app.state().feature("sidebar")["alert"]
            #expect(alert["title"].string == "The tags of “Red one.txt” can’t be changed.")
            #expect(alert["detail"].string == "“Red one.txt” is locked. Unlock it in Get Info to change its tags.")
            #expect(try await app.tagsState()["store"]["failures"].int == 1)
            #expect(Tagging.raw(locked) == ["Red\n6"], "the locked file kept its tags")
            #expect(try await app.command("sidebar.alert-default"))
            try await app.waitUntil("the sheet is gone") { $0.feature("sidebar")["alert"]["title"].string == nil }
        }
    }

    @Test("Get Info shows the item's tags with their colours (I1's Tags line), and follows a change made from the menu")
    func getInfoShowsTheTags() async throws {
        let fx = try Self.makeTagged()
        defer { fx.delete() }
        // the screenshot must not show the account that runs the test (I1's mask: "demo" / "staff")
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_SPOTLIGHT_ROOT": fx.path, "SE_GETINFO_MASK_NAMES": "1"]) { app in
            try await Self.selectOnly(app, fx, "Work.txt")
            try await app.key("cmd+i")
            let path = fx.path("Work.txt")
            try await app.waitUntil("the info window has read Work.txt") {
                $0.feature("get-info")["windows"].array.contains { $0["targets"].strings == [path] && $0["hasLoaded"].bool == true }
            }
            let number = try #require(try await app.state().feature("get-info")["windows"].array.first?["windowNumber"].int)
            let info = app.overlay(number)
            let row = try await info.waitForElement(identifier: "get-info.row.tags")
            #expect(row.text == "Tags: Urgent, Clients", "VoiceOver reads the names: \(row.text)")
            #expect(try await app.state().feature("get-info")["windows"].array.first?["rows"]["tags"].string == nil, "I1's plain line stepped aside")

            // tagged from the right-click menu: the open window follows
            try await Self.rightClick(app, fx, "Work.txt")
            #expect(try await app.menu(["Context Menu", "Tags", "Green"]).performed)
            for _ in 0..<50 {
                if try await info.element(identifier: "get-info.row.tags")?.text == "Tags: Urgent, Clients, Green" { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(try await info.element(identifier: "get-info.row.tags")?.text == "Tags: Urgent, Clients, Green")
            _ = try? await info.waitForElement(identifier: "get-info.preview")  // the picture, so the screenshot has no hole
            try await info.screenshot("T1-tags-get-info")
        }
    }

    // MARK: changes made behind the app's back, Quick Look, a list that follows the tags

    @Test("tags changed outside the app (Finder, a terminal) show up: dots appear and go, a mixed selection shows in the popover as a dash")
    func changesFromOutside() async throws {
        let fx = try Self.makeTagged()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_SPOTLIGHT_ROOT": fx.path]) { app in
            try await Self.showIcons(app)
            try await app.waitUntil("Red one wears its dot") { $0.feature("tags")["dots"].array.contains { ($0["path"].string ?? "").hasSuffix("Red one.txt") } }
            #expect(try await app.dots(for: fx.path("Plain.txt")) == [])

            // another program tags a file: the dot appears without a click
            try Tagging.set(["Blue"], on: fx.path("Plain.txt"))
            try await app.waitUntil("Plain.txt gets a blue dot") { $0.feature("tags")["dots"].array.contains { $0["path"].string == fx.path("Plain.txt") && $0["dots"].strings == ["Blue"] } }
            // and takes another one's tags away
            try Tagging.set([], on: fx.path("Red one.txt"))
            try await app.waitUntil("Red one loses its dot") { !$0.feature("tags")["dots"].array.contains { ($0["path"].string ?? "").hasSuffix("Red one.txt") } }

            // two files selected, one has Blue and one does not: the popover lists Blue as "some" (a dash), and a click gives both of them the tag
            try await app.click(identifier: Self.entry(fx, "Plain.txt"))
            try await app.click(identifier: Self.entry(fx, "Both.txt"), modifiers: [.cmd])
            try await app.waitUntil("two selected") { Set($0.pane.selectedNames) == ["Plain.txt", "Both.txt"] }
            try await app.menu(["File", "Tags…"])
            try await app.waitUntil("the popover is open") { $0.feature("tags")["popover"]["open"].bool == true }
            #expect(try await app.tagsState()["popover"]["title"].string == "Tags for 2 items")
            #expect(try await app.tagsState()["popover"]["tokens"].strings == [], "no tag is on both")
            #expect(try await app.popoverElement(identifier: "tags.popover.row:Blue")?.value == "mixed")
            #expect(try await app.popoverElement(identifier: "tags.popover.row:Clients")?.value == "mixed")
            try await app.popoverClick(identifier: "tags.popover.row:Blue")
            try await app.waitUntil("both are blue") {  _ in Tagging.names(fx.path("Plain.txt")) == ["Blue"] && Set(Tagging.names(fx.path("Both.txt"))) == ["Clients", "Blue"] }
            #expect(try await app.popoverElement(identifier: "tags.popover.row:Blue")?.value == "on")
            #expect(Tagging.raw(fx.path("Both.txt")).sorted() == ["Blue\n4", "Clients\n0"], "the other tag is kept, with its own colour: \(Tagging.raw(fx.path("Both.txt")))")
        }
    }

    @Test("in a tag's list: Quick Look and the selection work, and a file that loses the tag leaves the list")
    func theListFollowsTheTags() async throws {
        let fx = try Self.makeTagged()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_SPOTLIGHT_ROOT": fx.path]) { app in
            try await app.waitUntil("Urgent is listed") { $0.feature("tags")["sidebar"].array.contains { $0["name"].string == "Urgent" } }
            try await Self.showEveryTag(app)
            try await app.click(identifier: "sidebar.tag:Urgent")
            try await app.waitUntil("the list of Urgent") { $0.pane.visibleNames == ["Deep.txt", "Work.txt"] }

            // Space opens Quick Look on the file in the list (the file lives in the tag's list, not in the pane's folder)
            try await app.click(identifier: Self.entry(fx, "Sub/Deep.txt"))
            try await app.waitUntil("selected") { $0.pane.selectedNames == ["Deep.txt"] }
            _ = try await app.key("space")
            try await app.waitUntil("Quick Look shows Deep.txt") { $0.feature("quicklook")["current"].string == fx.path("Sub/Deep.txt") }
            // (closing the panel again is Q1's business; it stays up while the rest of this test runs)
            #expect(try await app.state().feature("quicklook")["items"].strings == [fx.path("Sub/Deep.txt")])

            // File ▸ Tags… on that file, take Urgent off: it leaves the list and the selection with it
            try await app.menu(["File", "Tags…"])
            try await app.waitUntil("the popover is open") { $0.feature("tags")["popover"]["open"].bool == true }
            #expect(try await app.tagsState()["popover"]["tokens"].strings == ["Urgent"])
            try await app.popoverClick(identifier: "tags.popover.row:Urgent")
            try await app.waitUntil("Deep.txt left the list") { $0.pane.visibleNames == ["Work.txt"] }
            #expect(try await app.state().pane.selection.isEmpty, "a file that is no longer listed is no longer selected")
            #expect(Tagging.names(fx.path("Sub/Deep.txt")) == [])
            try await app.waitForText(identifier: "tags.banner.count", equals: "1 item")
            try await app.waitForText(identifier: "status.item-count", equals: "1 item")
        }
    }

    // MARK: pictures

    @Test("screenshots: the dots in the icon view and a tag's list, light and dark")
    func screenshots() async throws {
        for appearance in [Appearance.light, .dark] {
            let fx = try Self.makeTagged()
            defer { fx.delete() }
            let suffix = appearance == .dark ? "-dark" : ""
            try await SuperExplorerApp.withApp(startPath: fx.path, appearance: appearance, env: ["SE_SPOTLIGHT_ROOT": fx.path]) { app in
                try await Self.showIcons(app)
                try await app.waitUntil("the dots arrive") { $0.feature("tags")["dots"].array.count >= 3 }
                try await app.waitUntil("Urgent is red") {
                    $0.feature("tags")["sidebar"].array.first { $0["name"].string == "Urgent" }?["color"].string == "Red"
                }
                // the whole Tags section in the picture (it is the last one of the sidebar)
                try await Self.showEveryTag(app)
                try await app.click(identifier: Self.entry(fx, "Many.txt"))
                try await app.waitUntil("selected") { $0.pane.selectedNames == ["Many.txt"] }
                try await app.screenshot("T1-tags\(suffix)")
                try await app.click(identifier: "sidebar.tag:Urgent")
                try await app.waitUntil("the list of Urgent") { $0.pane.visibleNames == ["Deep.txt", "Work.txt"] }
                try await app.waitUntil("the dots of the listed files") { $0.feature("tags")["dots"].array.count >= 2 }
                try await app.screenshot("T1-tags-list\(suffix)")
            }
        }
    }

    // MARK: a tag's list and a search take turns (S1 + T1)

    @Test("a tag's list and a search take turns — each one closes the other — and Back closes whichever is open before it touches the history")
    func aTagListAndASearchTakeTurns() async throws {
        let fx = try Self.makeTagged()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_SPOTLIGHT_ROOT": fx.path]) { app in
            try await app.waitUntil("the named tags are listed") { $0.feature("tags")["sidebar"].array.count == 9 }
            try await Self.showEveryTag(app)

            // a search typed while a tag's list is open takes its place …
            try await app.click(identifier: "sidebar.tag:Urgent")
            try await app.waitUntil("the list of Urgent") { $0.pane.visibleNames == ["Deep.txt", "Work.txt"] }
            try await app.searchFor("Plain")
            #expect(try await app.tagsState()["pane"]["tag"] == .null, "the search ended the list")
            #expect(try await app.search()["results"].strings.map { ($0 as NSString).lastPathComponent } == ["Plain.txt"])
            // … and Back closes the search; the folder is shown (not the list the search replaced), still the same folder
            try await app.key("cmd+[")
            try await app.waitUntil("the folder is back") { $0.feature("search")["active"].bool == false && $0.pane.visibleNames.contains("Many.txt") }
            #expect(try await app.state().pane.path == fx.path)
            #expect(try await app.tagsState()["pane"]["tag"] == .null)

            // a tag clicked while a search is open takes ITS place: the list shows, the search is over, the folder does not come back
            try await app.searchFor("Plain")
            try await app.click(identifier: "sidebar.tag:Urgent")
            try await app.waitUntil("the list of Urgent over the search") {
                $0.pane.visibleNames == ["Deep.txt", "Work.txt"] && $0.feature("search")["active"].bool == false
            }
            // give the search's own clean-up (it puts the folder back when its session ends) time to run: the list must stay
            try await Task.sleep(for: .milliseconds(400))
            #expect(try await app.state().pane.visibleNames == ["Deep.txt", "Work.txt"], "the search's ending did not put the folder back")
            #expect(try await app.tagsState()["pane"]["tag"].string == "Urgent")
            // one Back closes the list; the folder is where it was
            try await app.key("cmd+[")
            try await app.waitUntil("the folder is back again") { $0.feature("tags")["pane"]["tag"] == .null && $0.pane.visibleNames.contains("Many.txt") }
            #expect(try await app.state().pane.path == fx.path)
            #expect(try await app.state().pane.canGoBack == false, "nothing left to go back to: both overlays are closed")
        }
    }

    // MARK: the list view (L1's row-style seam)

    static func showList(_ app: SuperExplorerApp) async throws {
        try await app.key("cmd+2")
        try await app.waitUntil("the pane shows the list") { $0.pane.viewMode == "list" }
    }

    @Test("the list view: the dots after the name and the names in the Tags column, in a folder and in a tag's list, following the tags")
    func theListView() async throws {
        let fx = try Self.makeTagged()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_SPOTLIGHT_ROOT": fx.path]) { app in
            try await Self.showList(app)
            try await app.command("list.column.tags")
            _ = try await app.waitForElementList("the Tags column shows") { $0.contains { $0.text == "Tags" } }
            try await app.waitUntil("the dots arrive") { $0.feature("list")["accessories"].strings == ["Many.txt", "Red one.txt", "Work.txt"] }
            // the Tags column names every tag, with or without a colour
            let many = try await app.elements().cells(ofRow: Self.entry(fx, "Many.txt"))
            #expect(many.last == "Red, Orange, Blue, Green", "all four names, though only three dots fit: \(many)")
            #expect(try await app.elements().cells(ofRow: Self.entry(fx, "Both.txt")).last == "Clients", "a colourless tag has a name but no dot")
            #expect(try await app.elements().cells(ofRow: Self.entry(fx, "Work.txt")).last == "Urgent, Clients")
            // VoiceOver reads the tags with the name
            let row = try await app.elements().subtree(of: Self.entry(fx, "Many.txt")).map { "\($0.role)|\($0.identifier)|\($0.text)" }
            #expect(row.contains { $0.contains("Tags: Red, Orange, Blue, Green") }, "the row says its tags: \(row)")

            // a tag set from outside shows without anyone touching the list
            try Tagging.set(["Green"], on: fx.path("Plain.txt"))
            try await app.waitUntil("Plain.txt got its dot") { $0.feature("list")["accessories"].strings.contains("Plain.txt") }
            #expect(try await app.elements().cells(ofRow: Self.entry(fx, "Plain.txt")).last == "Green")
            // … and one taken off from outside goes
            try Tagging.set([], on: fx.path("Red one.txt"))
            try await app.waitUntil("Red one.txt lost its dot") { !$0.feature("list")["accessories"].strings.contains("Red one.txt") }

            // a tag's list in the list view: its files, their dots, Back closes it
            try await Self.showEveryTag(app)
            try await app.click(identifier: "sidebar.tag:Urgent")
            try await app.waitUntil("the list of Urgent") { $0.pane.visibleNames == ["Deep.txt", "Work.txt"] }
            try await app.waitUntil("their dots") { $0.feature("list")["accessories"].strings == ["Deep.txt", "Work.txt"] }
            try await app.key("cmd+[")
            try await app.waitUntil("back in the folder") { $0.feature("tags")["pane"]["tag"] == .null && $0.pane.visibleNames.contains("Plain.txt") }

            // File ▸ Tags… on Both.txt: the row gets its dot at once
            try await Self.selectOnly(app, fx, "Both.txt")
            try await app.menu(["File", "Tags…"])
            try await app.waitUntil("the popover is open") { $0.feature("tags")["popover"]["open"].bool == true }
            try await app.popoverClick(identifier: "tags.popover.row:Blue")
            try await app.waitUntil("Both.txt got a blue dot") { $0.feature("list")["accessories"].strings.contains("Both.txt") }
            #expect(try await app.elements().cells(ofRow: Self.entry(fx, "Both.txt")).last == "Clients, Blue")
        }
    }

    @Test("screenshots: the list view with dots and the Tags column, light and dark")
    func listScreenshots() async throws {
        for appearance in [Appearance.light, .dark] {
            let fx = try Self.makeTagged()
            defer { fx.delete() }
            let suffix = appearance == .dark ? "-dark" : ""
            try await SuperExplorerApp.withApp(startPath: fx.path, appearance: appearance, env: ["SE_SPOTLIGHT_ROOT": fx.path]) { app in
                try await Self.showList(app)
                try await app.command("list.column.tags")
                try await app.waitUntil("the dots arrive") { $0.feature("list")["accessories"].strings == ["Many.txt", "Red one.txt", "Work.txt"] }
                try await app.click(identifier: Self.entry(fx, "Work.txt"))
                try await app.waitUntil("selected") { $0.pane.selectedNames == ["Work.txt"] }
                try await app.screenshot("T1-tags-list-view\(suffix)")
            }
        }
    }
}
