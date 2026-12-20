import AppKit
import E2EKit
import Foundation
import Testing

/// DS1 — the Drop Stack. Every test launches the real `dist/Super Explorer.app` on a fixture (`SE_HOME` = a fixture too) with its own settings
/// folder, so the developer's real stack is never read or written. A test cannot start a native drag session into the card, so the drop
/// goes through D1's seam (`dragdrop.e2e-drop`, e2e only) aimed at the card's own frame: AppKit's destination lookup finds the SwiftUI drop
/// site and calls what a drag would call. Dragging the stack OUT is a real mouse drag from the card's fan into a folder row — AppKit
/// starts a real session and D1's destination answers it. "Move all to…" / "Copy all to…" ask for a folder with an open panel that a test
/// cannot press, so the choice comes from `<userData>/e2e-dropstack-pick.json` (the launcher's app picker works the same way).
@Suite("DS1 · Drop Stack", .serialized)
struct DS1_DropStackTests {
    // MARK: world

    struct World: Sendable {
        let fx: Fixture
        let home: Fixture
        let trash: Fixture
        let userData: URL

        static let tree: [String: Fixture.Node] = [
            "A/one.txt": "one", "A/two.txt": "two", "A/sub/deep.txt": "deep", "B/three.txt": "three", "B/four.md": "four",
            "Dest": .folder, "Other": .folder,
        ]

        init(_ tree: [String: Fixture.Node] = World.tree) throws {
            fx = try Fixture.make(tree)
            home = try Fixture.makeHome()
            trash = try Fixture.make([:], prefix: "se-fixture-trash")
            userData = URL(fileURLWithPath: "/private/tmp/se-DS1-ud-\(String(UUID().uuidString.lowercased().prefix(8)))")
            try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)
        }

        func delete() {
            fx.delete()
            home.delete()
            trash.delete()
            try? FileManager.default.removeItem(at: userData)
        }

        func path(_ relative: String) -> String { fx.path(relative) }
        func exists(_ relative: String) -> Bool { FileManager.default.fileExists(atPath: fx.path(relative)) }
        var settingsFile: URL { userData.appendingPathComponent("settings/dropstack.json") }

        func run<T: Sendable>(
            _ extra: [String: String] = [:], startPath: String? = nil, appearance: Appearance = .light,
            _ body: @Sendable (SuperExplorerApp) async throws -> T
        ) async throws -> T {
            try await SuperExplorerApp.withApp(
                startPath: startPath ?? fx.path, home: home.path, userData: userData.path, appearance: appearance,
                env: ["SE_TRASH_DIR": trash.path].merging(extra) { $1 }, body)
        }

        /// The next "Move all to…" / "Copy all to…" picker answers with this folder (the panel is another process: a test cannot press it).
        func answerPicker(with folder: String) throws {
            try JSONSerialization.data(withJSONObject: ["path": folder]).write(to: userData.appendingPathComponent("e2e-dropstack-pick.json"))
        }

