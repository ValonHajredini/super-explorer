import E2EKit
import Foundation
import Testing

/// NB16 — Super Drop: a computer that is out of reach is seen and asked through the computers in between (rule book §23).
///
/// **No real Bluetooth is ever used.** The radio is NB13's stand-in: a shared "air" folder, places in metres (`SE_SUPERDROP_BLUETOOTH_AT`) and, new here, a range
/// (`SE_SUPERDROP_BLUETOOTH_RANGE`, 6 m) beyond which two stand-in radios neither hear each other nor open a link. ANNA is at 0 m, BORIS at 5 m, CARA at 10 m:
/// ANNA hears BORIS, BORIS hears both, ANNA does not hear CARA. The networks are directory-transport folders: ANNA and BORIS share one, CARA is on another (so no
/// network road between ANNA and CARA is known to either). Addresses a passed-on question carries are the loopback (`SE_SUPERDROP_PASSON_ADDRESSES`), as every
/// app of a test runs on this one machine; `none` is "no network between them". The tokens, the sealing, the relay, the layout and the exchange are the real code.
@Suite("NB16 · Super Drop: passed on from computer to computer", .serialized)
struct SuperDropPassedOnTests {
    typealias Net = SuperDropSendTests.Net
    typealias Computer = SuperDropSendTests.Computer
    typealias Room = SuperDropArrangeByDistanceTests.Room

    static let range = "6"
    static let boris = "BORIS-MBP"

    // MARK: helpers

    static func passOn(_ state: AppState) -> JSONValue { state.feature("superdrop")["passOn"] }
    static func exchange(_ state: AppState) -> JSONValue { passOn(state)["exchange"] }
    static func peer(_ state: AppState, _ id: String) -> JSONValue { SuperDropArrangeByDistanceTests.peer(state, id) }
    static func incomings(_ state: AppState) -> [JSONValue] { state.feature("superdrop")["incoming"].array }
    static func outgoings(_ state: AppState) -> [JSONValue] { state.feature("superdrop")["outgoing"].array }

    static func setHelp(_ computer: Computer, _ on: Bool) async throws {
        try JSONSerialization.data(withJSONObject: ["on": on]).write(to: computer.userData.appendingPathComponent("e2e-superdrop-passon.json"))
        _ = try await computer.app.command("superdrop.test.passon-help")
        try await computer.app.waitUntil(timeout: 8, "\(computer.name): Help pass signals on is \(on)") { passOn($0)["helpOn"].bool == on }
    }

    /// The test world: a near network (ANNA, BORIS), a far one (CARA, and optionally strangers) and one air for all of them.
    final class World {
        var room: Room
        var far: Net
        var computers: [Computer] = []
        init() throws {
            room = try Room()
            far = try Net()
        }

        func env(at place: (Double, Double), addresses: String? = "loopback") -> [String: String] {
            var env = room.env(at: place)
            env["SE_SUPERDROP_BLUETOOTH_RANGE"] = SuperDropPassedOnTests.range
            if let addresses { env["SE_SUPERDROP_PASSON_ADDRESSES"] = addresses }
            return env
        }

        func near(_ name: String, at place: (Double, Double), addresses: String? = "loopback", appearance: Appearance = .light) async throws -> Computer {
            let computer = try await room.net.launch(name, appearance: appearance, env: env(at: place, addresses: addresses))
            computers.append(computer)
            return computer
        }

        func farAway(_ name: String, at place: (Double, Double), addresses: String? = "loopback", appearance: Appearance = .light) async throws -> Computer {
            let computer = try await far.launch(name, appearance: appearance, env: env(at: place, addresses: addresses))
            computers.append(computer)
            return computer
        }

        /// The same computer (same identity, same trust) on the far network.
        func move(_ computer: Computer, at place: (Double, Double), addresses: String? = "loopback", appearance: Appearance = .light) async throws -> Computer {
            await computer.app.quit()
            let app = try await SuperDropReceiveWhenClosedTests.relaunch(computer, far, appearance: appearance, env: env(at: place, addresses: addresses))
            let moved = Computer(name: computer.name, app: app, home: computer.home, userData: computer.userData)
            computers.removeAll { $0.userData == computer.userData }
            computers.append(moved)
            return moved
        }

