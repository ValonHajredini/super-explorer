import E2EKit
import Foundation
import Testing

/// NB11 — Super Drop: send from anywhere in the app. Real apps (each its own user data, home, name and hardware ID) find each other through
/// NB1's directory transport; the line is real TLS over loopback. The drop on a row or a node is made through D1's `dragdrop.e2e-drop` seam
/// (a native drag session cannot be started by a test): the REAL destination view is handed what AppKit hands it. Rule book §18.
///
/// Hand checks (cannot be made here): a real Finder drag onto the sidebar row and onto a node, the real popup of the right-click menu on
/// a real display, the palette typed by hand, and the look with glass (the VM's pictures are flat).
@Suite("NB11 · Super Drop: send from anywhere in the app", .serialized)
struct SuperDropSendAnywhereTests {
    typealias Net = SuperDropSendTests.Net
    typealias Computer = SuperDropSendTests.Computer

    // MARK: helpers

    static func send(_ state: AppState) -> JSONValue { state.feature("superdrop-send") }

    /// A file of `bytes` in the computer's home folder (the first tab lists it), selected in the first tab.
    static func fileAndSelect(_ computer: Computer, _ name: String, bytes: Int = 120_000) async throws -> (path: String, sha: String) {
        let made = try SuperDropSendTests.makeFile(in: computer.home.path, name: name, bytes: bytes)
        try await computer.app.click(identifier: "tab:0")
        try await select(computer, made.path)
        return made
    }

    static func select(_ computer: Computer, _ path: String) async throws {
        _ = try await computer.app.waitForElement(timeout: 10, "\(path) is listed") { $0.identifier == "entry:\(path)" }
        try await computer.app.click(identifier: "entry:\(path)")
        try await computer.app.waitUntil("\((path as NSString).lastPathComponent) is selected") {
            $0.pane.selectedNames == [(path as NSString).lastPathComponent]
        }
    }

    /// The incoming / outgoing transfers of a computer, oldest first.
    static func incomings(_ state: AppState) -> [JSONValue] { state.feature("superdrop")["incoming"].array }
    static func outgoings(_ state: AppState) -> [JSONValue] { state.feature("superdrop")["outgoing"].array }
    static func asking(_ state: AppState, name: String? = nil, top: Int? = nil) -> Bool {
        incomings(state).contains {
            $0["state"].string == "asking" && (name == nil || $0["name"].string == name) && (top == nil || $0["top"].int == top)
        }
    }
    static func saved(_ state: AppState, count: Int) -> Bool { incomings(state).filter { $0["state"].string == "saved" }.count >= count }

    /// The question reaches `to`, is accepted, and the file is saved.
    static func accept(_ to: Computer, from: Computer, name: String) async throws {
        let before = try await to.app.state()
        let savedBefore = Self.incomings(before).filter { $0["state"].string == "saved" }.count
        try await to.app.waitUntil(timeout: 15, "\(to.name) is asked about \(name)") { Self.asking($0, name: name) }
        _ = try await to.app.command("superdrop.test.accept")
        try await to.app.waitUntil(timeout: 25, "\(name) is saved") { Self.saved($0, count: savedBefore + 1) }
        try await from.app.waitUntil(timeout: 25, "\(name) shows Sent") { Self.outgoings($0).contains { $0["state"].string == "sent" && $0["name"].string == name } }
    }

    static func ways(_ state: AppState) -> [String] { send(state)["ways"].array.compactMap { $0["way"].string } }
    static func sentWays(_ state: AppState) -> [String] { send(state)["ways"].array.filter { $0["sent"].bool == true }.compactMap { $0["way"].string } }

    /// A drop (or hover) at the middle of the element `identifier`.
    @discardableResult
    static func drop(
        _ computer: Computer, on identifier: String, _ paths: [String], source: String = "foreign", phase: String = "drop", modifiers: [String] = []
    ) async throws -> JSONValue {
        let element = try await computer.app.waitForElement(timeout: 8, "\(identifier) is on screen") { $0.identifier == identifier }
        return try await dropAt(computer, x: element.frame.midX, y: element.frame.midY, paths, source: source, phase: phase, modifiers: modifiers)
    }

    @discardableResult
    static func dropAt(_ computer: Computer, x: Double, y: Double, _ paths: [String], source: String = "foreign", phase: String = "drop", modifiers: [String] = []) async throws -> JSONValue {
        let job: [String: Any] = ["urls": paths, "source": source, "modifiers": modifiers, "phase": phase, "target": ["point": [x, y]]]
        try JSONSerialization.data(withJSONObject: job).write(to: computer.userData.appendingPathComponent("e2e-drop.json"))
        _ = try? await computer.app.command("dragdrop.e2e-drop")
        return try await computer.app.state().feature("dragdrop")["e2e"]
    }

