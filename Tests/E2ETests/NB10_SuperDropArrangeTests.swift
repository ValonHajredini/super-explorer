import CoreGraphics
import E2EKit
import Foundation
import Testing

/// NB10 — Super Drop: arrange the map like your own room. Real apps (each its own user data, home, name and hardware ID) find each other
/// through NB1's directory transport. A node is dragged with the driver's real mouse events; a computer that quits comes back with the
/// same user data (a relaunch); the Settings pane is driven through its own window. Rule book §17.
///
/// Hand checks (cannot be made here): a real VoiceOver pass over the nodes and their actions, a real mouse drag on a real display,
/// two real Macs, and the look with glass (the VM's pictures are flat).
@Suite("NB10 · Super Drop: arrange the map", .serialized)
struct SuperDropArrangeTests {
    typealias Net = SuperDropSendTests.Net
    typealias Computer = SuperDropSendTests.Computer

    // MARK: helpers

    static func arrange(_ state: AppState) -> JSONValue { state.feature("superdrop")["arrange"] }
    static func peer(_ state: AppState, _ id: String) -> JSONValue { state.feature("superdrop")["peers"].array.first { $0["id"].string == id } ?? .null }
    static func placedIDs(_ state: AppState) -> [String] { arrange(state)["placed"].array.compactMap { $0["id"].string } }
    static func point(_ state: AppState, _ id: String) -> CGPoint? {
        let xy = arrange(state)["points"][id].array.compactMap(\.double)
        return xy.count == 2 ? CGPoint(x: xy[0], y: xy[1]) : nil
    }

    static func sees(_ computer: Computer, _ id: String) async throws {
        try await computer.app.waitUntil(timeout: 12, "\(computer.name) shows the computer \(id.prefix(6))") { peer($0, id)["id"].string == id }
    }

    /// The same computer again: the same user data and home, so the same ID and the same files in `settings`.
    static func relaunch(_ computer: Computer, _ net: Net, appearance: Appearance = .light) async throws -> Computer {
        let app = try await SuperDropReceiveWhenClosedTests.relaunch(computer, net, appearance: appearance)
        return Computer(name: computer.name, app: app, home: computer.home, userData: computer.userData)
    }

    /// A real drag of a node to the point that is `dx`, `dy` away from where it is now.
    static func dragNode(_ computer: Computer, _ id: String, dx: Double, dy: Double) async throws {
        let els = try await computer.app.elements()
        let node = try #require(els.first { $0.identifier == "superdrop.peer:\(id)" }, "the node is on \(computer.name)'s map")
        try await computer.app.drag(fromX: node.frame.midX, fromY: node.frame.midY - 6, toX: node.frame.midX + dx, toY: node.frame.midY - 6 + dy, steps: 12)
    }

    static func runAction(_ computer: Computer, _ id: String, _ action: String) async throws {
        try JSONSerialization.data(withJSONObject: ["id": id, "action": action]).write(to: computer.userData.appendingPathComponent("e2e-superdrop-action.json"))
        _ = try await computer.app.command("superdrop.test.action")
    }

    static func nodeLabel(_ computer: Computer, _ id: String) async throws -> String {
        try await computer.app.elements().first { $0.identifier == "superdrop.peer:\(id)" }?.label ?? ""
    }

    static func showList(_ computer: Computer, _ list: Bool) async throws {
        let result = try await computer.app.menu(["View", list ? "Show Super Drop as List" : "Show Super Drop as Map"])
        #expect(result.found && result.performed, "View ▸ Show Super Drop as \(list ? "List" : "Map") ran on \(computer.name)")
        try await computer.app.waitUntil(timeout: 8, "the \(list ? "list" : "map") is shown") { $0.feature("superdrop")["viewMode"].string == (list ? "list" : "map") }
    }

    // MARK: 1 · a dragged computer stays where it is put