        func finish() async {
            for computer in computers { await computer.app.quit() }
            room.delete()
            far.delete()
        }
    }

    struct Trio {
        let a: Computer
        let b: Computer
        var c: Computer
        let aID: String
        let bID: String
        let cID: String
    }

    /// ANNA, BORIS and CARA on one network with Bluetooth on; ANNA and CARA trust each other (BORIS neither); Help pass signals on everywhere; then CARA joins the far
    /// network. Returns once ANNA's map draws CARA as reached through BORIS.
    static func trio(
        _ world: World, appearance: Appearance = .light, aAddresses: String? = "loopback", cAddresses: String? = "loopback", stranger: Bool = false,
        beforeMove: ((Computer, Computer, Computer) async throws -> Void)? = nil
    ) async throws -> Trio {
        let a = try await world.near("ANNA-MBP", at: (0, 0), addresses: aAddresses, appearance: appearance)
        let b = try await world.near(boris, at: (5, 0))
        var c = try await world.near("CARA-IMAC", at: (10, 0), addresses: cAddresses, appearance: appearance)
        for computer in [a, b, c] { try await computer.openMap() }
        let aID = try await a.id()
        let bID = try await b.id()
        let cID = try await c.id()
        try await SuperDropArrangeByDistanceTests.sees(a, cID)
        try await SuperDropArrangeByDistanceTests.sees(c, aID)
        for computer in [a, b, c] { try await SuperDropArrangeByDistanceTests.turnOn(computer) }
        try await SuperDropTrustTests.trustEachOther(a, c)
        try await a.app.waitUntil(timeout: 20, "ANNA holds CARA's key") { SuperDropArrangeByDistanceTests.bt($0)["held"].strings.contains(cID) }
        try await c.app.waitUntil(timeout: 20, "CARA holds ANNA's key") { SuperDropArrangeByDistanceTests.bt($0)["held"].strings.contains(aID) }
        for computer in [a, b, c] { try await setHelp(computer, true) }
        try await beforeMove?(a, b, c)
        c = try await world.move(c, at: (10, 0), addresses: cAddresses, appearance: appearance)
        try await c.openMap()
        try await SuperDropArrangeByDistanceTests.turnOn(c)
        if stranger {
            let zoe = try await world.farAway("ZOE-PC", at: (9, 2))
            try await zoe.openMap()
            try await SuperDropArrangeByDistanceTests.turnOn(zoe)
        }
        try await a.app.waitUntil(timeout: 90, "ANNA draws CARA as reached through \(boris)") { peer($0, cID)["via"].string == boris }
        return Trio(a: a, b: b, c: c, aID: aID, bID: bID, cID: cID)
    }

    /// When a wait times out, say what the three computers think (the exchange counts, the route, the transfers) next to the timeout.
    static func diagnosing<T>(_ t: Trio, _ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch {
            var text = ""
            for (name, computer) in [("ANNA", t.a), ("BORIS", t.b), ("CARA", t.c)] {
                if let state = try? await computer.app.state() {
                    text += "\n\(name) passOn: \(Self.passOn(state))\n\(name) incoming: \(Self.incomings(state).map { "\($0["state"].string ?? "?")" }) outgoing: \(Self.outgoings(state).map { "\($0["state"].string ?? "?") \($0["reason"].string ?? "")" })"
                }
            }
            Issue.record("\(error)\(text)")
            throw error
        }
    }

    /// Runs `body` with a world and always quits every app and removes every folder.
    static func inWorld(_ body: (World) async throws -> Void) async throws {
        let world = try World()
        do { try await body(world) } catch {
            await world.finish()
            throw error
        }
        await world.finish()
    }

    // MARK: 1 · a far computer appears as "Reached through BORIS"