    static func rightClickMenu(_ computer: Computer, _ path: String, _ pick: [String]) async throws {
        let before = try await computer.app.state().feature("contextmenu")["popups"].int ?? 0
        try await computer.app.rightClick(identifier: "entry:\(path)")
        try await computer.app.waitUntil("a context menu was built") { ($0.feature("contextmenu")["popups"].int ?? 0) > before }
        let result = try await computer.app.menu(["Context Menu"] + pick)
        #expect(result.found && result.performed, "Context menu ▸ \(pick.joined(separator: " ▸ ")) ran on \(computer.name): \(result)")
    }

    static func dropRow(_ id: String) -> String { "sidebar.superdrop.computer:\(id)" }

    // MARK: 1 · right-click and File

    @Test("Right-click ▸ Send with Super Drop ▸ computer and File ▸ Send with Super Drop ▸ computer send the selection; with nobody nearby the line says so")
    func menus() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        do {
            let annaID = try await anna.id()
            let made = try await Self.fileAndSelect(office, "Report.pdf")
            // the list the menu offers: ANNA-MBP, enabled
            let listed = try await Self.send(office.app.state())["menu"].array
            #expect(listed.compactMap { $0["name"].string } == ["ANNA-MBP"], "\(listed)")
            #expect(listed.first?["enabled"].bool == true)

            // right-click ▸ Send with Super Drop ▸ ANNA-MBP
            try await Self.rightClickMenu(office, made.path, ["Send with Super Drop", "ANNA-MBP"])
            try await Self.accept(anna, from: office, name: "Report.pdf")
            #expect(SuperDropSendTests.sha256(ofFileAt: anna.home.path("Downloads/Report.pdf")) == made.sha, "the same bytes")
            #expect(FileManager.default.fileExists(atPath: made.path), "a send copies: the original stays")
            #expect(Self.sentWays(try await office.app.state()) == ["menu"])
            try await office.app.screenshot("NB11-context-menu-outline")

            // the submenu's other lines (the menu is read from the kept menu)
            let outline = try await office.app.state().feature("contextmenu")["lastOutline"].strings
            #expect(outline.contains { $0.contains("Send with Super Drop") }, "\(outline)")

            // File ▸ Send with Super Drop ▸ ANNA-MBP (a second send of the same file lands numbered)
            try await Self.select(office, made.path)
            let file = try await office.app.menu(["File", "Send with Super Drop", "ANNA-MBP"])
            #expect(file.found && file.enabled && file.performed, "File ▸ Send with Super Drop ▸ ANNA-MBP: \(file)")
            try await anna.app.waitUntil(timeout: 15, "Anna is asked again") { Self.asking($0, name: "Report.pdf") }
            _ = try await anna.app.command("superdrop.test.accept")
            try await anna.app.waitUntil(timeout: 25, "the second copy is saved") { Self.saved($0, count: 2) }
            #expect(Self.sentWays(try await office.app.state()) == ["menu", "file-menu"])

            // the other lines of the submenu exist: Other Computers… and Open Super Drop
            let others = try await office.app.menu(["File", "Send with Super Drop", "Other Computers…"], perform: false)
            #expect(others.found && others.enabled)
            let open = try await office.app.menu(["File", "Send with Super Drop", "Open Super Drop"], perform: false)
            #expect(open.found)
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    @Test("Someone who never opened Super Drop is not announced, browsed for or asked anything by NB11: every menu says only Open Super Drop; opening it starts the service once, and then nobody nearby is said")
    func neverUsed() async throws {
        var net = try Net()
        defer { net.delete() }
        let office = try await net.launch("OFFICE-PC")
        do {
            let made = try SuperDropSendTests.makeFile(in: office.home.path, name: "Report.pdf", bytes: 10_000)
            try await Self.select(office, made.path)
            func quiet(_ what: String) async throws {
                let state = try await office.app.state()
                #expect(Self.send(state)["serviceStarts"].int == 0, "\(what): the service was never started")
                #expect(state.feature("superdrop")["started"].bool == false && state.feature("superdrop")["advertising"].bool == false
                    && state.feature("superdrop")["browsing"].bool == false, "\(what): nothing announces or browses")
                #expect(Self.send(state)["inUse"].bool == false)
            }
            try await quiet("after selecting")

            // the right-click menu: one line, Open Super Drop; nothing about who is nearby
            try await office.app.rightClick(identifier: "entry:\(made.path)")
            try await office.app.waitUntil("a context menu was built") { ($0.feature("contextmenu")["popups"].int ?? 0) > 0 }
            let inMenu = try await office.app.menu(["Context Menu", "Send with Super Drop", "Open Super Drop"], perform: false)
            #expect(inMenu.found, "\(inMenu)")
            let no1 = try? await office.app.menu(["Context Menu", "Send with Super Drop", "No computers nearby"], perform: false)
            #expect(no1?.found != true, "a person who never looked is not told nobody is nearby: \(String(describing: no1))")
            try await quiet("after the right-click menu")

            // File ▸, the palette, the driver's own poll of the menu: the same, and still nothing started
            let open = try await office.app.menu(["File", "Send with Super Drop", "Open Super Drop"], perform: false)
            #expect(open.found, "\(open)")
            let no2 = try? await office.app.menu(["File", "Send with Super Drop", "No computers nearby"], perform: false)
            #expect(no2?.found != true || no2?.hidden == true, "\(String(describing: no2))")
            let others = try? await office.app.menu(["File", "Send with Super Drop", "Other Computers…"], perform: false)
            #expect(others?.found != true || others?.hidden == true)
            try await office.app.key("cmd+k")
            try await office.app.waitUntil("the palette is open") { $0.feature("palette")["open"].bool == true }
            try await office.app.type("super drop")
            try await Task.sleep(for: .milliseconds(500))
            try await office.app.key("escape")
            _ = try await office.app.command("dropstack.add")
            try await Task.sleep(for: .milliseconds(500))
            try await quiet("after File menu, palette and the Drop Stack")
            let rows = try await office.app.elements().filter { $0.identifier.hasPrefix("sidebar.superdrop.computer:") }
            let sidebarRows = Self.send(try await office.app.state())["sidebarRows"].array
            #expect(rows.isEmpty && sidebarRows.isEmpty, "no computer rows for a never-used Super Drop")
            let stackSend = try await office.app.element(identifier: "dropstack.send")
            #expect(stackSend == nil, "no Send menu on the stack card either")

            // Open Super Drop is the one thing that starts it, once
            let started = try await office.app.menu(["File", "Send with Super Drop", "Open Super Drop"])
            #expect(started.found && started.performed, "\(started)")
            try await office.app.waitUntil(timeout: 15, "the service is running") { $0.feature("superdrop")["started"].bool == true }
            let after = try await office.app.state()
            #expect(Self.send(after)["serviceStarts"].int == 1 && Self.send(after)["inUse"].bool == true, "\(Self.send(after))")

            // now it has looked and nobody is there: the menu says so, dimmed; nothing is sent
            try await office.app.click(identifier: "tab:0")
            try await Self.select(office, made.path)
            let none = try await office.app.menu(["File", "Send with Super Drop", "No computers nearby"], perform: false)
            #expect(none.found && !none.enabled, "\(none)")
            #expect(Self.ways(try await office.app.state()).isEmpty)
        } catch {
            await office.app.quit()
            throw error
        }
        await office.app.quit()
    }

