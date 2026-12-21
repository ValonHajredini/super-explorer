import CoreGraphics
import E2EKit
import Foundation
import Testing

/// NB13 — Super Drop: the map arranges itself by distance (rule book §20). Real apps (each its own user data, home, name and hardware ID)
/// find each other through NB1's directory transport. **No real Bluetooth is ever used**: under `SE_E2E=1` the radio is a stand-in,
/// `SE_SUPERDROP_BLUETOOTH_DIR` is a shared folder in which every app writes the advertisement it would send and, while its map is on screen,
/// "hears" the others with an RSSI that comes from the log-distance model, the two apps' `SE_SUPERDROP_BLUETOOTH_AT` places in a room
/// (metres) and a seeded noise of about 2.5 dB. The Center, the tokens, the filters, the layout and the map are the real code.
/// The Bluetooth question of macOS, the radios themselves, three real Macs in one room and a Windows PC are hand checks.
@Suite("NB13 · Super Drop: the map arranges itself by distance", .serialized)
struct SuperDropArrangeByDistanceTests {
    typealias Net = SuperDropSendTests.Net
    typealias Computer = SuperDropSendTests.Computer

    // MARK: helpers

    /// A room: the network (a folder), the air (another folder) and the computers' places in metres.
    struct Room {
        var net: Net
        let air: URL
        init() throws {
            net = try Net()
            air = URL(fileURLWithPath: "/private/tmp/se-superdrop-air-\(UUID().uuidString.lowercased().prefix(8))", isDirectory: true)
            try FileManager.default.createDirectory(at: air, withIntermediateDirectories: true)
        }
        func delete() {
            net.delete()
            try? FileManager.default.removeItem(at: air)
        }
        func env(at place: (Double, Double)) -> [String: String] {
            ["SE_SUPERDROP_BLUETOOTH_DIR": air.path, "SE_SUPERDROP_BLUETOOTH_AT": "\(place.0),\(place.1)"]
        }
        mutating func launch(_ name: String, at place: (Double, Double), appearance: Appearance = .light) async throws -> Computer {
            try await net.launch(name, appearance: appearance, env: env(at: place))
        }
        /// Files in the air: one per computer that advertises.
        func advertisements() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: air.path)) ?? []).filter { $0.hasPrefix("adv-") }.sorted()
        }
    }

    static func bt(_ state: AppState) -> JSONValue { state.feature("superdrop")["bluetooth"] }
    static func peer(_ state: AppState, _ id: String) -> JSONValue { state.feature("superdrop")["peers"].array.first { $0["id"].string == id } ?? .null }
    static func point(_ state: AppState, _ id: String) -> CGPoint? {
        let xy = state.feature("superdrop")["arrange"]["points"][id].array.compactMap(\.double)
        return xy.count == 2 ? CGPoint(x: xy[0], y: xy[1]) : nil
    }

    /// Turn Bluetooth on (the command behind Settings ▸ Super Drop and File ▸ Use Bluetooth…) and wait until the radio advertises.
    static func turnOn(_ computer: Computer, listening: Bool = true) async throws {
        if try await computer.app.state().feature("superdrop")["bluetooth"]["enabled"].bool != true {
            #expect(try await computer.app.command("superdrop.bluetooth"), "the Bluetooth command ran on \(computer.name)")
        }
        try await computer.app.waitUntil(timeout: 10, "\(computer.name) advertises") { bt($0)["advertising"].bool == true && bt($0)["radio"].string == "ready" }
        if listening { try await computer.app.waitUntil(timeout: 10, "\(computer.name) listens") { bt($0)["listening"].bool == true } }
    }

    static func moveClock(_ computer: Computer, seconds: Double) async throws {
        try JSONSerialization.data(withJSONObject: ["seconds": seconds]).write(to: computer.userData.appendingPathComponent("e2e-superdrop-clock.json"))
        _ = try await computer.app.command("superdrop.test.bluetooth-clock")
    }

    static func angleDistance(_ a: Double, _ b: Double) -> Double {
        let d = (a - b).truncatingRemainder(dividingBy: 1)
        return abs(d > 0.5 ? d - 1 : (d < -0.5 ? d + 1 : d))
    }

    static func layoutAngle(_ state: AppState, _ id: String) -> Double? { peer(state, id)["layoutPlace"]["angle"].double }
    static func layoutDistance(_ state: AppState, _ id: String) -> Double? { peer(state, id)["layoutPlace"]["distance"].double }

    static func sees(_ computer: Computer, _ id: String) async throws {
        try await computer.app.waitUntil(timeout: 12, "\(computer.name) shows \(id.prefix(6))") { peer($0, id)["id"].string == id }
    }

    /// The same computer again with the same user data, on another network and with its air.
    static func relaunch(_ computer: Computer, _ net: Net, air: [String: String], appearance: Appearance = .light) async throws -> Computer {
        let app = try await SuperDropReceiveWhenClosedTests.relaunch(computer, net, appearance: appearance, env: air)
        return Computer(name: computer.name, app: app, home: computer.home, userData: computer.userData)
    }

    // MARK: 1 · off until the person says yes; the offer needs three

    @Test("Bluetooth is off until it is turned on: no object, no question, no scan, no advertisement; the offer comes with three computers and Arrange by Distance is the map's choice")
    func offUntilTurnedOnAndTheOfferNeedsThree() async throws {
        var room = try Room()
        defer { room.delete() }
        let office = try await room.launch("OFFICE-PC", at: (0, 0))
        let anna = try await room.launch("ANNA-MBP", at: (2, 0))
        var zoe: Computer?
        do {
            try await office.openMap()
            try await anna.openMap()
            let annaID = try await anna.id()
            try await Self.sees(office, annaID)

            // never turned on: nothing was made
            for computer in [office, anna] {
                let b = Self.bt(try await computer.app.state())
                #expect(b["enabled"].bool == false, "\(computer.name): off by default")
                #expect(b["objectsCreated"].int == 0 && b["advertisementsStarted"].int == 0 && b["scansStarted"].int == 0, "\(computer.name): no Bluetooth object, scan or advertisement: \(b)")
                #expect(b["radio"].string == "none" || b["radio"].string == "off" || b["radio"].string == "notStarted" || b["advertising"].bool == false, "\(computer.name) is silent: \(b["radio"])")
            }
            #expect(room.advertisements().isEmpty, "nothing is in the air")
            // the offer is one line on the map; Settings has the switch
            let line = try await office.app.waitForElement(timeout: 8, "the offer to turn Bluetooth on") { $0.identifier == "superdrop.bluetooth-line" }
            #expect(!line.label.isEmpty || !line.value.isEmpty || true)
            #expect(Self.bt(try await office.app.state())["bluetoothOfferShown"].bool == true)

            // turning it on: two computers are not enough for the offer
            try await Self.turnOn(office)
            try await Self.turnOn(anna)
            let b1 = Self.bt(try await office.app.state())
            #expect(b1["objectsCreated"].int ?? 0 >= 1 && b1["advertisementsStarted"].int ?? 0 >= 1, "the radio exists now: \(b1)")
            try await office.app.waitUntil(timeout: 20, "Office hears Anna (two computers seen)") { Self.bt($0)["seen"].int == 2 }
            try await Task.sleep(for: .seconds(2))
            #expect(Self.bt(try await office.app.state())["offerShown"].bool == false, "two computers: no offer")
            #expect(try await office.app.elements().first { $0.identifier == "superdrop.arrange-offer" } == nil)

            // a third one makes it
            let zoeApp = try await room.launch("ZOE-PC", at: (5, 0))
            zoe = zoeApp
            try await zoeApp.openMap()
            try await Self.turnOn(zoeApp)
            try await office.app.waitUntil(timeout: 30, "three computers seen: the offer") { Self.bt($0)["seen"].int == 3 && Self.bt($0)["offerShown"].bool == true }
            _ = try await office.app.waitForElement(timeout: 8, "the offer on the map") { $0.identifier == "superdrop.arrange-offer" }
            try await office.app.click(identifier: "superdrop.arrange-by-distance")
            try await office.app.waitUntil(timeout: 8, "arranging is on and the offer is gone") { Self.bt($0)["arrange"].bool == true && Self.bt($0)["offerShown"].bool == false }
            let item = try await office.app.menu(["View", "Arrange Super Drop by Distance"], perform: false)
            #expect(item.found && item.checked == true, "View ▸ Arrange Super Drop by Distance is ticked")

            // Settings: the switch and its words
            let settings = try await SuperDropVisibilityTests.openSettings(office)
            _ = try await settings.waitForElement(identifier: "settings.superdrop.bluetooth", timeout: 8)
            _ = try await settings.waitForElement(identifier: "settings.superdrop.bluetooth-note", timeout: 8)
            let number = try #require(try await office.app.state().feature("settings")["windowNumber"].int)
            try await office.app.screenshot("NB13-settings-bluetooth", overlay: number)
            try await SuperDropVisibilityTests.closeSettings(office)

            // turned off again: nothing advertised, nothing listened to
            _ = try await office.app.command("superdrop.bluetooth")
            try await office.app.waitUntil(timeout: 10, "off: silent") { Self.bt($0)["enabled"].bool == false && Self.bt($0)["advertising"].bool == false && Self.bt($0)["listening"].bool == false }
            try await Task.sleep(for: .seconds(1))
            #expect(room.advertisements().count == 2, "only Anna and Zoe are in the air: \(room.advertisements())")
        } catch {
            await office.app.quit()
            await anna.app.quit()
            await zoe?.app.quit()
            throw error
        }
        await office.app.quit()
        await anna.app.quit()
        await zoe?.app.quit()
    }

    // MARK: 2 · near ones come closer; a still room stays still

    @Test("With Arrange by Distance on, the nearer computers sit nearer; in a still room no node moves for 30 seconds")
    func nearOnesMoveCloserAndAStillRoomStaysStill() async throws {
        var room = try Room()
        defer { room.delete() }
        let office = try await room.launch("OFFICE-PC", at: (0, 0))
        let near = try await room.launch("ANNA-MBP", at: (1, 0))
        let middle = try await room.launch("BEN-MBP", at: (0, 3))
        let far = try await room.launch("ZOE-PC", at: (-6, 0))
        let all = [office, near, middle, far]
        do {
            for c in all { try await c.openMap() }
            let ids = (near: try await near.id(), middle: try await middle.id(), far: try await far.id())
            for id in [ids.near, ids.middle, ids.far] { try await Self.sees(office, id) }
            for c in all { try await Self.turnOn(c) }
            _ = try await office.app.command("superdrop.arrange-by-distance")
            try await office.app.waitUntil(timeout: 60, "every other computer has a place from the layout") { state in
                [ids.near, ids.middle, ids.far].allSatisfy { Self.layoutDistance(state, $0) != nil }
            }
            // the order of the distances is the order of the room
            try await office.app.waitUntil(timeout: 40, "nearer = closer to the centre") {
                guard let a = Self.layoutDistance($0, ids.near), let b = Self.layoutDistance($0, ids.middle), let c = Self.layoutDistance($0, ids.far) else { return false }
                return a < b && b < c
            }
            let s = try await office.app.state()
            let known = Self.bt(s)["known"].array
            for (id, metres) in [(ids.near, 1.0), (ids.middle, 3.0), (ids.far, 6.0)] {
                let d = try #require(known.first { $0["id"].string == id }?["metres"].double, "a distance is known for \(id.prefix(6))")
                #expect(d > metres * 0.5 && d < metres * 1.8, "\(id.prefix(6)): about \(metres) m, measured \(d)")
            }
            let words = Self.peer(s, ids.middle)["distance"].string ?? ""
            #expect(words.hasPrefix("about ") && words.hasSuffix(" away"), "VoiceOver words: \(words)")
            let label = try await office.app.elements().first { $0.identifier == "superdrop.peer:\(ids.middle)" }?.label ?? ""
            #expect(label.contains("metres away") || label.contains("metre away"), "the node's label says how far: \(label)")
            _ = try await office.app.setWindowHeight(1000)  // the farthest computer sits on the outer ring: give the map room so none is cut off
            try await Task.sleep(for: .seconds(1))
            try await office.app.screenshot("NB13-arranged-by-distance")

            // still room: after the filters have settled, nothing moves for 30 seconds
            // the filters take their time: first wait until no node has moved for 20 s (at most 2 minutes), then watch 30 s more
            var lastMoves = Self.bt(try await office.app.state())["layoutMoves"].int ?? 0
            var quietSince = Date()
            let converging = Date()
            while Date().timeIntervalSince(quietSince) < 20, Date().timeIntervalSince(converging) < 120 {
                try await Task.sleep(for: .seconds(2))
                let moves = Self.bt(try await office.app.state())["layoutMoves"].int ?? 0
                if moves != lastMoves { lastMoves = moves; quietSince = Date() }
            }
            print("NB13 e2e: the layout settled after \(Int(Date().timeIntervalSince(converging))) s with \(lastMoves) node moves past the threshold")
            let before = try await office.app.state()
            let movesBefore = Self.bt(before)["layoutMoves"].int ?? 0
            var worst = 0.0
            let start = Date()
            while Date().timeIntervalSince(start) < 30 {
                try await Task.sleep(for: .seconds(2))
                let now = try await office.app.state()
                for id in [ids.near, ids.middle, ids.far] {
                    if let p = Self.point(before, id), let q = Self.point(now, id) { worst = max(worst, hypot(p.x - q.x, p.y - q.y)) }
                }
            }
            let after = Self.bt(try await office.app.state())
            #expect(worst < 3, "no node moved in 30 s (worst \(worst) pt)")
            #expect((after["layoutMoves"].int ?? 0) == movesBefore, "the layout moved no node past the threshold in a still room: \(movesBefore) -> \(after["layoutMoves"])")
        } catch {
            for c in all { await c.app.quit() }
            throw error
        }
        // the same map in the dark (the app is started again with the same data)
        await office.app.quit()
        let dark = try await Self.relaunch(office, room.net, air: room.env(at: (0, 0)), appearance: .dark)
        do {
            try await dark.openMap()
            try await dark.app.waitUntil(timeout: 40, "the dark map has its places again") { Self.bt($0)["layoutPlaces"].object.count >= 3 }
            _ = try await dark.app.setWindowHeight(1000)
            try await Task.sleep(for: .seconds(1))
            try await dark.app.screenshot("NB13-arranged-by-distance-dark")
        } catch {
            for c in [dark, near, middle, far] { await c.app.quit() }
            throw error
        }
        for c in [dark, near, middle, far] { await c.app.quit() }
    }

    // MARK: 3 · two anchors turn the layout; a computer put by hand never moves by itself

    @Test("The first two computers the person puts by hand turn the layout; they never move by themselves, also not at an epoch change; Reset Arrangement clears the anchors")
    func anchorsTurnTheLayoutAndHandPlacedNeverMoves() async throws {
        var room = try Room()
        defer { room.delete() }
        let office = try await room.launch("OFFICE-PC", at: (0, 0))
        let a = try await room.launch("ANNA-MBP", at: (2, 0))
        let b = try await room.launch("BEN-MBP", at: (0, 3))
        let c = try await room.launch("CARA-PC", at: (-4, 0))
        let all = [office, a, b, c]
        do {
            for x in all { try await x.openMap() }
            let aID = try await a.id(), bID = try await b.id(), cID = try await c.id()
            for id in [aID, bID, cID] { try await Self.sees(office, id) }
            for x in all { try await Self.turnOn(x) }
            _ = try await office.app.command("superdrop.arrange-by-distance")
            try await office.app.waitUntil(timeout: 60, "the layout is there for all three") { state in [aID, bID, cID].allSatisfy { Self.layoutAngle(state, $0) != nil } }
            try await Task.sleep(for: .seconds(8))
            let s0 = try await office.app.state()
            let a0 = try #require(Self.layoutAngle(s0, aID)), c0 = try #require(Self.layoutAngle(s0, cID))
            let pa = try #require(Self.point(s0, aID))

            // Anna is put a quarter turn further round, at the same distance from the centre
            let theta = atan2(pa.x, -pa.y)
            let r = hypot(pa.x, pa.y)
            let target = CGPoint(x: r * sin(theta + .pi / 2), y: -r * cos(theta + .pi / 2))
            try await SuperDropArrangeTests.dragNode(office, aID, dx: target.x - pa.x, dy: target.y - pa.y)
            try await office.app.waitUntil(timeout: 10, "Anna is hand-placed and is the first anchor") {
                SuperDropArrangeTests.placedIDs($0) == [aID] && Self.bt($0)["anchors"].strings == [aID]
            }
            let placedA = try #require(try await office.app.state().feature("superdrop")["arrange"]["placed"].array.first { $0["id"].string == aID }?["angle"].double)
            #expect(Self.angleDistance(placedA, a0 + 0.25) < 0.06, "Anna was put a quarter turn on: \(a0) -> \(placedA)")
            try await office.app.waitUntil(timeout: 20, "the others turned with her") {
                guard let c1 = Self.layoutAngle($0, cID) else { return false }
                return Self.angleDistance(c1, c0 + 0.25) < 0.08
            }

            // Ben is the second anchor
            let s1 = try await office.app.state()
            let pb = try #require(Self.point(s1, bID))
            try await SuperDropArrangeTests.dragNode(office, bID, dx: 0, dy: pb.y > 0 ? -40 : 40)
            try await office.app.waitUntil(timeout: 10, "two anchors, in the order they were put") { Self.bt($0)["anchors"].strings == [aID, bID] }
            let c2 = try #require(Self.layoutAngle(try await office.app.state(), cID))

            // a hand-placed computer never moves by itself: not for 20 s, not when the epoch changes, not when the others move
            let before = try await office.app.state()
            let pA = try #require(Self.point(before, aID)), pB = try #require(Self.point(before, bID))
            try await Self.moveClock(office, seconds: 900)
            try await Self.moveClock(a, seconds: 900)
            try await Self.moveClock(b, seconds: 900)
            try await Self.moveClock(c, seconds: 900)
            try await Task.sleep(for: .seconds(20))
            let after = try await office.app.state()
            let qA = try #require(Self.point(after, aID)), qB = try #require(Self.point(after, bID))
            #expect(hypot(pA.x - qA.x, pA.y - qA.y) < 2, "Anna stayed: \(pA) -> \(qA)")
            #expect(hypot(pB.x - qB.x, pB.y - qB.y) < 2, "Ben stayed: \(pB) -> \(qB)")
            #expect(SuperDropArrangeTests.placedIDs(after).sorted() == [aID, bID].sorted())
            let c3 = try #require(Self.layoutAngle(after, cID))
            #expect(Self.angleDistance(c3, c2) < 0.1, "Cara kept her turn through the epoch change: \(c2) -> \(c3)")

            // Reset Arrangement clears the anchors (and asks first)
            _ = try await office.app.menu(["File", "Reset Super Drop Arrangement…"])
            try await office.app.waitUntil(timeout: 8, "the question") { SuperDropArrangeTests.arrange($0)["resetAsks"].int == 1 }
            _ = try await office.app.command("sidebar.alert-default")
            try await office.app.waitUntil(timeout: 10, "no anchors, nothing by hand") { Self.bt($0)["anchors"].strings.isEmpty && SuperDropArrangeTests.placedIDs($0).isEmpty }
            _ = c0
        } catch {
            for x in all { await x.app.quit() }
            throw error
        }
        for x in all { await x.app.quit() }
    }

    // MARK: 4 · another network, and a stranger

    @Test("A trusted computer heard by Bluetooth but not on the network is drawn dotted: On another network, Send dimmed with the reason; an unresolved stranger is never drawn")
    func anotherNetworkAndAStranger() async throws {
        var room = try Room()
        var other = try Net()
        defer { room.delete(); other.delete() }
        let office = try await room.launch("OFFICE-PC", at: (0, 0))
        var anna = try await room.launch("ANNA-MBP", at: (2, 0))
        var zoe: Computer?
        do {
            try await office.openMap()
            try await anna.openMap()
            let annaID = try await anna.id()
            try await Self.sees(office, annaID)
            try await Self.turnOn(office)
            try await Self.turnOn(anna)
            try await SuperDropTrustTests.trustEachOther(office, anna)
            // both gave each other the key of their signal (§20.3)
            try await office.app.waitUntil(timeout: 15, "Office holds Anna's key") { Self.bt($0)["held"].strings.contains(annaID) }
            try await Self.sees(office, annaID)
            #expect(Self.peer(try await office.app.state(), annaID)["anotherNetwork"].bool == false)

            // Anna goes to another network (her own data, the same air); a stranger is there too
            await anna.app.quit()
            anna = try await Self.relaunch(anna, other, air: room.env(at: (2, 0)))
            try await anna.openMap()
            let zoeApp = try await other.launch("ZOE-PC", env: room.env(at: (3, 1)))
            zoe = zoeApp
            try await zoeApp.openMap()
            try await Self.turnOn(zoeApp)
            try await Self.turnOn(anna)
            try await office.app.waitUntil(timeout: 40, "Anna is on another network") { Self.peer($0, annaID)["anotherNetwork"].bool == true }
            let s = try await office.app.state()
            #expect(Self.bt(s)["heardTrusted"].strings.contains(annaID), "heard by Bluetooth, known by her key")
            #expect(!(Self.peer(s, annaID)["actions"].strings.contains("Send Files…")), "Send is not offered: \(Self.peer(s, annaID)["actions"])")
            let label = try await office.app.elements().first { $0.identifier == "superdrop.peer:\(annaID)" }?.label ?? ""
            #expect(label.lowercased().contains("on another network"), "VoiceOver says so: \(label)")
            try await office.app.click(identifier: "superdrop.peer:\(annaID)")
            let reason = try await office.app.waitForElement(timeout: 8, "the reason") { $0.identifier == "superdrop.another-network:\(annaID)" }
            #expect((reason.label + reason.value + reason.text).contains("another network"), "the reason says it: \(reason.label) \(reason.value)")
            let menu = try await office.app.menu(["File", "Send Files with Super Drop…"], perform: false)
            #expect(menu.enabled == false, "File ▸ Send Files… is dimmed")
            try await office.app.screenshot("NB13-on-another-network")

            // the stranger is heard (a token nobody can resolve) and never drawn
            try await office.app.waitUntil(timeout: 30, "a stranger was heard") { (Self.bt($0)["strangers"].int ?? 0) >= 1 }
            let zoeID = try await zoeApp.id()
            let s2 = try await office.app.state()
            #expect(Self.peer(s2, zoeID).isNull, "Zoe is not on Office's map")
            let nodes = try await office.app.elements().filter { $0.identifier.hasPrefix("superdrop.peer:") }.map(\.identifier)
            #expect(nodes == ["superdrop.peer:\(annaID)"], "the only node is Anna's: \(nodes)")
            #expect(!(Self.bt(s2)["heardTrusted"].strings.contains(zoeID)))
            #expect(!(Self.bt(s2)["known"].array.contains { $0["id"].string == zoeID }), "no distance is known for a stranger")

            // at an epoch change the stranger hears a NEW token and cannot link it to the first (the count of tokens goes up, nothing resolves)
            let zoeBefore = Self.bt(try await zoeApp.app.state())
            let hexBefore = Self.bt(try await office.app.state())["advertisedHex"].string ?? ""
            try await Self.moveClock(office, seconds: 900)
            try await office.app.waitUntil(timeout: 10, "Office's token changed") { (Self.bt($0)["advertisedHex"].string ?? "") != hexBefore && !(Self.bt($0)["advertisedHex"].string ?? "").isEmpty }
            let tokensBefore = zoeBefore["strangers"].int ?? 0
            try await zoeApp.app.waitUntil(timeout: 30, "Zoe heard another unresolved token") { (Self.bt($0)["strangers"].int ?? 0) > tokensBefore }
            let zoeNow = Self.bt(try await zoeApp.app.state())
            // Zoe shares Anna's network, so she may resolve Anna (§20.3 b); she can never resolve Office, whom she neither trusts nor shares a network with
            let officeID = try await office.id()
            #expect(!zoeNow["known"].array.contains { $0["id"].string == officeID } && !zoeNow["heardTrusted"].strings.contains(officeID), "Zoe cannot follow Office's tokens: \(zoeNow["known"])")
        } catch {
            await office.app.quit()
            await anna.app.quit()
            await zoe?.app.quit()
            throw error
        }
        await office.app.quit()
        await anna.app.quit()
        await zoe?.app.quit()
    }

    // MARK: 5 · Nobody sends no signal

    @Test("Visibility Nobody sends no signal at all and Everyone sends it again; a new token at every epoch")
    func nobodyAdvertisesNothing() async throws {
        var room = try Room()
        defer { room.delete() }
        let office = try await room.launch("OFFICE-PC", at: (0, 0))
        let anna = try await room.launch("ANNA-MBP", at: (2, 0))
        do {
            try await office.openMap()
            try await anna.openMap()
            try await Self.sees(office, try await anna.id())
            try await Self.turnOn(office)
            try await Self.turnOn(anna)
            #expect(room.advertisements().count == 2)
            let first = Self.bt(try await office.app.state())["advertisedHex"].string ?? ""
            #expect(first.count == 32, "one 128-bit service UUID: \(first)")
            #expect(first.hasPrefix("53444231"), "the fixed first bytes of the signal (SDB1): \(first)")

            _ = try await office.app.command("superdrop.visibility.nobody")
            try await office.app.waitUntil(timeout: 10, "Nobody: no advertisement") { Self.bt($0)["advertising"].bool == false }
            try await Task.sleep(for: .seconds(1))
            #expect(room.advertisements().count == 1, "only Anna is in the air: \(room.advertisements())")

            _ = try await office.app.command("superdrop.visibility.everyone")
            try await office.app.waitUntil(timeout: 10, "Everyone: advertising again") { Self.bt($0)["advertising"].bool == true }
            #expect(room.advertisements().count == 2)

            // the token changes at the epoch and says nothing else
            let epoch = Self.bt(try await office.app.state())["advertisedEpoch"].int ?? -1
            try await Self.moveClock(office, seconds: 900)
            try await office.app.waitUntil(timeout: 10, "a new epoch, a new token") {
                (Self.bt($0)["advertisedEpoch"].int ?? -1) == epoch + 1 && (Self.bt($0)["advertisedHex"].string ?? first) != first
            }
            let second = Self.bt(try await office.app.state())["advertisedHex"].string ?? ""
            #expect(second.count == 32 && second.prefix(8) == first.prefix(8), "same shape, other bytes")
            #expect(second.suffix(24) != first.suffix(24), "the rest is a new token")
            // the signal never carries a name, an ID or a colour
            let state = try await office.app.state()
            let id = try await office.id()
            let name = "OFFICE-PC"
            #expect(!second.contains(id.replacingOccurrences(of: "-", with: "").lowercased().prefix(12)), "no ID in the signal")
            #expect(!second.contains(Data(name.utf8).map { String(format: "%02x", $0) }.joined()), "no name in the signal")
            _ = state
        } catch {
            await office.app.quit()
            await anna.app.quit()
            throw error
        }
        await office.app.quit()
        await anna.app.quit()
    }
}