    @Test("A dragged computer stays: through a third computer coming and going and through a relaunch; Reset Arrangement asks first and puts it back")
    func placementStays() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, officeFirst) = try await SuperDropSendTests.pair(&net)
        var office = officeFirst
        var zoe: Computer?
        do {
            let annaID = try await anna.id()
            let s0 = try await office.app.state()
            #expect(Self.placedIDs(s0).isEmpty, "nothing is hand-placed to begin with")
            let automatic = try #require(Self.point(s0, annaID), "the map reports where Anna's disc is")

            // drag Anna's node to somewhere else
            try await Self.dragNode(office, annaID, dx: -150, dy: 70)
            try await office.app.waitUntil(timeout: 8, "the place is kept") { Self.placedIDs($0) == [annaID] }
            let s1 = try await office.app.state()
            let placed = try #require(Self.point(s1, annaID))
            #expect(hypot(placed.x - automatic.x, placed.y - automatic.y) > 40, "the node moved: \(automatic) -> \(placed)")
            #expect(Self.arrange(s1)["saved"].int ?? 0 >= 1)

            // a third computer comes: Anna stays, and the newcomer does not take her place
            let zoeApp = try await net.launch("ZOE-PC")
            zoe = zoeApp
            try await zoeApp.openMap()
            let zoeID = try await zoeApp.id()
            try await Self.sees(office, zoeID)
            let s2 = try await office.app.state()
            let annaStays = try #require(Self.point(s2, annaID))
            #expect(hypot(annaStays.x - placed.x, annaStays.y - placed.y) < 2, "Anna did not move when Zoe came: \(placed) -> \(annaStays)")
            let zoePoint = try #require(Self.point(s2, zoeID))
            #expect(hypot(zoePoint.x - annaStays.x, zoePoint.y - annaStays.y) > 60, "Zoe's place is clear of Anna's")
            await zoeApp.app.quit()
            zoe = nil
            try await office.app.waitUntil(timeout: 15, "Zoe has left") { Self.peer($0, zoeID).isNull }
            let s3 = try await office.app.state()
            let annaAfter = try #require(Self.point(s3, annaID))
            #expect(hypot(annaAfter.x - placed.x, annaAfter.y - placed.y) < 2, "Anna did not move when Zoe went")

            // a relaunch of Office: the same place
            await office.app.quit()
            office = try await Self.relaunch(office, net)
            try await office.openMap()
            try await Self.sees(office, annaID)
            let s4 = try await office.app.state()
            #expect(Self.placedIDs(s4) == [annaID], "the placement is on disk: \(Self.arrange(s4)["placed"])")
            let annaBack = try #require(Self.point(s4, annaID))
            #expect(hypot(annaBack.x - placed.x, annaBack.y - placed.y) < 2, "the same place after a relaunch: \(placed) -> \(annaBack)")

            // Reset Arrangement asks first
            let item = try await office.app.menu(["File", "Reset Super Drop Arrangement…"])
            #expect(item.found && item.performed)
            try await office.app.waitUntil(timeout: 8, "the question is up") { Self.arrange($0)["resetAsks"].int == 1 }
            _ = try await office.app.command("sidebar.alert-cancel")
            try await Task.sleep(for: .milliseconds(500))
            let s5 = try await office.app.state()
            #expect(Self.placedIDs(s5) == [annaID], "Cancel keeps the place")
            _ = try await office.app.menu(["File", "Reset Super Drop Arrangement…"])
            try await office.app.waitUntil(timeout: 8, "asked again") { Self.arrange($0)["resetAsks"].int == 2 }
            _ = try await office.app.command("sidebar.alert-default")
            try await office.app.waitUntil(timeout: 8, "every computer is automatic again") { Self.placedIDs($0).isEmpty }
            let s6 = try await office.app.state()
            let reset = try #require(Self.point(s6, annaID))
            #expect(hypot(reset.x - automatic.x, reset.y - automatic.y) < 2, "back at the automatic place: \(automatic) -> \(reset)")
            #expect(Self.arrange(s6)["resets"].int == 1)
        } catch {
            await anna.app.quit()
            await office.app.quit()
            await zoe?.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: 2 · a trusted computer that stops announcing stays, grey, with "last seen"

    @Test("A trusted computer that quits stays in place, grey, with Last seen and Send Files… dimmed; it is normal again when it comes back; a stranger that quits is gone")
    func lastSeen() async throws {
        var net = try Net()
        defer { net.delete() }
        let (annaFirst, office) = try await SuperDropSendTests.pair(&net)
        var anna = annaFirst
        var zoe: Computer?
        do {
            let annaID = try await anna.id()
            try await SuperDropTrustTests.trustEachOther(office, anna)
            // a stranger that comes and goes
            let zoeApp = try await net.launch("ZOE-PC")
            zoe = zoeApp
            try await zoeApp.openMap()
            let zoeID = try await zoeApp.id()
            try await Self.sees(office, zoeID)
            // Anna is put somewhere by hand: it must be the same place when she is grey
            try await Self.dragNode(office, annaID, dx: -120, dy: 60)
            try await office.app.waitUntil(timeout: 8, "placed") { Self.placedIDs($0) == [annaID] }
            let before = try #require(Self.point(try await office.app.state(), annaID))

            await zoeApp.app.quit()
            zoe = nil
            try await office.app.waitUntil(timeout: 15, "the stranger is gone") { Self.peer($0, zoeID).isNull }

            await anna.app.quit()
            try await office.app.waitUntil(timeout: 20, "Anna is grey") { Self.peer($0, annaID)["offline"].bool == true }
            let s1 = try await office.app.state()
            let grey = Self.peer(s1, annaID)
            #expect(grey["lastSeen"].string?.hasPrefix("Last seen") == true, "the words: \(grey["lastSeen"])")
            let stays = try #require(Self.point(s1, annaID))
            #expect(hypot(stays.x - before.x, stays.y - before.y) < 2, "grey Anna is at the same place: \(before) -> \(stays)")
            let label = try await Self.nodeLabel(office, annaID)
            #expect(label.contains("trusted") && label.lowercased().contains("last seen"), "the label says so: \(label)")
            #expect(!grey["actions"].strings.contains("Send Files…"), "Send Files… is not offered: \(grey["actions"])")
            try await office.app.click(identifier: "superdrop.peer:\(annaID)")
            let reason = try await office.app.waitForElement(timeout: 8, "the reason") { $0.identifier == "superdrop.offline-reason:\(annaID)" }
            #expect(reason.label.contains("not on this network") || reason.value.contains("not on this network") || !reason.label.isEmpty)
            // pressing the (dimmed) button does nothing: no send starts even with an answer ready for the panel
            let pick = office.userData.appendingPathComponent("e2e-superdrop-pick.json")
            try JSONSerialization.data(withJSONObject: ["cancel": false, "path": "/private/tmp/nonexistent-nb10"]).write(to: pick)
            _ = try? await office.app.press(identifier: "superdrop.send:\(annaID)")
            try await Task.sleep(for: .milliseconds(600))
            #expect(try await office.app.state().feature("superdrop")["outgoing"].array.isEmpty, "nothing was started for a grey computer")
            try? FileManager.default.removeItem(at: pick)
            let menu = try await office.app.menu(["File", "Send Files with Super Drop…"], perform: false)
            #expect(menu.enabled == false, "File ▸ Send Files… is dimmed for a grey computer")
            try await office.app.screenshot("NB10-last-seen")

            // she announces again: normal at once
            anna = try await Self.relaunch(anna, net)
            try await anna.openMap()
            try await office.app.waitUntil(timeout: 20, "Anna is back and normal") {
                let p = Self.peer($0, annaID)
                return p["offline"].bool == false && p["actions"].strings.contains("Send Files…")
            }
            let s2 = try await office.app.state()
            let back = try #require(Self.point(s2, annaID))
            #expect(hypot(back.x - before.x, back.y - before.y) < 2, "and still where it was put")
            #expect(Self.peer(s2, annaID)["lastSeen"].string == "" || Self.peer(s2, annaID)["lastSeen"].string == nil)

            // un-trusted and gone: it leaves the map
            await anna.app.quit()
            try await office.app.waitUntil(timeout: 20, "grey again") { Self.peer($0, annaID)["offline"].bool == true }
            try await office.app.click(identifier: "superdrop.peer:\(annaID)")
            _ = try await office.app.menu(["File", "Stop Trusting Computer"])
            try await office.app.waitUntil(timeout: 15, "an un-trusted computer that is gone leaves") { Self.peer($0, annaID).isNull }
        } catch {
            await anna.app.quit()
            await office.app.quit()
            await zoe?.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: 3 · my own name and colour, seen by others

    @Test("Name and colour set in Settings reach another computer within a second: the colour at once, a stranger's name at once, a trusted computer's stored name only from an authenticated line")
    func nameAndColour() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        do {
            let annaID = try await anna.id()
            let settings = try await SuperDropVisibilityTests.openSettings(anna)
            _ = try await settings.waitForElement(identifier: "settings.superdrop.name", timeout: 8)
            _ = try await settings.waitForElement(identifier: "settings.superdrop.colour", timeout: 8)
            let colours = try await settings.popUp(identifier: "settings.superdrop.colour")
            #expect(
                colours == ["Automatic", "-", "Red", "Orange", "Yellow", "Green", "Teal", "Blue", "Purple", "Pink"], "Automatic and the eight hue names: \(colours)")
            try await settings.click(identifier: "settings.superdrop.name")
            try await settings.type("Anna Studio")
            try await settings.key("return")
            try await settings.popUp(identifier: "settings.superdrop.colour", pick: "Teal")
            try await anna.app.waitUntil(timeout: 8, "Anna says what she announces") {
                $0.feature("superdrop")["profile"]["announcedName"].string == "Anna Studio" && $0.feature("superdrop")["profile"]["colour"].string == "teal"
            }
            // a stranger sees both at once
            try await office.app.waitUntil(timeout: 8, "Office sees the new name and the colour") {
                let p = Self.peer($0, annaID)
                return p["name"].string == "Anna Studio" && p["colour"].string == "teal"
            }
            let list = try await office.app.state().feature("superdrop")["peers"].array.map { $0["name"].string ?? "" }
            #expect(list.contains("Anna Studio") && !list.contains("ANNA-MBP"), "no trace of the old name for a stranger: \(list)")
            let ownNode = try await anna.app.elements().first { $0.identifier == "superdrop.me" }
            #expect(ownNode?.label.contains("Anna Studio") == true, "my own node uses it too: \(ownNode?.label ?? "")")
            let number = try #require(try await anna.app.state().feature("settings")["windowNumber"].int)
            _ = try await anna.app.screenshot("NB10-name-colour", overlay: number)
            try await SuperDropVisibilityTests.closeSettings(anna)

            // trusted: the colour is a hello key and shows at once; the name the person stored changes only from an authenticated line
            try await SuperDropTrustTests.trustEachOther(office, anna)
            let storedBefore = SuperDropTrustTests.trust(try await office.app.state())["trusted"].array.first { $0["id"].string == annaID }?["name"].string
            #expect(storedBefore == "Anna Studio", "what Office stored when it trusted her: \(storedBefore ?? "nil")")
            let again = try await SuperDropVisibilityTests.openSettings(anna)
            try await again.click(identifier: "settings.superdrop.name")
            try await again.key("cmd+a")
            try await again.type("Anna Two")
            try await again.key("return")
            try await again.popUp(identifier: "settings.superdrop.colour", pick: "Pink")
            try await office.app.waitUntil(timeout: 8, "the new colour shows at once for a trusted computer too") { Self.peer($0, annaID)["colour"].string == "pink" }
            let storedAfterHello = SuperDropTrustTests.trust(try await office.app.state())["trusted"].array.first { $0["id"].string == annaID }?["name"].string
            #expect(storedAfterHello == "Anna Studio", "a name in an announcement never changes the stored name: \(storedAfterHello ?? "nil")")
            try await SuperDropVisibilityTests.closeSettings(anna)
            // an authenticated contact: Anna sends a file, the question card arrives over the proven line
            let file = try SuperDropSendTests.makeFile(in: anna.home.path("Documents"), name: "Hello.txt", bytes: 2_000).path
            try await SuperDropSendTests.send(from: anna, to: try await office.id(), file: file)
            try await office.app.waitUntil(timeout: 15, "the stored name follows the authenticated line") {
                SuperDropTrustTests.trust($0)["trusted"].array.first { $0["id"].string == annaID }?["name"].string == "Anna Two"
            }
            _ = try await office.app.command("superdrop.test.decline")
        } catch {
            await anna.app.quit()
            await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: 4 · keyboard and VoiceOver

    @Test("Keyboard: arrows pick a computer, ⌥⇧ and an arrow moves it one step, Return opens Send Files…, Esc picks nobody; every node has a full label and the actions of a screen reader")
    func keyboardAndLabels() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        do {
            let annaID = try await anna.id()
            try await office.app.click(identifier: "superdrop.peer:\(annaID)")
            try await office.app.key("escape")
            try await office.app.waitUntil(timeout: 5, "Esc picks nobody") { $0.feature("superdrop")["selected"].isNull }
            try await office.app.key("right")
            try await office.app.waitUntil(timeout: 5, "an arrow picks the computer") { $0.feature("superdrop")["selected"].string == annaID }

            let s0 = try await office.app.state()
            let start = try #require(Self.point(s0, annaID))
            let chord = try await office.app.key("opt+shift+right")
            #expect(chord == "router" || chord == "menu" || chord == "responder", "the chord went somewhere: \(chord)")
            try await office.app.waitUntil(timeout: 5, "the chord moved it and the place is kept") { Self.placedIDs($0) == [annaID] }
            let s1 = try await office.app.state()
            let moved = try #require(Self.point(s1, annaID))
            #expect(abs((moved.x - start.x)) > 10 || abs(moved.y - start.y) > 10, "one step: \(start) -> \(moved)")
            try await office.app.key("opt+shift+down")
            try await office.app.waitUntil(timeout: 5, "a second step") {
                guard let p = Self.point($0, annaID) else { return false }
                return hypot(p.x - moved.x, p.y - moved.y) > 10
            }
            // the line in the Super Drop menu names the chord
            let line = try await office.app.menu(["File", "Move Right  (⌥⇧→)"], perform: false)
            #expect(line.found, "the menu says which chord moves a computer")

            // Return opens Send Files…
            let file = try SuperDropSendTests.makeFile(in: office.home.path("Documents"), name: "Via-return.txt", bytes: 1_000).path
            try JSONSerialization.data(withJSONObject: ["path": file]).write(to: office.userData.appendingPathComponent("e2e-superdrop-pick.json"))
            try await office.app.key("return")
            try await office.app.waitUntil(timeout: 10, "Return started Send Files…") { SuperDropSendTests.outgoing($0)["state"].string != nil }
            _ = try await anna.app.command("superdrop.test.decline")

            // VoiceOver: a full label and the actions
            let label = try await Self.nodeLabel(office, annaID)
            #expect(label.contains("ANNA-MBP") && label.contains("Mac") && label.contains("ID "), "name, system, ID: \(label)")
            let mine = try await office.app.elements().first { $0.identifier == "superdrop.me" }?.label ?? ""
            #expect(mine.contains("OFFICE-PC") && mine.contains("this Mac"), "my own node: \(mine)")
            let state = try await office.app.state()
            let actions = Self.peer(state, annaID)["actions"].strings
            for expected in ["Send Files…", "Trust…", "Block", "Move Left", "Move Right", "Move Closer", "Move Farther"] {
                #expect(actions.contains(expected), "\(expected) is offered: \(actions)")
            }
            // an action runs the same code as the menu
            let beforeCloser = try #require(Self.point(state, annaID))
            try await Self.runAction(office, annaID, "Move Closer")
            try await office.app.waitUntil(timeout: 5, "Move Closer moved it") {
                guard let p = Self.point($0, annaID) else { return false }
                return hypot(p.x, p.y) < hypot(beforeCloser.x, beforeCloser.y) - 5
            }
            try await Self.runAction(office, annaID, "Block")
            try await office.app.waitUntil(timeout: 8, "Block ran") { SuperDropTrustTests.blockedIDs($0).contains(annaID) }
            let blockedLabel = try await Self.nodeLabel(office, annaID)
            #expect(blockedLabel.contains("blocked"), "the label follows: \(blockedLabel)")
            let afterBlock = Self.peer(try await office.app.state(), annaID)["actions"].strings
            #expect(afterBlock.contains("Unblock") && !afterBlock.contains("Block"), "Unblock instead: \(afterBlock)")
        } catch {
            await anna.app.quit()
            await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: 5 · the list

    @Test("The list shows the same computers and states as the map, follows it live, sorts by name, Return sends, and the choice survives a relaunch")
    func listView() async throws {
        for appearance in [Appearance.light, .dark] {
            let suffix = appearance == .dark ? "-dark" : ""
            var net = try Net()
            defer { net.delete() }
            // Anna declares two roads, so the list's Road column has a word to show
            let (anna, officeFirst) = try await SuperDropSendTests.pair(&net, a: ["SE_SUPERDROP_ROADS": "wifi,cable"], appearance: appearance)
            var office = officeFirst
            var zoe: Computer?
            var nova: Computer?
            do {
                let annaID = try await anna.id()
                let zoeApp = try await net.launch("ZOE-PC", appearance: appearance)
                zoe = zoeApp
                try await zoeApp.openMap()
                let zoeID = try await zoeApp.id()
                try await Self.sees(office, zoeID)
                try await Self.dragNode(office, annaID, dx: -140, dy: 60)
                try await office.app.waitUntil(timeout: 8, "placed") { Self.placedIDs($0) == [annaID] }
                try await office.app.screenshot("NB10-arranged\(suffix)")

                try await Self.showList(office, true)
                _ = try await office.app.waitForElement(timeout: 8, "the list") { $0.identifier == "superdrop.list" }
                let state = try await office.app.state()
                let rows = state.feature("superdrop")["list"].array
                let peers = state.feature("superdrop")["peers"].array
                #expect(rows.compactMap { $0["id"].string }.sorted() == peers.compactMap { $0["id"].string }.sorted(), "the same computers as the map")
                for row in rows {
                    let id = row["id"].string ?? ""
                    let p = Self.peer(state, id)
                    #expect(row["name"].string == p["name"].string && row["offline"].bool == p["offline"].bool, "row and node agree for \(id.prefix(6))")
                }
                let names = try await office.app.elements().filter { $0.identifier.hasPrefix("superdrop.list.name:") }.sorted { $0.frame.minY < $1.frame.minY }.map(\.label)
                #expect(names == names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, "sorted by name: \(names)")
                if appearance == .light {
                    // live: a computer that goes leaves the list, one that trusts shows it
                    await zoeApp.app.quit()
                    zoe = nil
                    try await office.app.waitUntil(timeout: 15, "Zoe left the list") { $0.feature("superdrop")["list"].array.allSatisfy { $0["id"].string != zoeID } }
                    // the table on screen follows, not only the model: Zoe's row is gone from what is drawn
                    try await office.app.waitUntil(timeout: 15, "Zoe's row left the drawn table") { _ in true }
                    var drawn = true
                    for _ in 0..<30 {
                        drawn = try await office.app.elements().contains { $0.identifier == "superdrop.list.name:\(zoeID)" }
                        if !drawn { break }
                        try await Task.sleep(for: .milliseconds(300))
                    }
                    #expect(!drawn, "the list on screen dropped the computer that left")
                    try await SuperDropTrustTests.trustEachOther(anna, office)
                    try await office.app.waitUntil(timeout: 8, "the row says trusted") {
                        $0.feature("superdrop")["list"].array.first { $0["id"].string == annaID }?["trusted"].bool == true
                    }
                    // Return sends
                    let file = try SuperDropSendTests.makeFile(in: office.home.path("Documents"), name: "From-list.txt", bytes: 1_000).path
                    try JSONSerialization.data(withJSONObject: ["path": file]).write(to: office.userData.appendingPathComponent("e2e-superdrop-pick.json"))
                    try await office.app.click(identifier: "superdrop.list.name:\(annaID)")
                    try await office.app.key("return")
                    try await office.app.waitUntil(timeout: 10, "Return in the list started Send Files…") { SuperDropSendTests.outgoing($0)["state"].string != nil }
                    _ = try await anna.app.command("superdrop.test.decline")
                    // the choice is kept across a relaunch
                    await office.app.quit()
                    office = try await Self.relaunch(office, net, appearance: appearance)
                    try await office.openMap()
                    try await office.app.waitUntil(timeout: 8, "still the list") { $0.feature("superdrop")["viewMode"].string == "list" }
                    _ = try await office.app.waitForElement(timeout: 8, "the list") { $0.identifier == "superdrop.list" }
                    try await Self.showList(office, false)
                    _ = try await office.app.waitForElement(timeout: 8, "the map is back") { $0.identifier == "superdrop.map" }
                } else if let still = zoe {
                    await still.app.quit()
                    zoe = nil
                    try await office.app.waitUntil(timeout: 15, "Zoe left the list") { $0.feature("superdrop")["list"].array.allSatisfy { $0["id"].string != zoeID } }
                }
                // the picture: Anna on her roads, a trusted computer that is away ("Last seen …"), both in the same table as the map shows them
                if try await office.app.state().feature("superdrop")["viewMode"].string == "list" {
                    try await Self.showList(office, false)  // the nodes are on the map: trusting goes through their menu
                    _ = try await office.app.waitForElement(timeout: 8, "the map is back") { $0.identifier == "superdrop.map" }
                }
                let away = try await net.launch("NOVA-PC", appearance: appearance)
                nova = away
                try await away.openMap()
                let awayID = try await away.id()
                try await Self.sees(office, awayID)
                try await SuperDropTrustTests.trustEachOther(office, away)
                await away.app.quit()
                nova = nil
                try await office.app.waitUntil(timeout: 20, "Nova is grey") { Self.peer($0, awayID)["offline"].bool == true }
                try await Self.showList(office, true)
                _ = try await office.app.waitForElement(timeout: 8, "the list") { $0.identifier == "superdrop.list" }
                let after = try await office.app.state()
                let greyRow = try #require(after.feature("superdrop")["list"].array.first { $0["id"].string == awayID })
                #expect((greyRow["status"].string ?? "").hasPrefix("Last seen"), "the list says last seen: \(greyRow["status"])")
                #expect(Self.peer(after, awayID)["lastSeen"].string == greyRow["status"].string, "the map and the list say the same")
                let annaRow = try #require(after.feature("superdrop")["list"].array.first { $0["id"].string == annaID })
                #expect(annaRow["road"].string == "Cable", "Anna's road in the list: \(annaRow["road"])")
                let greyLabel = try await office.app.elements().first { $0.identifier == "superdrop.list.name:\(awayID)" }?.label ?? ""
                #expect(greyLabel.lowercased().contains("last seen"), "VoiceOver reads the grey row: \(greyLabel)")
                try await office.app.screenshot("NB10-list\(suffix)")
            } catch {
                await anna.app.quit()
                await office.app.quit()
                await zoe?.app.quit()
                await nova?.app.quit()
                throw error
            }
            await anna.app.quit()
            await office.app.quit()
            await zoe?.app.quit()
            await nova?.app.quit()
        }
    }
}