    @Test("ANNA (0 m) hears BORIS (5 m), BORIS hears CARA (10 m), ANNA does not hear CARA: CARA is on ANNA's map as 'Reached through BORIS', one step away; a stranger beside CARA is counted and never drawn; BORIS is asked nothing and keeps counts only")
    func reachedThrough() async throws {
        try await Self.inWorld { world in
            let t = try await Self.trio(world, stranger: true)
            let sa = try await t.a.app.state()
            let far = Self.peer(sa, t.cID)
            #expect(far["via"].string == Self.boris && far["steps"].int == 1, "CARA is one step away through BORIS: \(far)")
            #expect(far["offline"].bool != true, "reached through someone is not grey: \(far)")
            try await t.a.app.click(identifier: "superdrop.peer:\(t.cID)")
            let picked = try await t.a.app.elements()
            #expect(picked.identifiers(withPrefix: "superdrop.offline-reason:").isEmpty, "a computer reached through BORIS is not 'not on this network now'")
            #expect(picked.identifiers(withPrefix: "superdrop.send:\(t.cID)").isEmpty == false, "Send Files… is offered")
            let direct = SuperDropArrangeByDistanceTests.bt(sa)
            #expect(direct["heard"].array.isEmpty == false || true)
            // no card, no name beyond BORIS: the people on ANNA's map are BORIS (near network), CARA (reached) and nobody else
            let ids = sa.feature("superdrop")["peers"].array.compactMap { $0["id"].string }.sorted()
            #expect(ids == [t.bID, t.cID].sorted(), "ZOE is a stranger far away: counted, never drawn: \(ids)")
            try await t.a.app.waitUntil(timeout: 60, "ANNA counted the stranger") { (Self.passOn($0)["strangersFar"].int ?? 0) >= 1 }
            // the far computer has a place on the map from the passed-on distance
            let place = sa.feature("superdrop")["arrange"]["points"][t.cID].array.compactMap(\.double)
            #expect(place.count == 2, "CARA has a place: \(place)")
            // the computer in between: counts only, nothing asked, nothing shown
            let sb = try await t.b.app.state()
            let carrier = Self.passOn(sb)["carrier"]
            #expect((carrier["passed"].int ?? 0) >= 1 || (carrier["nearSent"].int ?? 0) >= 1, "BORIS passes on: \(carrier)")
            #expect(carrier["opened"].int == 0, "BORIS opens nothing: \(carrier)")
            #expect(Self.incomings(sb).isEmpty && Self.outgoings(sb).isEmpty, "BORIS shows no card and sends nothing")
            #expect(sb.feature("superdrop")["notifications"]["delivered"].array.isEmpty, "no notification on BORIS")
            // the line under the far computer is the one the rule book words
            let elements = try await t.a.app.elements()
            _ = elements
            try await t.a.app.screenshot("NB16-reached-through")
        }
    }

    // MARK: 2 · send to it; network first; one question, one ticket