    // MARK: 2 · the sidebar

    @Test("Computers are rows under Super Drop; a drop on one sends (a copy, answered copy, the files stay); a folder and several items work; the row lights while it would take them")
    func sidebarDrop() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        do {
            _ = try await office.app.setWindowHeight(1000)
            let annaID = try await anna.id()
            let one = try SuperDropSendTests.makeFile(in: office.home.path, name: "Report.pdf", bytes: 200_000)
            let row = Self.dropRow(annaID)
            _ = try await office.app.waitForElement(timeout: 10, "Anna's row in the sidebar") { $0.identifier == row }
            let rows = try await Self.send(office.app.state())["sidebarRows"].array
            #expect(rows.compactMap { $0["name"].string } == ["ANNA-MBP"])
            try await office.app.screenshot("NB11-sidebar")

            // while the drag rests on the row it lights; leaving takes the light away
            let hover = try await Self.drop(office, on: row, [one.path], phase: "hover")
            #expect(hover["operation"].string == "copy", "answered copy, never a move: \(hover)")
            let lit = try await Self.send(office.app.state())["drop"]
            #expect(lit["target"].string == annaID && lit["accepts"].bool == true, "\(lit)")
            _ = try await Self.drop(office, on: row, [one.path], phase: "exit")
            #expect(try await Self.send(office.app.state())["drop"]["target"].string == "")

            // a drop of a file from another app (a Finder drag) sends it
            let dropped = try await Self.drop(office, on: row, [one.path])
            #expect(dropped["operation"].string == "copy" && dropped["performed"].bool == true, "\(dropped)")
            try await Self.accept(anna, from: office, name: "Report.pdf")
            #expect(SuperDropSendTests.sha256(ofFileAt: anna.home.path("Downloads/Report.pdf")) == one.sha)
            #expect(FileManager.default.fileExists(atPath: one.path), "the original stays")
            #expect(Self.sentWays(try await office.app.state()) == ["drop"])

            // the app's OWN drag (a move for a folder row) is still a copy here; a folder with files and two more items go in one transfer
            let folder = office.home.path("Photos")
            try FileManager.default.createDirectory(atPath: folder + "/Sub", withIntermediateDirectories: true)
            try Data("a".utf8).write(to: URL(fileURLWithPath: folder + "/a.txt"))
            try Data("b".utf8).write(to: URL(fileURLWithPath: folder + "/Sub/b.txt"))
            let two = try SuperDropSendTests.makeFile(in: office.home.path, name: "Notes.txt", bytes: 3_000)
            let own = try await Self.drop(office, on: row, [folder, two.path], source: "own")
            #expect(own["operation"].string == "copy" && own["performed"].bool == true, "\(own)")
            try await anna.app.waitUntil(timeout: 15, "Anna is asked about two items") { Self.asking($0, top: 2) }
            _ = try await anna.app.command("superdrop.test.accept")
            try await anna.app.waitUntil(timeout: 25, "both arrive") { Self.saved($0, count: 2) }
            #expect(FileManager.default.fileExists(atPath: anna.home.path("Downloads/Photos/Sub/b.txt")))
            #expect(FileManager.default.fileExists(atPath: anna.home.path("Downloads/Notes.txt")))
            #expect(FileManager.default.fileExists(atPath: folder + "/a.txt") && FileManager.default.fileExists(atPath: two.path), "nothing moved")
            let journal = try await office.app.state().feature("fileops")["journal"].array
            #expect(!journal.contains { $0["op"].string == "move" || $0["op"].string == "trash" }, "the sender's files are never moved or trashed: \(journal)")

            // ⌘ is D1's "move" on a folder row, ⌥ its "copy", ⌥⌘ the alias gesture: on a computer all of them are the same copy, and nothing leaves the sender
            let three = try SuperDropSendTests.makeFile(in: office.home.path, name: "Third.txt", bytes: 4_000)
            for keys in [["cmd"], ["opt"], ["opt", "cmd"], ["ctrl"]] {
                let hovered = try await Self.drop(office, on: row, [three.path], source: "own", phase: "hover", modifiers: keys)
                #expect(hovered["operation"].string == "copy", "\(keys): answered copy, never move or link: \(hovered)")
                _ = try await Self.drop(office, on: row, [three.path], source: "own", phase: "exit", modifiers: keys)
            }
            let before = Self.sentWays(try await office.app.state()).count
            let cmdDrop = try await Self.drop(office, on: row, [three.path], source: "own", modifiers: ["cmd"])
            #expect(cmdDrop["operation"].string == "copy" && cmdDrop["performed"].bool == true, "\(cmdDrop)")
            try await Self.accept(anna, from: office, name: "Third.txt")
            #expect(FileManager.default.fileExists(atPath: three.path), "a ⌘ drop on a computer never moves the file")
            #expect(Self.sentWays(try await office.app.state()).count == before + 1)
            let journal2 = try await office.app.state().feature("fileops")["journal"].array
            #expect(!journal2.contains { $0["op"].string == "move" || $0["op"].string == "trash" }, "\(journal2)")

            // a click on the row opens the map with that computer picked
            try await office.app.click(identifier: row)
            try await office.app.waitUntil(timeout: 8, "the map shows Anna selected") {
                $0.pane.viewMode == "superdrop" && $0.feature("superdrop")["selected"].string == annaID
            }
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: 3 · the map

    @Test("A drop on a node of the map sends; empty space does nothing; a grey computer refuses")
    func mapDrop() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        
        do {
            let annaID = try await anna.id()
            let file = try SuperDropSendTests.makeFile(in: office.home.path, name: "Report.pdf", bytes: 150_000)
            let node = "superdrop.peer:\(annaID)"
            let hover = try await Self.drop(office, on: node, [file.path], phase: "hover")
            #expect(hover["operation"].string == "copy", "\(hover)")
            #expect(try await Self.send(office.app.state())["drop"]["target"].string == annaID)
            _ = try await Self.drop(office, on: node, [file.path], phase: "exit")

            // empty space of the map: nothing is sent
            let frame = try await office.app.elements().first { $0.identifier == "superdrop.me" }?.frame
            let empty = try await Self.dropAt(office, x: (frame?.midX ?? 400) + 330, y: (frame?.midY ?? 300) + 190, [file.path])
            try await Task.sleep(for: .milliseconds(600))
            #expect(Self.ways(try await office.app.state()).isEmpty, "nothing sent from empty space: \(empty)")
            #expect(try await office.app.state().feature("superdrop")["outgoing"].array.isEmpty)

            // on the node: sent
            let dropped = try await Self.drop(office, on: node, [file.path])
            #expect(dropped["operation"].string == "copy" && dropped["performed"].bool == true, "\(dropped)")
            try await Self.accept(anna, from: office, name: "Report.pdf")
            #expect(SuperDropSendTests.sha256(ofFileAt: anna.home.path("Downloads/Report.pdf")) == file.sha)
            #expect(Self.sentWays(try await office.app.state()) == ["drop"])

            try await office.app.screenshot("NB11-map-drop")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    @Test("A trusted computer that went off stays grey on the map: it takes no drop, and the menu lists it dimmed")
    func greyNode() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        do {
            let annaID = try await anna.id()
            let file = try SuperDropSendTests.makeFile(in: office.home.path, name: "Report.pdf", bytes: 20_000)
            let node = "superdrop.peer:\(annaID)"
            try await SuperDropTrustTests.trustEachOther(office, anna)
            await anna.app.quit()
            try await office.app.waitUntil(timeout: 20, "Anna is grey") { SuperDropArrangeTests.peer($0, annaID)["offline"].bool == true }
            let refused = try await Self.drop(office, on: node, [file.path])
            #expect(refused["operation"].string == "none" && refused["performed"].bool == false, "a grey node refuses: \(refused)")
            #expect(Self.sentWays(try await office.app.state()).isEmpty, "nothing was sent")
            // the menu lists her dimmed
            let listed = try await Self.send(office.app.state())["menu"].array
            #expect(listed.first?["name"].string == "ANNA-MBP" && listed.first?["enabled"].bool == false, "\(listed)")
            try await office.app.screenshot("NB11-map-drop")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    @Test("A computer that went grey between the menu and the click is refused with words, nothing is sent, and the choose mode stays for another pick")
    func greyBetweenMenuAndClick() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        do {
            let annaID = try await anna.id()
            try await SuperDropTrustTests.trustEachOther(office, anna)
            let made = try await Self.fileAndSelect(office, "Report.pdf", bytes: 20_000)
            _ = try await office.app.command("superdrop.send-choose")
            try await office.app.waitUntil(timeout: 8, "choose mode on the map") { Self.send($0)["choose"]["active"].bool == true }
            await anna.app.quit()
            try await office.app.waitUntil(timeout: 20, "Anna is grey") { SuperDropArrangeTests.peer($0, annaID)["offline"].bool == true }
            try await office.app.waitUntil(timeout: 8, "the map is showing") { $0.pane.viewMode == "superdrop" }
            _ = try await office.app.waitForElement(timeout: 10, "Anna's node, grey") { $0.identifier == "superdrop.peer:\(annaID)" }
            try await office.app.click(identifier: "superdrop.peer:\(annaID)")
            try await office.app.waitUntil(timeout: 8, "the refusal says why") { Self.send($0)["refusal"]["title"].string != nil }
            let refusal = try await Self.send(office.app.state())["refusal"]
            #expect(refusal["title"].string == "“ANNA-MBP” can’t be reached right now", "\(refusal)")
            #expect(Self.sentWays(try await office.app.state()).isEmpty, "nothing was sent")
            #expect(Self.send(try await office.app.state())["choose"]["active"].bool == true, "the mode stays so another computer can be picked")
            _ = try await office.app.command("sidebar.alert-default")
            _ = try await office.app.key("escape")
            #expect(FileManager.default.fileExists(atPath: made.path))
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: 4 · the Drop Stack

    @Test("Drop Stack: Send with Super Drop sends what it holds and the stack keeps its items; dragging the stack onto a computer is a copy, never a move")
    func dropStack() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        do {
            _ = try await office.app.setWindowHeight(1000)
            let annaID = try await anna.id()
            let one = try await Self.fileAndSelect(office, "Report.pdf", bytes: 90_000)
            #expect(try await office.app.command("dropstack.add"))
            try await office.app.waitUntil("one item is in the stack") { $0.feature("dropstack")["count"].int == 1 }
            _ = try await office.app.waitForElement(timeout: 8, "the stack's send menu") { $0.identifier == "dropstack.send" }
            try await office.app.screenshot("NB11-dropstack")

            // the card's menu (a SwiftUI menu cannot be pressed): the same send, by the test command
            try JSONSerialization.data(withJSONObject: ["id": annaID]).write(to: office.userData.appendingPathComponent("e2e-superdrop-job.json"))
            #expect(try await office.app.command("superdrop.test.stack-send"))
            try await Self.accept(anna, from: office, name: "Report.pdf")
            #expect(SuperDropSendTests.sha256(ofFileAt: anna.home.path("Downloads/Report.pdf")) == one.sha)
            var state = try await office.app.state()
            #expect(state.feature("dropstack")["count"].int == 1, "the stack keeps its items after a send")
            #expect(FileManager.default.fileExists(atPath: one.path))
            #expect(Self.sentWays(state) == ["dropstack"])

            // dragging the stack's fan onto Anna's row: the app's own drag, answered copy; DS1's judge sees no move
            let dragged = try await Self.drop(office, on: Self.dropRow(annaID), [one.path], source: "own")
            #expect(dragged["operation"].string == "copy" && dragged["performed"].bool == true, "\(dragged)")
            try await anna.app.waitUntil(timeout: 15, "Anna is asked again") { Self.asking($0, name: "Report.pdf") }
            _ = try await anna.app.command("superdrop.test.accept")
            try await anna.app.waitUntil(timeout: 25, "saved again") { Self.saved($0, count: 2) }
            try await Task.sleep(for: .milliseconds(700))  // DS1 looks at the journal a moment after a drag
            state = try await office.app.state()
            let dropStack = state.feature("dropstack")
            #expect(dropStack["count"].int == 1, "still kept: \(dropStack["items"])")
            #expect(dropStack["items"].array.first?["path"].string.map { $0.hasSuffix("/Report.pdf") } == true)
            let journal = state.feature("fileops")["journal"].array
            #expect(!journal.contains { $0["op"].string == "move" }, "no move was journaled: \(journal)")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: 5 · choose mode and the palette

    @Test("Send with Super Drop… opens the map in choose mode: the strip names what is sent, Esc cancels, a click on a computer sends; the palette lists it; a grey computer is no choice")
    func chooseMode() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        do {
            let annaID = try await anna.id()
            let made = try await Self.fileAndSelect(office, "Report.pdf", bytes: 80_000)

            // the palette lists the command (⌘K, then a few letters)
            try await office.app.key("cmd+k")
            try await office.app.waitUntil("the palette is open") { $0.feature("palette")["open"].bool == true }
            try await office.app.type("send with super")
            try await office.app.waitUntil("the palette finds it") {
                $0.feature("palette")["sections"].array.contains { section in
                    section["rows"].array.contains { $0["title"].string == "Send with Super Drop…" }
                }
            }
            try await office.app.screenshot("NB11-palette")
            try await office.app.key("escape")
            try await office.app.waitUntil("the palette is closed") { $0.feature("palette")["open"].bool != true }

            // File ▸ Send with Super Drop… (no shortcut)
            let line = try await office.app.menu(["File", "Send with Super Drop…"])
            #expect(line.found && line.enabled && line.performed, "\(line)")
            try await office.app.waitUntil(timeout: 8, "choose mode on the map") { Self.send($0)["choose"]["active"].bool == true && $0.pane.viewMode == "superdrop" }
            let strip = try await Self.send(office.app.state())["choose"]
            #expect(strip["strip"].string == "Choose a computer to send “Report.pdf”", "\(strip)")
            #expect(try await office.app.element(identifier: "superdrop.choose.strip") != nil)
            try await office.app.screenshot("NB11-choose")

            // Esc cancels: nothing was sent
            _ = try await office.app.key("escape")
            try await office.app.waitUntil("choose mode ended") { Self.send($0)["choose"]["active"].bool == false }
            #expect(Self.sentWays(try await office.app.state()).isEmpty)

            // again: the strip's Cancel button ends it too
            try await office.app.click(identifier: "tab:0")
            try await Self.select(office, made.path)
            _ = try await office.app.command("superdrop.send-choose")
            try await office.app.waitUntil(timeout: 8, "choose mode again") { Self.send($0)["choose"]["active"].bool == true }
            try await office.app.click(identifier: "superdrop.choose.cancel")
            try await office.app.waitUntil("choose mode ended by Cancel") { Self.send($0)["choose"]["active"].bool == false }

            // again: a click on Anna's node sends and leaves the mode
            try await office.app.click(identifier: "tab:0")
            try await Self.select(office, made.path)
            _ = try await office.app.command("superdrop.send-choose")
            try await office.app.waitUntil(timeout: 8, "choose mode a third time") { Self.send($0)["choose"]["active"].bool == true }
            try await office.app.click(identifier: "superdrop.peer:\(annaID)")
            try await Self.accept(anna, from: office, name: "Report.pdf")
            let after = try await Self.send(office.app.state())
            #expect(after["choose"]["active"].bool == false && after["choose"]["chosen"].int == 1, "\(after["choose"])")
            #expect(Self.sentWays(try await office.app.state()) == ["choose"])
            #expect(SuperDropSendTests.sha256(ofFileAt: anna.home.path("Downloads/Report.pdf")) == made.sha)
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: 6 · history

    static func history(_ state: AppState) -> [JSONValue] { send(state)["history"].array }

    @Test("History keeps what was sent and received with the right words; Show in Folder opens a tab with the items selected; a deleted item says Gone; Clear History asks first")
    func history() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        do {
            let annaID = try await anna.id()
            let officeID = try await office.id()

            // OFFICE sends Report.pdf (accepted) and Nope.txt (declined)
            let report = try await Self.fileAndSelect(office, "Report.pdf", bytes: 130_000)
            try await Self.rightClickMenu(office, report.path, ["Send with Super Drop", "ANNA-MBP"])
            try await Self.accept(anna, from: office, name: "Report.pdf")
            let nope = try SuperDropSendTests.makeFile(in: office.home.path, name: "Nope.txt", bytes: 5_000)
            try await Self.select(office, nope.path)
            _ = try await office.app.menu(["File", "Send with Super Drop", "ANNA-MBP"])
            try await anna.app.waitUntil(timeout: 15, "Anna is asked about Nope.txt") { Self.asking($0, name: "Nope.txt") }
            _ = try await anna.app.command("superdrop.test.decline")
            try await office.app.waitUntil(timeout: 15, "OFFICE sees Declined") { Self.outgoings($0).contains { $0["state"].string == "declined" } }

            // ANNA sends Back.txt to OFFICE (accepted): a receive in OFFICE's history
            let back = try SuperDropSendTests.makeFile(in: anna.home.path, name: "Back.txt", bytes: 7_000)
            try await anna.app.click(identifier: "tab:0")
            try await Self.select(anna, back.path)
            let sent = try await anna.app.menu(["File", "Send with Super Drop", "OFFICE-PC"])
            #expect(sent.found && sent.performed, "\(sent)")
            try await office.app.waitUntil(timeout: 15, "OFFICE is asked about Back.txt") { Self.asking($0, name: "Back.txt") }
            _ = try await office.app.command("superdrop.test.accept")
            try await office.app.waitUntil(timeout: 25, "Back.txt is saved") { Self.saved($0, count: 1) }
            _ = officeID

            // the words, newest first
            try await office.app.waitUntil(timeout: 10, "three entries") { Self.history($0).count == 3 }
            let entries = Self.history(try await office.app.state())
            #expect(entries.compactMap { $0["outcomeText"].string } == ["Received", "Declined", "Sent"], "\(entries)")
            #expect(entries.compactMap { $0["peer"].string } == ["From ANNA-MBP", "To ANNA-MBP", "To ANNA-MBP"])
            #expect(entries.compactMap { $0["what"].string } == ["Back.txt", "Nope.txt", "Report.pdf"])
            #expect(entries[2]["summary"].string?.hasPrefix("Report.pdf · ") == true, "a size follows the name: \(entries[2]["summary"])")
            #expect(entries[0]["canShow"].bool == true && entries[2]["canShow"].bool == true)

            // the page on the map: the same lines
            let shown = try await office.app.menu(["View", "Show Super Drop History"])
            #expect(shown.found && shown.performed, "\(shown)")
            try await office.app.waitUntil(timeout: 8, "the history page") { Self.send($0)["historyShown"].bool == true }
            let backID = entries[0]["id"].string ?? ""
            let what = try await office.app.waitForElement(timeout: 8, "the Back.txt line") { $0.identifier == "superdrop.history.what:\(backID)" }
            #expect(what.text.hasPrefix("Back.txt"), "\(what.text)")
            #expect(try await office.app.element(identifier: "superdrop.history.outcome:\(backID)")?.text == "Received")
            try await office.app.screenshot("NB11-history")

            // Show in Folder (the received file): a new tab on Downloads with Back.txt selected
            let tabsBefore = try await office.app.state().tabCount
            try JSONSerialization.data(withJSONObject: ["id": backID]).write(to: office.userData.appendingPathComponent("e2e-superdrop-job.json"))
            #expect(try await office.app.command("superdrop.test.history-show"))
            try await office.app.waitUntil(timeout: 8, "a tab on Downloads with Back.txt selected") {
                $0.tabCount == tabsBefore + 1 && $0.pane.path.hasSuffix("/Downloads") && $0.pane.selectedNames == ["Back.txt"]
            }

            // the sent file was deleted since: it says Gone and cannot be shown
            try FileManager.default.removeItem(atPath: report.path)
            let reportID = entries[2]["id"].string ?? ""
            try await office.app.waitUntil(timeout: 8, "the sent file is Gone") {
                Self.history($0).first { $0["id"].string == reportID }?["gone"].bool == true
            }
            // Clear History asks first: Cancel keeps it, Clear History empties it
            try await office.app.click(identifier: "tab:1")  // back to the Super Drop tab (the second tab; Show in Folder opened a third)
            _ = try await office.app.waitForElement(timeout: 8, "Clear History…") { $0.identifier == "superdrop.history.clear" }
            try await office.app.click(identifier: "superdrop.history.clear")
            try await office.app.waitUntil(timeout: 5, "the question") { $0.feature("sidebar")["alert"]["title"].string == "Clear the Super Drop history?" }
            _ = try await office.app.command("sidebar.alert-cancel")
            try await Task.sleep(for: .milliseconds(300))
            #expect(Self.history(try await office.app.state()).count == 3, "Cancel keeps the history")
            try await office.app.click(identifier: "superdrop.history.clear")
            try await office.app.waitUntil(timeout: 5, "the question again") { $0.feature("sidebar")["alert"]["title"].string == "Clear the Super Drop history?" }
            _ = try await office.app.command("sidebar.alert-default")
            try await office.app.waitUntil(timeout: 8, "the history is empty") { Self.history($0).isEmpty }
            _ = try await office.app.waitForElement(timeout: 8, "the empty page") { $0.identifier == "superdrop.history.empty" }
            _ = annaID
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    @Test("What the login helper received while the app was closed is in the history, merged by date with the app's own")
    func helperHistory() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        var helper: SuperDropHelperApp?
        var reopened: SuperExplorerApp?
        do {
            let officeID = try await SuperDropReceiveWhenClosedTests.switchedOnAndClosed(office)
            let h = try await SuperDropReceiveWhenClosedTests.helper(of: office, net)
            helper = h
            try await h.waitUntil(timeout: 15, "the helper announces") { $0["announcing"].bool == true }
            try await SuperDropReceiveWhenClosedTests.annaSeesOffice(anna, officeID)
            _ = try await SuperDropReceiveWhenClosedTests.send(from: anna, to: officeID, name: "Helper.pdf", bytes: 90_000)
            let asked = try await h.waitUntil(timeout: 15, "the helper is asked") { $0["incoming"][0]["state"].string == "asking" }
            let note = try #require(SuperDropReceiveWhenClosedTests.delivered(asked, category: "superdrop.question").first)
            try await h.pressNotification(id: note["id"].string ?? "", "accept")
            try await h.waitUntil(timeout: 25, "the file is saved") { $0["incoming"][0]["state"].string == "saved" }
            await h.quit()
            helper = nil

            // the app comes back: the receive is in its history, from the helper's own file
            let back = try await SuperDropReceiveWhenClosedTests.relaunch(office, net)
            reopened = back
            try await back.waitUntil(timeout: 15, "the helper's receive is in the history") {
                Self.history($0).contains { $0["what"].string == "Helper.pdf" && $0["outcomeText"].string == "Received" && $0["peer"].string == "From ANNA-MBP" }
            }
            let file = office.userData.appendingPathComponent("settings/superdrop-history-helper.json")
            #expect(FileManager.default.fileExists(atPath: file.path), "the helper wrote its OWN file")
        } catch {
            await helper?.quit()
            await reopened?.quit()
            await anna.app.quit()
            throw error
        }
        await helper?.quit()
        await reopened?.quit()
        await anna.app.quit()
    }

    // MARK: pictures

    @Test("The real popup of the right-click menu with the Send with Super Drop submenu open, as the system draws it")
    func realPopup() async throws {
        var net = try Net()
        defer { net.delete() }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let picture = root.appendingPathComponent("docs/screenshots/NB11-context-menu.png").path
        let (anna, office) = try await SuperDropSendTests.pair(
            &net, b: ["SE_POPUP_CAPTURE": picture, "SE_POPUP_SUBMENU": "Send with Super Drop"])
        do {
            _ = anna
            let made = try await Self.fileAndSelect(office, "Report.pdf")
            #expect(try await office.app.command("contextmenu.popup-probe"))
            let probe = try await office.app.state().feature("contextmenu")["popupProbe"]
            // with SE_POPUP_SUBMENU the outline is the open submenu's: the real popup holds our four lines
            #expect(probe["outline"].strings == ["ANNA-MBP", "Other Computers…", "-", "Open Super Drop"], "\(probe)")
            #expect(try await office.app.state().pane.selectedNames == [(made.path as NSString).lastPathComponent])
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    @Test("Pictures in dark: the sidebar with the computers and the history page")
    func darkPictures() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net, appearance: .dark)
        do {
            _ = try await office.app.setWindowHeight(1000)
            let report = try await Self.fileAndSelect(office, "Report.pdf", bytes: 130_000)
            try await Self.rightClickMenu(office, report.path, ["Send with Super Drop", "ANNA-MBP"])
            try await Self.accept(anna, from: office, name: "Report.pdf")
            _ = try await office.app.waitForElement(timeout: 10, "Anna's row") { $0.identifier.hasPrefix("sidebar.superdrop.computer:") }
            try await office.app.screenshot("NB11-sidebar-dark")
            _ = try await office.app.menu(["View", "Show Super Drop History"])
            try await office.app.waitUntil(timeout: 8, "the history page") { Self.send($0)["historyShown"].bool == true }
            try await office.app.screenshot("NB11-history-dark")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }
}