        func savedFile() throws -> [String: Any] {
            let data = try Data(contentsOf: settingsFile)
            return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        }
    }

    // MARK: driving

    static func stack(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("dropstack") }

    static func paths(_ app: SuperExplorerApp) async throws -> [String] { try await stack(app)["items"].array.map { $0["path"].string ?? "" } }

    /// Wait until the stack holds exactly these paths, in this order.
    static func waitForStack(_ app: SuperExplorerApp, _ paths: [String], timeout: TimeInterval = 8) async throws {
        try await app.waitUntil(timeout: timeout, "the Drop Stack holds \(paths.map { ($0 as NSString).lastPathComponent })") {
            $0.feature("dropstack")["items"].array.map { $0["path"].string ?? "" } == paths
        }
    }

    /// One drop (or hover) of `paths` on the middle of the card, through D1's seam. `source`: "own" = a drag started in Hap, "foreign" = Finder.
    @discardableResult
    static func dropOnCard(
        _ app: SuperExplorerApp, _ world: World, _ paths: [String], source: String = "own", modifiers: [String] = []
    ) async throws -> JSONValue {
        guard let card = try await app.element(identifier: "dropstack.card") else {
            throw NSError(domain: "DS1", code: 1, userInfo: [NSLocalizedDescriptionKey: "no Drop Stack card on screen"])
        }
        let job: [String: Any] = [
            "urls": paths, "source": source, "modifiers": modifiers, "phase": "drop", "target": ["point": [card.frame.midX, card.frame.midY]],
        ]
        try JSONSerialization.data(withJSONObject: job).write(to: world.userData.appendingPathComponent("e2e-drop.json"))
        #expect(try await app.command("dragdrop.e2e-drop"))
        let outcome = try await app.state().feature("dragdrop")["e2e"]
        #expect(outcome["error"].string == nil, "the seam failed: \(outcome)")
        return outcome
    }

    /// A click on one of the card's controls, once it stands still: the card is a row of the sidebar list, and the list glides a row whose
    /// height changed (items came, a status line appeared) to its new size — a click aimed at a control that is still moving lands beside it.
    static func pressButton(_ app: SuperExplorerApp, _ identifier: String) async throws {
        var last = try await app.waitForElement("\(identifier) on screen") { $0.identifier == identifier }.frame
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            try await Task.sleep(for: .milliseconds(60))
            guard let now = try await app.element(identifier: identifier)?.frame else { continue }
            if now == last { break }
            last = now
        }
        try await app.click(identifier: identifier)
    }

    /// Choose a title of the right-click menu of the focused pane through the seam (the real menu is modal).
    static func chooseContextItem(_ app: SuperExplorerApp, _ world: World, _ title: String?) async throws -> [String] {
        let json = title.map { #"{"title": "\#($0)"}"# } ?? "{}"
        try Data(json.utf8).write(to: world.userData.appendingPathComponent("e2e-context-menu.json"))
        _ = try await app.command("sidebar.e2e-context-menu")
        return try await app.state().feature("sidebar")["contextMenu"].strings
    }

    static func select(_ app: SuperExplorerApp, _ world: World, _ relatives: [String]) async throws {
        for (i, relative) in relatives.enumerated() {
            try await app.click(identifier: "entry:\(world.path(relative))", modifiers: i == 0 ? [] : [.cmd])
        }
        let names = Set(relatives.map { ($0 as NSString).lastPathComponent })
        try await app.waitUntil("\(names) selected") { Set($0.pane.selectedNames) == names }
    }

    // MARK: the card

    @Test("The empty card is the first thing in the sidebar: a dashed drop zone that says what it is for")
    func emptyCard() async throws {
        let world = try World()
        defer { world.delete() }
        try await world.run { app in
            let card = try await app.waitForElement("the Drop Stack card") { $0.identifier == "dropstack.card" }
            let empty = try await app.waitForElement("the empty zone") { $0.identifier == "dropstack.empty" }
            #expect(empty.text.contains("Drag files here to collect them, then move them together"), "\(empty.text)")
            // above Favorites
            let favorite = try await app.waitForElement("a favourite") { $0.identifier == "sidebar:\(world.home.path("Documents"))" }
            #expect(card.frame.minY < favorite.frame.minY, "the card is above Favorites: \(card.frame) vs \(favorite.frame)")
            // nothing to act on yet
            let ids = try await app.elements().map(\.identifier)
            #expect(!ids.contains("dropstack.move-all") && !ids.contains("dropstack.clear"))
            let state = try await Self.stack(app)
            #expect(state["count"].int == 0 && state["saved"].bool == false, "an empty stack writes nothing")
            // the File menu has no stack commands with an empty stack (their lines are hidden), and "Add to Drop Stack" is dimmed: nothing selected
            for title in ["Move Drop Stack to…", "Copy Drop Stack to…", "Clear Drop Stack", "Keep Drop Stack After Moving"] {
                let line = try await app.menu(["File", title], perform: false)
                #expect(line.found && line.hidden, "\(title): \(line)")
            }
            let add = try await app.menu(["File", "Add to Drop Stack"], perform: false)
            #expect(add.found && !add.enabled, "\(add)")
        }
    }

    // MARK: collecting

    @Test("A drop on the card collects items from two folders, in order, and moves nothing; the same item twice is one item")
    func dropCollects() async throws {
        let world = try World()
        defer { world.delete() }
        try await world.run { app in
            let journalBefore = try await app.state().feature("fileops")["journal"].array.count
            var outcome = try await Self.dropOnCard(app, world, [world.path("A/one.txt")])
            #expect(outcome["operation"].string == "copy", "the card answers with a + cursor, never a move: \(outcome)")
            #expect(outcome["performed"].bool == true, "\(outcome)")
            try await Self.waitForStack(app, [world.path("A/one.txt")])
            // from a second folder, as Finder would drag it
            outcome = try await Self.dropOnCard(app, world, [world.path("B/three.txt"), world.path("A/one.txt")], source: "foreign")
            try await Self.waitForStack(app, [world.path("A/one.txt"), world.path("B/three.txt")])
            let state = try await Self.stack(app)
            #expect(state["count"].int == 2 && state["folders"].int == 2)
            #expect(state["summary"].string?.hasPrefix("2 items from 2 folders") == true, "\(state["summary"])")
            #expect(state["items"].array.map { $0["source"].string ?? "" } == ["A", "B"], "each item names the folder it comes from")
            #expect(state["notice"]["text"].string == "Added “three.txt” to the Drop Stack.", "\(state["notice"])")

            // a folder (with its contents), and a folder item nested in nothing
            try await Self.dropOnCard(app, world, [world.path("A/sub")])
            try await Self.waitForStack(app, [world.path("A/one.txt"), world.path("B/three.txt"), world.path("A/sub")])

            // the card shows it: a row per item with its VoiceOver label, ✕, the count badge
            let rows = try await app.elements().filter { $0.identifier.hasPrefix("dropstack.row:") }
            #expect(rows.count == 3, "\(rows.map(\.identifier))")
            let remove = try await app.waitForElement("the ✕ of one.txt") { $0.identifier == "dropstack.remove:\(world.path("A/one.txt"))" }
            #expect(remove.label == "Remove one.txt from Drop Stack", "\(remove.label)")
            try await app.waitForText(identifier: "dropstack.count", equals: "3 items")

            // nothing moved, nothing copied, nothing journaled
            for relative in ["A/one.txt", "A/two.txt", "A/sub/deep.txt", "B/three.txt", "B/four.md"] { #expect(world.exists(relative), "\(relative) is untouched") }
            #expect(try await app.state().feature("fileops")["journal"].array.count == journalBefore, "collecting is no file operation")
            // it is saved at once
            let saved = (try world.savedFile()["items"] as? [[String: Any]])?.compactMap { $0["path"] as? String }
            let current = try await Self.paths(app)
            #expect(saved == current)
        }
    }

    @Test("Right-click ▸ Add to Drop Stack and the command dropstack.add collect the selection; what is in the stack is not offered again")
    func contextMenuAndCommand() async throws {
        let world = try World()
        defer { world.delete() }
        try await world.run(startPath: world.path("A")) { app in
            try await Self.select(app, world, ["A/one.txt", "A/two.txt"])
            var titles = try await Self.chooseContextItem(app, world, nil)
            #expect(titles.contains("Add to Drop Stack"), "the menu has \(titles)")
            titles = try await Self.chooseContextItem(app, world, "Add to Drop Stack")
            try await Self.waitForStack(app, [world.path("A/one.txt"), world.path("A/two.txt")])
            // both are in: the item is no longer offered for the same selection
            titles = try await Self.chooseContextItem(app, world, nil)
            #expect(!titles.contains("Add to Drop Stack"), "already collected: \(titles)")

            // the seam P1 uses: the command, for whatever the active pane has selected — here from another folder
            try await app.doubleClick(identifier: "entry:\(world.path("A/sub"))")
            try await app.waitUntil("in sub") { $0.pane.path == world.path("A/sub") }
            try await Self.select(app, world, ["A/sub/deep.txt"])
            #expect(try await app.command("dropstack.add"))
            try await Self.waitForStack(app, [world.path("A/one.txt"), world.path("A/two.txt"), world.path("A/sub/deep.txt")])
            // File menu: with items it grows the stack commands, and the checkmark follows the saved flag
            for title in ["Move Drop Stack to…", "Copy Drop Stack to…", "Clear Drop Stack", "Keep Drop Stack After Moving"] {
                let line = try await app.menu(["File", title], perform: false)
                #expect(line.found && !line.hidden && line.enabled, "\(title): \(line)")
            }
            #expect(try await app.menu(["File", "Keep Drop Stack After Moving"], perform: false).checked == false)
            // files untouched
            #expect(world.exists("A/one.txt") && world.exists("A/two.txt") && world.exists("A/sub/deep.txt"))
        }
    }

    @Test("The preview pane's More… ▸ Add to Drop Stack collects the selection; what the stack already holds is not offered again")
    func previewPaneAdds() async throws {
        let world = try World()
        defer { world.delete() }
        try await world.run(startPath: world.path("A")) { app in
            // a popup is modal: an e2e app keeps the button's menu for the driver (`["Context Menu", …]`) instead of showing it
            func more() async throws -> [String] {
                let before = try await app.state().feature("contextmenu")["popups"].int ?? 0
                try await app.click(label: "More…", role: "AXButton")
                try await app.waitUntil("the More… menu was built") { ($0.feature("contextmenu")["popups"].int ?? 0) > before }
                return try await app.state().feature("contextmenu")["last"].array.map { $0["title"].string ?? "-" }
            }
            try await Self.select(app, world, ["A/one.txt", "A/two.txt"])
            try await app.waitUntil("the pane shows both") { $0.feature("preview")["title"].string == "2 items" }
            #expect(try await more().first == "Add to Drop Stack", "the first line of More…, before Copy Path")
            #expect(try await app.menu(["Context Menu", "Add to Drop Stack"]).performed)
            try await Self.waitForStack(app, [world.path("A/one.txt"), world.path("A/two.txt")])
            #expect(world.exists("A/one.txt") && world.exists("A/two.txt"), "collecting moves nothing")
            // both are in the stack now: the pane stops offering the line (it follows the stack, no new selection needed)
            try await app.waitUntil("the line is gone") { !$0.feature("preview")["actions"].strings.contains("dropstack.preview.add") }
            #expect(try await more().contains("Add to Drop Stack") == false)
        }
    }

    // MARK: remove and clear

    @Test("✕ removes one item, Clear empties the stack; neither touches a file; both are saved")
    func removeAndClear() async throws {
        let world = try World()
        defer { world.delete() }
        try await world.run { app in
            try await Self.dropOnCard(app, world, [world.path("A/one.txt"), world.path("A/two.txt"), world.path("B/three.txt")])
            try await Self.waitForStack(app, [world.path("A/one.txt"), world.path("A/two.txt"), world.path("B/three.txt")])
            try await Self.pressButton(app, "dropstack.remove:\(world.path("A/two.txt"))")
            try await Self.waitForStack(app, [world.path("A/one.txt"), world.path("B/three.txt")])
            #expect(world.exists("A/two.txt"), "removing from the stack deletes nothing")
            #expect(try await app.element(identifier: "dropstack.row:\(world.path("A/two.txt"))") == nil)
            #expect((try world.savedFile()["items"] as? [[String: Any]])?.count == 2)

            try await Self.pressButton(app, "dropstack.clear")
            try await Self.waitForStack(app, [])
            try await app.waitForElement("the empty zone is back") { $0.identifier == "dropstack.empty" }
            #expect(world.exists("A/one.txt") && world.exists("B/three.txt"))
            #expect((try world.savedFile()["items"] as? [[String: Any]])?.isEmpty == true)
            // collecting again works after a clear
            try await Self.dropOnCard(app, world, [world.path("A/one.txt")])
            try await Self.waitForStack(app, [world.path("A/one.txt")])
        }
    }

    // MARK: moving and copying all

    @Test("Move all to… moves every item into the picked folder (journaled) and empties the stack")
    func moveAll() async throws {
        let world = try World()
        defer { world.delete() }
        try await world.run { app in
            try await Self.dropOnCard(app, world, [world.path("A/one.txt"), world.path("B/three.txt"), world.path("A/sub")])
            try await Self.waitForStack(app, [world.path("A/one.txt"), world.path("B/three.txt"), world.path("A/sub")])
            try world.answerPicker(with: world.path("Dest"))
            try await Self.pressButton(app, "dropstack.move-all")
            try await Self.waitForStack(app, [])
            #expect(world.exists("Dest/one.txt") && world.exists("Dest/three.txt") && world.exists("Dest/sub/deep.txt"), "all three arrived, the folder with its contents")
            #expect(!world.exists("A/one.txt") && !world.exists("B/three.txt") && !world.exists("A/sub"), "moved, not copied")
            let state = try await Self.stack(app)
            #expect(state["lastAsk"]["mode"].string == "move" && state["lastAsk"]["count"].int == 3, "\(state["lastAsk"])")
            #expect(state["notice"]["text"].string == "Moved 3 items to Dest.", "\(state["notice"])")
            // the journal (what ⌘Z reads) knows every item, from → to
            let entry = try #require(try await app.state().feature("fileops")["journal"].array.last { $0["op"].string == "move" })
            #expect(
                Set(entry["items"].array.map { $0["to"].string ?? "" }) == [world.path("Dest/one.txt"), world.path("Dest/three.txt"), world.path("Dest/sub")],
                "\(entry)")
            // the folder the files went into shows them selected, if a pane is there — none is: the stack is empty and saved so
            #expect((try world.savedFile()["items"] as? [[String: Any]])?.isEmpty == true)
        }
    }

    @Test("With “Keep the stack after moving” the items follow to their new place; the choice is saved")
    func moveAllKeep() async throws {
        let world = try World()
        defer { world.delete() }
        try await world.run { app in
            try await Self.dropOnCard(app, world, [world.path("A/one.txt"), world.path("B/three.txt")])
            try await Self.waitForStack(app, [world.path("A/one.txt"), world.path("B/three.txt")])
            try await Self.pressButton(app, "dropstack.keep")
            try await app.waitUntil("keep is on") { $0.feature("dropstack")["keep"].bool == true }
            #expect(try world.savedFile()["keepAfterMove"] as? Bool == true)
            try world.answerPicker(with: world.path("Dest"))
            try await Self.pressButton(app, "dropstack.move-all")
            try await Self.waitForStack(app, [world.path("Dest/one.txt"), world.path("Dest/three.txt")])
            #expect(world.exists("Dest/one.txt") && !world.exists("A/one.txt"))
            // the kept items are real: a second move (to Other) takes them from where they are now
            try world.answerPicker(with: world.path("Other"))
            try await Self.pressButton(app, "dropstack.move-all")
            try await Self.waitForStack(app, [world.path("Other/one.txt"), world.path("Other/three.txt")])
            #expect(world.exists("Other/one.txt") && !world.exists("Dest/one.txt"))
            let state = try await Self.stack(app)
            #expect(state["items"].array.allSatisfy { $0["state"].string == "present" })
        }
    }

    @Test("Copy all to… copies every item, never overwrites (a name taken is numbered), and leaves the stack as it is")
    func copyAll() async throws {
        let world = try World(World.tree.merging(["Dest/one.txt": "already here"]) { $1 })
        defer { world.delete() }
        try await world.run { app in
            try await Self.dropOnCard(app, world, [world.path("A/one.txt"), world.path("B/three.txt")])
            try await Self.waitForStack(app, [world.path("A/one.txt"), world.path("B/three.txt")])
            try world.answerPicker(with: world.path("Dest"))
            try await Self.pressButton(app, "dropstack.copy-all")
            try await app.waitUntil("copied") { _ in world.exists("Dest/three.txt") && world.exists("Dest/one 2.txt") }
            #expect(try String(contentsOfFile: world.path("Dest/one.txt"), encoding: .utf8) == "already here", "nothing is overwritten")
            #expect(try String(contentsOfFile: world.path("Dest/one 2.txt"), encoding: .utf8) == "one")
            #expect(world.exists("A/one.txt") && world.exists("B/three.txt"), "the originals stay")
            try await Self.waitForStack(app, [world.path("A/one.txt"), world.path("B/three.txt")])
            let state = try await Self.stack(app)
            #expect(state["lastAsk"]["mode"].string == "copy")
            #expect(state["notice"]["text"].string == "Copied 2 items to Dest.", "\(state["notice"])")
            let entry = try #require(try await app.state().feature("fileops")["journal"].array.last { $0["op"].string == "copy" })
            #expect(Set(entry["items"].array.map { $0["to"].string ?? "" }) == [world.path("Dest/one 2.txt"), world.path("Dest/three.txt")], "\(entry)")
        }
    }

    @Test("Copy all to… is a transfer (TR1): its row and Cancel are in the toolbar; a cancel leaves what it never reached in the stack, without an error")
    func copyAllIsATransferAndCanBeCancelled() async throws {
        // a move on one disk is a rename (over at once): a copy is what takes long enough to cancel
        let world = try World(World.tree.merging(["Big/big.bin": .sized(6 * 1024 * 1024)]) { $1 })
        defer { world.delete() }
        // SE_COPY_THROTTLE_MS (e2e only): a pause after every 256 KiB a transfer writes, and no clone — so a copy of 6 MB can be watched
        try await world.run(["SE_COPY_THROTTLE_MS": "80"]) { app in
            let items = [world.path("A/one.txt"), world.path("Big/big.bin"), world.path("B/three.txt")]
            try await Self.dropOnCard(app, world, items)
            try await Self.waitForStack(app, items)
            try world.answerPicker(with: world.path("Dest"))
            try await Self.pressButton(app, "dropstack.copy-all")
            try await app.waitUntil("the copy is a transfer that is shown") { $0.feature("transfers")["visible"].int == 1 }
            let row = try await app.state().feature("transfers")["transfers"][0]
            #expect(row["kind"].string == "copy" && row["title"].string == "Copying 3 items to “Dest”", "\(row)")
            let busy = try await Self.stack(app)
            #expect(busy["busy"].bool == true && busy["notice"]["text"].string == "Copying 3 items to “Dest”…", "\(busy["notice"])")
            try await app.waitUntil("big.bin is being written") { ($0.feature("transfers")["transfers"][0]["bytesDone"].double ?? 0) > Double(600 * 1024) }
            try await app.command("transfers.test.cancel-1")
            try await app.waitUntil(timeout: 10, "the stack's transfer is over") { $0.feature("dropstack")["busy"].bool == false }
            // one.txt finished before the cancel, big.bin was in progress (taken away again), three.txt was never started
            #expect(world.exists("Dest/one.txt") && !world.exists("Dest/big.bin") && !world.exists("Dest/three.txt"))
            let state = try await Self.stack(app)
            #expect(state["notice"]["text"].string == "Copied “one.txt” to Dest. Cancelled: 2 items not copied.", "\(state["notice"])")
            #expect(state["notice"]["problem"].bool == false, "a cancel is the user's choice, not a failure")
            #expect(state["items"].array.allSatisfy { ($0["reason"].string ?? "").isEmpty }, "no item carries an error")
            #expect(try await Self.paths(app) == items, "a copy never changes the stack")
        }
    }

    @Test("Cancelling the folder picker does nothing; an item that cannot move stays in the stack with the reason, the rest arrive")
    func failedItemStays() async throws {
        let world = try World(World.tree.merging(["Locked/stuck.txt": "stuck"]) { $1 })
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: world.path("Locked"))
            world.delete()
        }
        try await world.run { app in
            try await Self.dropOnCard(app, world, [world.path("Locked/stuck.txt"), world.path("B/three.txt")])
            try await Self.waitForStack(app, [world.path("Locked/stuck.txt"), world.path("B/three.txt")])
            // no pick file = the user cancelled the panel
            try await Self.pressButton(app, "dropstack.move-all")
            try await Task.sleep(for: .milliseconds(400))
            #expect(world.exists("B/three.txt") && world.exists("Locked/stuck.txt"))
            #expect(try await Self.paths(app).count == 2, "cancelling changes nothing")

            // a folder nobody may take a file out of
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: world.path("Locked"))
            try world.answerPicker(with: world.path("Dest"))
            try await Self.pressButton(app, "dropstack.move-all")
            try await Self.waitForStack(app, [world.path("Locked/stuck.txt")])
            #expect(world.exists("Dest/three.txt") && !world.exists("B/three.txt"), "the one that could move did")
            #expect(world.exists("Locked/stuck.txt") && !world.exists("Dest/stuck.txt"), "the other stayed where it was")
            let state = try await Self.stack(app)
            let reason = state["items"].array.first?["reason"].string ?? ""
            #expect(reason.contains("permission"), "the row says why: \(reason)")
            #expect(state["notice"]["problem"].bool == true && state["notice"]["text"].string?.contains("1 item could not be moved") == true, "\(state["notice"])")
            #expect(state["keep"].bool == false)
        }
    }

    // MARK: staying correct

    @Test("An item that is deleted outside the app is dimmed (“Missing”) for a moment, then leaves the stack with a line that says so")
    func vanishedItem() async throws {
        let world = try World()
        defer { world.delete() }
        // a long linger, so the dimmed state can be seen (the default is under two seconds)
        try await world.run(["SE_DROPSTACK_LINGER_MS": "2500"]) { app in
            try await Self.dropOnCard(app, world, [world.path("A/one.txt"), world.path("B/three.txt")])
            try await Self.waitForStack(app, [world.path("A/one.txt"), world.path("B/three.txt")])
            try FileManager.default.removeItem(atPath: world.path("A/one.txt"))
            try await app.waitUntil(timeout: 6, "one.txt is marked missing") {
                $0.feature("dropstack")["items"].array.first { $0["path"].string == world.path("A/one.txt") }?["state"].string == "missing"
            }
            let row = try await app.waitForElement("the row says it is missing") { $0.identifier == "dropstack.row:\(world.path("A/one.txt"))" }
            #expect(row.label.contains("Missing"), "\(row.label)")
            // it can still be removed by hand, but left alone it goes by itself
            try await Self.waitForStack(app, [world.path("B/three.txt")], timeout: 8)
            let state = try await Self.stack(app)
            #expect(state["notice"]["text"].string == "“one.txt” is not there any more and left the Drop Stack.", "\(state["notice"])")
            #expect(world.exists("B/three.txt"))
        }
    }

    @Test("An item that comes back within the moment is kept (a file an editor replaces is not lost)")
    func briefDisappearance() async throws {
        let world = try World()
        defer { world.delete() }
        try await world.run(["SE_DROPSTACK_LINGER_MS": "3000"]) { app in
            try await Self.dropOnCard(app, world, [world.path("A/one.txt")])
            try await Self.waitForStack(app, [world.path("A/one.txt")])
            try FileManager.default.moveItem(atPath: world.path("A/one.txt"), toPath: world.path("A/one.hidden"))
            try await app.waitUntil(timeout: 6, "marked missing") { $0.feature("dropstack")["items"].array.first?["state"].string == "missing" }
            try FileManager.default.moveItem(atPath: world.path("A/one.hidden"), toPath: world.path("A/one.txt"))
            try await app.waitUntil(timeout: 6, "present again") { $0.feature("dropstack")["items"].array.first?["state"].string == "present" }
            try await Task.sleep(for: .seconds(3.5))
            try await Self.waitForStack(app, [world.path("A/one.txt")], timeout: 2)
        }
    }

    /// Drop `paths` onto the folder row `entry` of the pane through D1's seam (an own drag: a move).
    static func dropOnFolderRow(
        _ app: SuperExplorerApp, _ world: World, _ paths: [String], onto entry: String, modifiers: [String] = []
    ) async throws {
        let job: [String: Any] = ["urls": paths, "source": "own", "modifiers": modifiers, "phase": "drop", "target": ["entry": world.path(entry)]]
        try JSONSerialization.data(withJSONObject: job).write(to: world.userData.appendingPathComponent("e2e-drop.json"))
        #expect(try await app.command("dragdrop.e2e-drop"))
        let outcome = try await app.state().feature("dragdrop")["e2e"]
        #expect(outcome["performed"].bool == true, "\(outcome)")
    }

    @Test("Items follow a move made in the app (a file, and a folder with what is inside it) and leave when they are trashed")
    func followsTheJournal() async throws {
        let world = try World()
        defer { world.delete() }
        try await world.run { app in
            let items = ["A/one.txt", "A/two.txt", "A/sub", "A/sub/deep.txt", "B/three.txt"].map { world.path($0) }
            try await Self.dropOnCard(app, world, items)
            try await Self.waitForStack(app, items)
            // a file of the stack moved by a drop on a folder row: the item follows
            try await Self.dropOnFolderRow(app, world, [world.path("A/two.txt")], onto: "Dest")
            try await Self.waitForStack(
                app, [world.path("A/one.txt"), world.path("Dest/two.txt"), world.path("A/sub"), world.path("A/sub/deep.txt"), world.path("B/three.txt")])
            #expect(world.exists("Dest/two.txt") && !world.exists("A/two.txt"))
            // the folder A moved whole: everything of the stack under it goes along (innermost move wins)
            try await Self.dropOnFolderRow(app, world, [world.path("A")], onto: "Other")
            try await Self.waitForStack(
                app,
                [world.path("Other/A/one.txt"), world.path("Dest/two.txt"), world.path("Other/A/sub"), world.path("Other/A/sub/deep.txt"), world.path("B/three.txt")])
            let state = try await Self.stack(app)
            #expect(state["items"].array.allSatisfy { $0["state"].string == "present" }, "the followed items are real")
            #expect((try world.savedFile()["items"] as? [[String: Any]])?.compactMap { $0["path"] as? String }.first == world.path("Other/A/one.txt"), "and saved")
            // ⌘Z puts A back (U1's replay, announced through FollowMoves): the items come back with it; ⇧⌘Z sends them along again
            #expect(try await app.state().feature("followMoves")["followers"].strings.contains("dropstack"))
            try await app.waitUntil("Undo names the drop") { ($0.feature("undo")["undoTitle"].string ?? "").hasPrefix("Undo Move") }
            try await app.key("cmd+z")
            try await Self.waitForStack(
                app, [world.path("A/one.txt"), world.path("Dest/two.txt"), world.path("A/sub"), world.path("A/sub/deep.txt"), world.path("B/three.txt")])
            try await app.waitUntil("Redo names it") { ($0.feature("undo")["redoTitle"].string ?? "").hasPrefix("Redo Move") }
            try await app.key("cmd+shift+z")
            try await Self.waitForStack(
                app,
                [world.path("Other/A/one.txt"), world.path("Dest/two.txt"), world.path("Other/A/sub"), world.path("Other/A/sub/deep.txt"), world.path("B/three.txt")])

            // trashed in the app: the item leaves (⌘⌫ on the selected row)
            try await app.waitUntil("A has left the list") { $0.pane.visibleNames == ["B", "Dest", "Other"] }
            try await Task.sleep(for: .milliseconds(400))
            try await app.doubleClick(identifier: "entry:\(world.path("B"))")
            try await app.waitUntil("in B") { $0.pane.path == world.path("B") }
            try await Self.select(app, world, ["B/three.txt"])
            #expect(try await app.command("file.trash"))
            try await app.waitUntil("trashed") { _ in !world.exists("B/three.txt") }
            try await Self.waitForStack(
                app, [world.path("Other/A/one.txt"), world.path("Dest/two.txt"), world.path("Other/A/sub"), world.path("Other/A/sub/deep.txt")])
        }
    }

    @Test("Items the app is moving to another disk are not taken for deleted while the rest is still being copied: they follow once the move is done")
    func aSlowMoveToAnotherDiskIsFollowed() async throws {
        // across disks a move is, item after item: copy, check, remove the original — and the journal says where everything went only
        // when the whole transfer is over. So a.bin is gone from its folder for as long as b.bin takes, far longer than the linger.
        let world = try World(World.tree.merging(["Big/a.bin": .sized(300 * 1024), "Big/b.bin": .sized(8 * 1024 * 1024)]) { $1 })
        defer { world.delete() }
        // a disk image of the test's own stands in for a USB drive; the pane shows the folder it is mounted in, so the drive is a folder row
        let drive = try DriveFixture.attach(megabytes: 24)
        defer { drive.delete() }
        // a pause after every 256 KiB written (and no clone): b.bin takes about eight seconds; an item that is gone is let go after 0.3 s
        try await world.run(["SE_COPY_THROTTLE_MS": "250", "SE_DROPSTACK_LINGER_MS": "300"], startPath: drive.work.path) { app in
            let items = [world.path("Big/a.bin"), world.path("Big/b.bin")]
            try await Self.dropOnCard(app, world, items)
            try await Self.waitForStack(app, items)
            // ⌘-drop onto the drive: a move, even to another disk (D1's rule) — the files are dragged from a pane, not from the stack
            let job: [String: Any] = ["urls": items, "source": "own", "modifiers": ["cmd"], "phase": "drop", "target": ["entry": drive.mountPoint]]
            try JSONSerialization.data(withJSONObject: job).write(to: world.userData.appendingPathComponent("e2e-drop.json"))
            #expect(try await app.command("dragdrop.e2e-drop"))
            #expect(try await app.state().feature("dragdrop")["e2e"]["performed"].bool == true)
            try await app.waitUntil(timeout: 15, "a.bin is on the drive and gone from its folder") { _ in
                FileManager.default.fileExists(atPath: drive.path("a.bin")) && !world.exists("Big/a.bin")
            }
            // the stack sees that a.bin is not where it was — while the move that took it is still at work on b.bin
            try await app.waitUntil(timeout: 6, "a.bin is seen missing while b.bin is still being copied") {
                $0.feature("dropstack")["items"].array.first?["state"].string == "missing"
                    && $0.feature("transfers")["transfers"].array.contains { $0["kind"].string == "move" }
            }
            // well past the linger: nothing is let go while the move runs
            try await Task.sleep(for: .milliseconds(1_200))
            let during = try await app.state()
            #expect(during.feature("transfers")["transfers"].array.contains { $0["kind"].string == "move" }, "the move is still at work")
            #expect(during.feature("dropstack")["items"].array.map { $0["path"].string ?? "" } == items, "a.bin is moving, not deleted: it stays in the stack")
            // the move is done, the journal says where both went: both follow
            try await Self.waitForStack(app, [drive.path("a.bin"), drive.path("b.bin")], timeout: 40)
            #expect(!world.exists("Big/b.bin") && FileManager.default.fileExists(atPath: drive.path("b.bin")), "moved, not copied")
            try await app.waitUntil("the followed items are real") { $0.feature("dropstack")["items"].array.allSatisfy { $0["state"].string == "present" } }
            let notice = try await Self.stack(app)["notice"]["text"].string ?? ""
            #expect(!notice.contains("left the Drop Stack"), "nothing was let go: \(notice)")
        }
    }

    @Test("From a tag's list (T1) — files that live in three folders — right-click ▸ Add to Drop Stack collects them where they are and Move all to… takes them all; the menu keeps its blocks in order")
    func collectsFromATagsList() async throws {
        let world = try World()
        defer { world.delete() }
        let tagged = ["A/one.txt", "A/sub/deep.txt", "B/three.txt"]
        for file in tagged { try Tagging.set(["Red"], on: world.path(file)) }
        // Spotlight does not index /private/tmp: the tag index is T1's stand-in, a walk below this folder
        try await world.run(["SE_SPOTLIGHT_ROOT": world.fx.path]) { app in
            try await app.waitForElement("the Red tag in the sidebar, under the card") { $0.identifier == "sidebar.tag:Red" }
            try await app.click(identifier: "sidebar.tag:Red")
            try await app.waitUntil("the list of Red") { Set($0.pane.visibleNames) == ["one.txt", "deep.txt", "three.txt"] }
            _ = try await app.key("cmd+a")
            try await app.waitUntil("all three selected") { $0.pane.selectedNames.count == 3 }

            // right-clicking one of the selected keeps them all; Finder's order: … Share ▸ | Add to Drop Stack (our extras) | Tags ▸ last
            let outline = try await TagsTests.rightClick(app, world.fx, "B/three.txt")
            let share = try #require(outline.firstIndex { $0.hasPrefix("Share") }, "\(outline)")
            let add = try #require(outline.firstIndex(of: "Add to Drop Stack"), "\(outline)")
            let tags = try #require(outline.firstIndex(of: "Tags"), "\(outline)")
            #expect(share < add && add < tags && outline.last == "Tags", "\(outline)")
            // NB11: "Send with Super Drop ▸" sits right after Share, in the same block
            let afterShare = outline[share + 1].hasPrefix("Send with Super Drop") ? share + 2 : share + 1
            #expect(outline[afterShare] == "-" && outline[tags - 1] == "-", "each block has its divider: \(outline)")

            #expect(try await app.menu(["Context Menu", "Add to Drop Stack"]).performed)
            try await app.waitUntil("the three are in the stack, each at its own place") {
                Set($0.feature("dropstack")["items"].array.map { $0["path"].string ?? "" }) == Set(tagged.map { world.path($0) })
            }
            #expect(try await Self.stack(app)["folders"].int == 3, "from three folders")
            #expect(tagged.allSatisfy { world.exists($0) }, "collecting moves nothing")

            try world.answerPicker(with: world.path("Dest"))
            try await Self.pressButton(app, "dropstack.move-all")
            try await Self.waitForStack(app, [])
            for name in ["one.txt", "deep.txt", "three.txt"] {
                #expect(world.exists("Dest/\(name)"), "\(name) arrived")
                #expect(Tagging.names(world.path("Dest/\(name)")) == ["Red"], "\(name) kept its tag")
            }
            #expect(tagged.allSatisfy { !world.exists($0) }, "moved out of all three folders")
        }
    }

    // MARK: on and off (DS2)

    @Test("View ▸ Hide Drop Stack takes the card and every “Add to Drop Stack” away, for good until shown again; what was collected comes back")
    func hideAndShow() async throws {
        let world = try World()
        defer { world.delete() }
        let one = world.path("A/one.txt")
        try await world.run(startPath: world.path("A")) { app in
            try await Self.dropOnCard(app, world, [one])
            try await Self.waitForStack(app, [one])
            #expect(try await app.menu(["View", "Hide Drop Stack"]).performed)
            try await app.waitUntil("hidden") { $0.feature("dropstack")["hidden"].bool == true }
            let deadline = Date().addingTimeInterval(5)
            while try await app.element(identifier: "dropstack.card") != nil, Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
            #expect(try await app.element(identifier: "dropstack.card") == nil, "the card is gone")
            try await Task.sleep(for: .milliseconds(500))
            try await Self.capture(app, "DS2-drop-stack-hidden")

            try await Self.select(app, world, ["A/two.txt"])
            #expect(try await !app.command("dropstack.add"), "nothing can be collected while the Drop Stack is off")
            for title in ["Add to Drop Stack", "Move Drop Stack to…", "Clear Drop Stack"] {
                #expect(try await app.menu(["File", title], perform: false).hidden, "\(title) is not in the menu while off")
            }
            #expect(try await !Self.chooseContextItem(app, world, nil).contains("Add to Drop Stack"))
            #expect(try await Self.paths(app) == [one], "what was collected stays")
        }
        // the choice survives a relaunch
        try await world.run(startPath: world.path("A")) { app in
            _ = try await app.waitForElement("a favourite") { $0.identifier == "sidebar:\(world.home.path("Documents"))" }
            #expect(try await app.element(identifier: "dropstack.card") == nil)
            #expect(try await app.menu(["View", "Show Drop Stack"]).performed)
            _ = try await app.waitForElement("the card is back") { $0.identifier == "dropstack.card" }
            _ = try await app.waitForElement("with its item") { $0.identifier == "dropstack.row:\(one)" }
            #expect(try await !app.menu(["File", "Clear Drop Stack"], perform: false).hidden)
        }
    }

    // MARK: persistence

    @Test("The stack, its order and “Keep the stack after moving” survive a relaunch")
    func survivesRelaunch() async throws {
        let world = try World()
        defer { world.delete() }
        try await world.run { app in
            try await Self.dropOnCard(app, world, [world.path("B/three.txt"), world.path("A/one.txt"), world.path("A/sub")])
            try await Self.waitForStack(app, [world.path("B/three.txt"), world.path("A/one.txt"), world.path("A/sub")])
            try await Self.pressButton(app, "dropstack.keep")
            try await app.waitUntil("keep is on") { $0.feature("dropstack")["keep"].bool == true }
            try await Self.pressButton(app, "dropstack.toggle-items")
            try await app.waitUntil("the list is closed") { $0.feature("dropstack")["expanded"].bool == false }
        }
        try await world.run { app in
            try await Self.waitForStack(app, [world.path("B/three.txt"), world.path("A/one.txt"), world.path("A/sub")])
            let state = try await Self.stack(app)
            #expect(state["keep"].bool == true && state["expanded"].bool == false)
            #expect(state["saved"].bool == true)
            try await app.waitForText(identifier: "dropstack.count", equals: "3 items")
            #expect(try await app.element(identifier: "dropstack.row:\(world.path("A/one.txt"))") == nil, "the list was left closed")
            #expect(world.exists("A/one.txt") && world.exists("B/three.txt"))
        }
    }

    @Test("After a relaunch an item deleted while the app was closed leaves the stack with a line that says so; the others stay, in order")
    func relaunchWithGoneItems() async throws {
        let world = try World()
        defer { world.delete() }
        let items = [world.path("B/three.txt"), world.path("A/one.txt"), world.path("A/sub")]
        try await world.run { app in
            try await Self.dropOnCard(app, world, items)
            try await Self.waitForStack(app, items)
        }
        try FileManager.default.removeItem(atPath: world.path("A/one.txt"))
        try await world.run(["SE_DROPSTACK_LINGER_MS": "600"]) { app in
            try await Self.waitForStack(app, [world.path("B/three.txt"), world.path("A/sub")])
            let state = try await Self.stack(app)
            #expect(state["notice"]["text"].string == "“one.txt” is not there any more and left the Drop Stack.", "\(state["notice"])")
            #expect((try world.savedFile()["items"] as? [[String: Any]])?.compactMap { $0["path"] as? String } == [world.path("B/three.txt"), world.path("A/sub")])
        }
    }

    @Test("500 items from five folders: collected in one drop, counted, and moved all together; the card stays responsive")
    func fiveHundredItems() async throws {
        var tree: [String: Fixture.Node] = ["Dest": .folder]
        for folder in 0..<5 { for file in 0..<100 { tree["F\(folder)/file \(file).txt"] = "x" } }
        let world = try World(tree)
        defer { world.delete() }
        let items = (0..<5).flatMap { folder in (0..<100).map { world.path("F\(folder)/file \($0).txt") } }
        try await world.run { app in
            try await Self.dropOnCard(app, world, items)
            try await app.waitUntil(timeout: 15, "500 items in the stack") { $0.feature("dropstack")["count"].int == 500 }
            try await app.waitUntil(timeout: 15, "their sizes are known") { $0.feature("dropstack")["bytes"].int == 500 }
            let state = try await Self.stack(app)
            #expect(state["summary"].string == "500 items from 5 folders · 500 bytes", "\(state["summary"])")
            #expect(state["watched"].int == 5)
            try await app.waitForText(identifier: "dropstack.count", equals: "500 items")
            // the main thread answers at once while the card shows 500 rows' worth of stack
            let asked = ContinuousClock.now
            _ = try await app.state(light: true)
            #expect(ContinuousClock.now - asked < .seconds(2))
            try world.answerPicker(with: world.path("Dest"))
            try await Self.pressButton(app, "dropstack.move-all")
            try await Self.waitForStack(app, [], timeout: 30)
            let moved = try FileManager.default.contentsOfDirectory(atPath: world.path("Dest")).filter { $0.hasSuffix(".txt") }
            #expect(moved.count == 500, "every file arrived")
            #expect(try await Self.stack(app)["notice"]["text"].string == "Moved 500 items to Dest.")
        }
    }

    @Test("A damaged settings file never costs the user the card: bad items are dropped, the rest stay")
    func damagedFile() async throws {
        let world = try World()
        defer { world.delete() }
        try FileManager.default.createDirectory(at: world.settingsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let json = #"{"items": [{"path": "\#(world.path("A/one.txt"))"}, {"nope": 1}, {"path": "relative"}, {"path": "\#(world.path("B/three.txt"))"}], "keepAfterMove": "yes"}"#
        try Data(json.utf8).write(to: world.settingsFile)
        try await world.run { app in
            try await Self.waitForStack(app, [world.path("A/one.txt"), world.path("B/three.txt")])
            #expect(try await Self.stack(app)["keep"].bool == false)
        }
    }

    // MARK: dragging the stack out

    /// A real mouse drag from the fan to a folder row: AppKit starts a REAL session (the window server then owns the pointer, so the drop itself
    /// cannot be completed by a test — D1's seam hands the destination what a drop would); returns what the session carries.
    static func dragFan(_ app: SuperExplorerApp, to row: String) async throws -> JSONValue {
        try await app.drag(fromIdentifier: "dropstack.fan", toIdentifier: row, steps: 14)
        try await app.waitUntil("the drag began") { $0.feature("dragdrop")["log"].array.contains { $0["event"].string == "began" && $0["pasteboard"].array.count > 0 } }
        return try await app.state().feature("dragdrop")["log"].array.last { $0["event"].string == "began" } ?? .null
    }

    @Test("Dragging the fan carries every item in ONE drag, as Finder's pictures; dropped on a folder it moves them, and the stack empties (keep off)")
    func dragOutMoves() async throws {
        let world = try World()
        defer { world.delete() }
        try await world.run { app in
            try await Self.dropOnCard(app, world, [world.path("A/one.txt"), world.path("B/three.txt"), world.path("A/sub")])
            try await Self.waitForStack(app, [world.path("A/one.txt"), world.path("B/three.txt"), world.path("A/sub")])
            let began = try await Self.dragFan(app, to: "entry:\(world.path("Dest"))")
            #expect(Set(began["pasteboard"].strings) == [world.path("A/one.txt"), world.path("B/three.txt"), world.path("A/sub")], "one drag, every file: \(began)")
            #expect(began["image"].array.count == 3 && began["image"].array.allSatisfy { Set($0["components"].strings.map { String($0.prefix(4)) }) == ["icon", "labe"] }, "the picture is the icon and the name: \(began["image"])")
            // the destination answers it as it answers any own drag: a move into the folder
            try await Self.dropOnFolderRow(app, world, [world.path("A/one.txt"), world.path("B/three.txt"), world.path("A/sub")], onto: "Dest")
            try await app.waitUntil(timeout: 8, "all three moved into Dest") { _ in
                world.exists("Dest/one.txt") && world.exists("Dest/three.txt") && world.exists("Dest/sub/deep.txt")
            }
            #expect(!world.exists("A/one.txt") && !world.exists("B/three.txt") && !world.exists("A/sub"))
            try await Self.waitForStack(app, [])
            #expect(try await Self.stack(app)["notice"]["text"].string == "Moved 3 items to Dest.")
        }
    }

    @Test("With “Keep” on, a stack dragged out follows its items to their new place")
    func dragOutKeep() async throws {
        let world = try World()
        defer { world.delete() }
        try await world.run { app in
            try await Self.dropOnCard(app, world, [world.path("A/one.txt"), world.path("B/three.txt")])
            try await Self.waitForStack(app, [world.path("A/one.txt"), world.path("B/three.txt")])
            try await Self.pressButton(app, "dropstack.keep")
            try await app.waitUntil("keep is on") { $0.feature("dropstack")["keep"].bool == true }
            _ = try await Self.dragFan(app, to: "entry:\(world.path("Dest"))")
            try await Self.dropOnFolderRow(app, world, [world.path("A/one.txt"), world.path("B/three.txt")], onto: "Dest")
            try await Self.waitForStack(app, [world.path("Dest/one.txt"), world.path("Dest/three.txt")])
            #expect(!world.exists("A/one.txt") && world.exists("Dest/one.txt") && world.exists("Dest/three.txt"))
        }
    }

    @Test("A stack drag that ended without a drop is not the stack's drop: the same files moved a moment later by a pane's drag only make the items follow")
    func cancelledDragIsNotTheStacksDrop() async throws {
        let world = try World()
        defer { world.delete() }
        try await world.run { app in
            let items = [world.path("A/one.txt"), world.path("B/three.txt")]
            try await Self.dropOnCard(app, world, items)
            try await Self.waitForStack(app, items)
            _ = try await Self.dragFan(app, to: "entry:\(world.path("Dest"))")
            // AppKit tells the fan the drag ended and nobody took it (Esc, a release over nothing)
            #expect(try await app.command("dropstack.e2e-drag-cancelled"))
            // a second later the user drags the same two files from a pane into Dest: a move like any other — keep is off, yet they stay
            try await Self.dropOnFolderRow(app, world, items, onto: "Dest")
            try await app.waitUntil(timeout: 8, "both moved into Dest") { _ in world.exists("Dest/one.txt") && world.exists("Dest/three.txt") }
            try await Self.waitForStack(app, [world.path("Dest/one.txt"), world.path("Dest/three.txt")])
            #expect(try await Self.stack(app)["notice"]["text"].string != "Moved 2 items to Dest.", "the stack did not take the move for its own")
        }
    }

    @Test("⌥ copies a dragged-out stack: nothing leaves its folder and the stack stays as it was")
    func dragOutCopies() async throws {
        let world = try World()
        defer { world.delete() }
        try await world.run { app in
            try await Self.dropOnCard(app, world, [world.path("A/one.txt"), world.path("B/three.txt")])
            try await Self.waitForStack(app, [world.path("A/one.txt"), world.path("B/three.txt")])
            _ = try await Self.dragFan(app, to: "entry:\(world.path("Other"))")
            try await Self.dropOnFolderRow(app, world, [world.path("A/one.txt"), world.path("B/three.txt")], onto: "Other", modifiers: ["opt"])
            try await app.waitUntil(timeout: 8, "both copied into Other") { _ in world.exists("Other/one.txt") && world.exists("Other/three.txt") }
            #expect(world.exists("A/one.txt") && world.exists("B/three.txt"))
            try await Task.sleep(for: .milliseconds(600))
            #expect(try await Self.paths(app) == [world.path("A/one.txt"), world.path("B/three.txt")], "a copy changes nothing in the stack")
        }
    }

    // MARK: screenshots

    /// The compositor picture (glass and all) needs an awake display: try again a few times before settling for the flat one.
    static func capture(_ app: SuperExplorerApp, _ name: String) async throws {
        var method: SuperExplorerApp.ScreenshotMethod?
        for _ in 0..<6 {
            try await app.screenshot(name)
            method = await app.lastScreenshotMethod
            if method == .compositor || Display.isUnavailable { break }
            try await Task.sleep(for: .seconds(4))
        }
        let note = await app.lastScreenshotNote ?? ""
        #expect(method == .compositor || Display.flatScreenshotsAllowed, "the screenshot has no Liquid Glass in it: \(note)")
    }

    static let shotTree: [String: Fixture.Node] = [
        "Photos/beach.jpg": "x", "Photos/dune.png": "x", "Reports/Q3 summary.pdf": "x", "Reports/budget.xlsx": "x", "Notes/ideas.md": "# ideas",
        "Notes/todo.txt": "x", "Projects/Launch plan": .folder, "Projects/Launch plan/brief.docx": "x", "Archive": .folder, "Inbox": .folder,
    ]

    @Test("screenshots: the empty card, the card with items from several folders, and a stack that failed an item — light and dark")
    func screenshots() async throws {
        for (appearance, suffix) in [(Appearance.light, ""), (.dark, "-dark")] {
            let world = try World(Self.shotTree)
            defer { world.delete() }
            try await world.run(startPath: world.path("Inbox"), appearance: appearance) { app in
                try await app.waitForElement("the empty zone") { $0.identifier == "dropstack.empty" }
                try await Task.sleep(for: .milliseconds(500))
                try await Self.capture(app, "DS1-empty\(suffix)")

                let items = ["Photos/beach.jpg", "Reports/Q3 summary.pdf", "Notes/ideas.md", "Projects/Launch plan", "Reports/budget.xlsx"].map { world.path($0) }
                try await Self.dropOnCard(app, world, items)
                try await Self.waitForStack(app, items)
                try await app.waitUntil("the sizes are known") { $0.feature("dropstack")["bytes"].int ?? 0 > 0 }
                try await Task.sleep(for: .milliseconds(700))
                try await Self.capture(app, "DS1-stack\(suffix)")

                try world.answerPicker(with: world.path("Archive"))
                try await Self.pressButton(app, "dropstack.copy-all")
                try await app.waitUntil("copied") { $0.feature("dropstack")["notice"]["text"].string?.hasPrefix("Copied") == true }
                try await Task.sleep(for: .milliseconds(500))
                try await Self.capture(app, "DS1-copied\(suffix)")
            }
        }
    }
}