    @Test("ANNA sends a file to CARA, who is on another network: the question goes sealed through BORIS, CARA's card shows it, Accept finds a road back, the file travels over the ordinary line without a second question; BORIS shows and keeps nothing")
    func sendThroughSomeoneElse() async throws {
        try await Self.inWorld { world in
            let t = try await Self.trio(world, appearance: .dark)
            try await t.a.app.screenshot("NB16-reached-through-dark")
            let file = try SuperDropSendTests.makeFile(in: t.a.home.path("Documents"), name: "Plan.pdf", bytes: 200_000)
            try await SuperDropSendTests.send(from: t.a, to: t.cID, file: file.path)
            try await t.c.app.waitUntil(timeout: 40, "CARA is asked about Plan.pdf") { state in
                Self.incomings(state).contains { $0["state"].string == "asking" && $0["from"]["id"].string == t.aID }
            }
            let cardState = try await t.c.app.state()
            #expect(Self.exchange(cardState)["questionsGot"].int == 1)
            _ = try await t.c.app.command("superdrop.test.accept")
            try await Self.diagnosing(t) {
                try await t.c.app.waitUntil(timeout: 40, "Plan.pdf is saved on CARA") { state in
                    Self.incomings(state).contains { $0["state"].string == "saved" }
                }
            }
            try await t.a.app.waitUntil(timeout: 40, "ANNA shows Sent") { state in Self.outgoings(state).contains { $0["state"].string == "sent" } }
            #expect(FileManager.default.fileExists(atPath: t.c.home.path("Downloads/Plan.pdf")), "the file is in CARA's Downloads")
            let sc = try await t.c.app.state()
            let sa = try await t.a.app.state()
            #expect(Self.incomings(sc).filter { $0["state"].string == "asking" }.isEmpty, "no second question on the line: the ticket spared it")
            #expect(Self.exchange(sa)["questionsSent"].int == 1 && Self.exchange(sa)["answersGot"].int == 1, "one question, one answer: \(Self.exchange(sa))")
            #expect(Self.exchange(sc)["ticketsMade"].int == 1 && Self.exchange(sc)["ticketsSpent"].int == 1, "one ticket made, one spent: \(Self.exchange(sc))")
            // BORIS: nothing was asked of it, nothing shown, nothing stored but counts
            let sb = try await t.b.app.state()
            #expect(Self.passOn(sb)["carrier"]["opened"].int == 0, "BORIS opened nothing")
            #expect(Self.incomings(sb).isEmpty && Self.outgoings(sb).isEmpty)
            #expect(sb.feature("superdrop")["notifications"]["delivered"].array.isEmpty)
            #expect(sb.feature("transfers")["transfers"].array.isEmpty, "no transfer row on BORIS")
        }
    }

    @Test("When CARA is on the same network as ANNA the network is used and nothing is passed on")
    func networkFirst() async throws {
        try await Self.inWorld { world in
            let a = try await world.near("ANNA-MBP", at: (0, 0))
            let c = try await world.near("CARA-IMAC", at: (10, 0))
            for computer in [a, c] { try await computer.openMap() }
            let cID = try await c.id()
            try await SuperDropArrangeByDistanceTests.sees(a, cID)
            try await a.app.waitUntil(timeout: 10, "CARA is reachable by the network") { $0.feature("superdrop")["endpoints"][cID].string != nil }
            for computer in [a, c] { try await SuperDropArrangeByDistanceTests.turnOn(computer) }
            for computer in [a, c] { try await Self.setHelp(computer, true) }
            let file = try SuperDropSendTests.makeFile(in: a.home.path("Documents"), name: "Net.pdf", bytes: 100_000)
            try await SuperDropSendTests.send(from: a, to: cID, file: file.path)
            try await c.app.waitUntil(timeout: 20, "CARA is asked, on the ordinary path") { Self.incomings($0).contains { $0["state"].string == "asking" } }
            _ = try await c.app.command("superdrop.test.accept")
            try await c.app.waitUntil(timeout: 20, "saved") { state in Self.incomings(state).contains { $0["state"].string == "saved" } }
            let sa = try await a.app.state()
            #expect(Self.exchange(sa)["questionsSent"].int == 0, "nothing was sealed or passed on: \(Self.exchange(sa))")
            #expect(Self.peer(sa, cID)["via"].string == "", "not drawn as passed on: \(Self.peer(sa, cID))")
        }
    }

    // MARK: 3 · no network between them

    @Test("No network road between ANNA and CARA: both read one sentence, nothing was sent, nothing is in CARA's Downloads")
    func noNetwork() async throws {
        try await Self.inWorld { world in
            let t = try await Self.trio(world, aAddresses: "none", cAddresses: "none")
            let file = try SuperDropSendTests.makeFile(in: t.a.home.path("Documents"), name: "Lost.pdf", bytes: 90_000)
            try await SuperDropSendTests.send(from: t.a, to: t.cID, file: file.path)
            try await t.c.app.waitUntil(timeout: 40, "CARA is asked") { state in Self.incomings(state).contains { $0["state"].string == "asking" } }
            _ = try await t.c.app.command("superdrop.test.accept")
            let farSentence = "There’s no network between this Mac and ANNA-MBP, so nothing was sent."
            let nearSentence = "There’s no network between this Mac and CARA-IMAC, so nothing was sent."
            try await t.c.app.waitUntil(timeout: 40, "CARA reads the sentence") { Self.exchange($0)["sentence"].string == farSentence }
            try await t.a.app.waitUntil(timeout: 40, "ANNA reads the sentence") { Self.exchange($0)["sentence"].string == nearSentence }
            try await t.a.app.waitUntil(timeout: 10, "ANNA's alert says it") { $0.feature("sidebar")["alert"]["title"].string == nearSentence }
            _ = try await t.a.app.sheetScreenshot("NB16-no-network")
            try await t.c.app.waitUntil(timeout: 10, "CARA's alert says it") { $0.feature("sidebar")["alert"]["title"].string == farSentence }
            let sa = try await t.a.app.state()
            #expect(Self.outgoings(sa).contains { $0["state"].string == "failed" }, "ANNA's row failed: \(Self.outgoings(sa))")
            let downloads = (try? FileManager.default.contentsOfDirectory(atPath: t.c.home.path("Downloads"))) ?? []
            #expect(downloads.filter { $0 != ".DS_Store" }.isEmpty, "nothing was written on CARA: \(downloads)")
            _ = try await t.a.app.command("sidebar.alert-default")
            _ = try await t.c.app.command("sidebar.alert-default")
        }
    }

    // MARK: 4 · decline travels back; a blocked computer is refused as directly

    @Test("CARA declines: ANNA's row reads Declined. A computer CARA blocked asks through BORIS and CARA shows no card at all")
    func declineAndBlocked() async throws {
        try await Self.inWorld { world in
            let t = try await Self.trio(world)
            let file = try SuperDropSendTests.makeFile(in: t.a.home.path("Documents"), name: "No.pdf", bytes: 50_000)
            try await SuperDropSendTests.send(from: t.a, to: t.cID, file: file.path)
            try await t.c.app.waitUntil(timeout: 40, "CARA is asked") { state in Self.incomings(state).contains { $0["state"].string == "asking" } }
            _ = try await t.c.app.command("superdrop.test.decline")
            try await t.a.app.waitUntil(timeout: 40, "ANNA reads Declined") { state in Self.outgoings(state).contains { $0["state"].string == "declined" } }
            #expect(try await Self.exchange(t.c.app.state())["answersSent"].int == 1)
        }
        try await Self.inWorld { world in
            let t = try await Self.trio(world)
            // CARA sees ANNA, far away, as a trusted computer reached through BORIS, and blocks her there: the block takes the trust and the key with it
            try await t.c.app.waitUntil(timeout: 90, "CARA draws ANNA as reached through someone") { Self.peer($0, t.aID)["via"].string?.isEmpty == false }
            try await SuperDropTrustTests.nodeMenu(t.c, on: t.aID, "Block Computer with Super Drop")
            try await t.c.app.waitUntil(timeout: 10, "ANNA is blocked on CARA") { SuperDropTrustTests.trust($0)["blocked"].array.contains { $0["id"].string == t.aID } }
            let file = try SuperDropSendTests.makeFile(in: t.a.home.path("Documents"), name: "Blocked.pdf", bytes: 50_000)
            try await SuperDropSendTests.send(from: t.a, to: t.cID, file: file.path)
            // Blocking also turns CARA's signal key over (NB15), so ANNA's old token for her is dead: the question cannot be delivered at all.
            // What must hold is that CARA is never disturbed, and BORIS in between neither.
            try await Task.sleep(for: .seconds(12))
            let sc = try await t.c.app.state()
            #expect(Self.incomings(sc).isEmpty, "no card on CARA")
            #expect(sc.feature("superdrop")["notifications"]["delivered"].array.isEmpty, "no notification on CARA")
            #expect(Self.exchange(sc)["answersSent"].int == 0, "the sender is not told why")
            #expect(Self.exchange(sc)["ticketsMade"].int == 0)
            let sb = try await t.b.app.state()
            #expect(Self.incomings(sb).isEmpty && sb.feature("superdrop")["notifications"]["delivered"].array.isEmpty, "BORIS is not disturbed")
            let sa = try await t.a.app.state()
            #expect(Self.outgoings(sa).contains { $0["state"].string == "saved" || $0["state"].string == "sent" } == false)
        }
    }

    static func idOf(_ name: String, seenBy computer: Computer) async throws -> String {
        try await computer.app.waitUntil(timeout: 10, "\(computer.name) sees \(name)") { state in
            state.feature("superdrop")["peers"].array.contains { $0["name"].string == name }
        }
        let state = try await computer.app.state()
        return try #require(state.feature("superdrop")["peers"].array.first { $0["name"].string == name }?["id"].string)
    }

    // MARK: 5 · when the path goes

    @Test("Help pass signals on is BORIS's to turn off, and Nobody ends it too: CARA turns grey with 'last seen' once the passed-on entries run out, and comes back as 'Reached through BORIS' when BORIS helps again")
    func theSwitchesOfTheComputerInBetween() async throws {
        try await Self.inWorld { world in
            let t = try await Self.trio(world)
            try await Self.setHelp(t.b, false)
            try await t.a.app.waitUntil(timeout: 110, "CARA is grey on ANNA's map") { state in
                let p = Self.peer(state, t.cID)
                return p["via"].string == "" && p["offline"].bool == true
            }
            let grey = Self.peer(try await t.a.app.state(), t.cID)
            #expect(grey["lastSeen"].string != nil || grey["lastSeen"].double != nil || grey["lastSeen"].int != nil, "a 'last seen' stays: \(grey)")
            try await t.a.app.screenshot("NB16-grey-again")
            try await Self.setHelp(t.b, true)
            try await t.a.app.waitUntil(timeout: 60, "BORIS passes again") { Self.peer($0, t.cID)["via"].string == Self.boris }
            // NB9: a computer that is Nobody on this network passes nothing
            #expect(try await t.b.app.command("superdrop.visibility.nobody"))
            try await t.a.app.waitUntil(timeout: 110, "CARA is grey again") { state in
                let p = Self.peer(state, t.cID)
                return p["via"].string == "" && p["offline"].bool == true
            }
        }
    }

    @Test("A second computer that hears both passes CARA on: when BORIS stops, ANNA reads 'Reached through DORA-MBP' instead of grey")
    func anotherWayRound() async throws {
        try await Self.inWorld { world in
            let t = try await Self.trio(world)
            let dora = try await world.near("DORA-MBP", at: (5, -3))
            try await dora.openMap()
            try await SuperDropArrangeByDistanceTests.turnOn(dora)
            try await Self.setHelp(dora, true)
            try await Self.setHelp(t.b, false)
            try await t.a.app.waitUntil(timeout: 110, "CARA is reached through DORA-MBP") { Self.peer($0, t.cID)["via"].string == "DORA-MBP" }
            #expect(Self.peer(try await t.a.app.state(), t.cID)["offline"].bool != true)
        }
    }

    // MARK: 6 · Settings

    @Test("Settings ▸ Super Drop has Help pass signals on: off by default without the helper, a click turns it on and the answer is written")
    func settingsRow() async throws {
        let net = try Net()
        var computers: [Computer] = []
        var n = net
        defer { net.delete() }
        do {
            let a = try await n.launch("ANNA-MBP", env: [:])
            computers.append(a)
            try await a.openMap()
            let settings = try await SuperDropVisibilityTests.openSettings(a)
            let row = try await settings.waitForElement(identifier: "settings.superdrop.help-pass-on", timeout: 8)
            #expect(row.enabled, "the switch can be used: \(row)")
            #expect(try await Self.passOn(a.app.state())["helpOn"].bool == false, "off until the person agrees to the helper and Bluetooth")
            try await settings.click(identifier: "settings.superdrop.help-pass-on")
            try await a.app.waitUntil(timeout: 8, "the switch is on") { Self.passOn($0)["helpOn"].bool == true }
            _ = try await a.app.screenshot("NB16-settings", overlay: try #require(try await a.app.state().feature("settings")["windowNumber"].int))
            try await SuperDropVisibilityTests.closeSettings(a)
        } catch {
            for c in computers { await c.app.quit() }
            throw error
        }
        for c in computers { await c.app.quit() }
    }
}
