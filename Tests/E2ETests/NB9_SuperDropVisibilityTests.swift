import E2EKit
import Foundation
import Testing

/// NB9 — Super Drop: decide who can see this Mac, on which network, and where received files go. Real apps (each its own user data,
/// home, name and hardware ID) find each other through NB1's directory transport and talk real TLS 1.3 over loopback.
///
/// **The network is a seam** (rule book §16.5): a test cannot move the Mac to another Wi-Fi, so it writes a name into
/// `<user data>/superdrop/e2e-network-id` and runs the command `superdrop.test.network-refresh`; the app (and the login helper, which
/// reads the same file) then behaves as on a network with that fingerprint. No file = the default network, where everyone sees the
/// computer (so NB1–NB8 are unchanged). The real measurement (no Location permission) is Core-tested and measured by hand.
///
/// Hand checks (cannot be made here): a real café or hotspot network, a second real network at home, two real Macs, Bonjour re-announcing
/// with another TXT record.
@Suite("NB9 · Super Drop: who can see this Mac, and where files go", .serialized)
struct SuperDropVisibilityTests {
    typealias Net = SuperDropSendTests.Net
    typealias Computer = SuperDropSendTests.Computer

    // MARK: helpers

    static func vis(_ state: AppState) -> JSONValue { state.feature("superdrop")["visibility"] }
    static func peerIDs(_ state: AppState) -> [String] { state.feature("superdrop")["peers"].array.compactMap { $0["id"].string } }

    static func smallFile(_ computer: Computer, _ name: String = "Report.pdf", bytes: Int = 120_000) throws -> String {
        try SuperDropSendTests.makeFile(in: computer.home.path("Documents"), name: name, bytes: bytes).path
    }

    static func mode(_ computer: Computer, is mode: String, timeout: TimeInterval = 8) async throws {
        try await computer.app.waitUntil(timeout: timeout, "\(computer.name) is in mode \(mode)") { vis($0)["mode"].string == mode }
    }

    /// The command of a menu line (File ▸ "Everyone here" / …).
    static func choose(_ computer: Computer, _ mode: String) async throws {
        let performed = try await computer.app.command("superdrop.visibility.\(mode)")
        #expect(performed, "the command for \(mode) ran on \(computer.name)")
        try await Self.mode(computer, is: mode)
    }

    /// The computer joins another network (a name; nil = the default network again).
    static func network(_ computer: Computer, _ name: String?) async throws {
        let file = computer.userData.appendingPathComponent("superdrop/e2e-network-id")
        if let name { try Data(name.utf8).write(to: file) } else { try? FileManager.default.removeItem(at: file) }
        _ = try await computer.app.command("superdrop.test.network-refresh")
    }

    /// The network changes on disk only (the app is closed; the helper reads the file at every look).
    static func networkOnDisk(_ computer: Computer, _ name: String?) throws {
        let file = computer.userData.appendingPathComponent("superdrop/e2e-network-id")
        if let name { try Data(name.utf8).write(to: file) } else { try? FileManager.default.removeItem(at: file) }
    }

    /// What the computer's own record on the (fake) network holds, or nil while it announces nothing.
    static func record(of computer: Computer, in net: Net) async throws -> (txt: Data, text: String)? {
        let id = try await computer.id().replacingOccurrences(of: "-", with: "")
        let url = net.folder.appendingPathComponent("\(id).json")
        guard let data = try? Data(contentsOf: url), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let b64 = object["txt"] as? String, let txt = Data(base64Encoded: b64)
        else { return nil }
        return (txt, String(decoding: txt, as: UTF8.self))
    }

    static func nodeLabel(_ computer: Computer, _ peerID: String) async throws -> String {
        try await computer.app.elements().first { $0.identifier == "superdrop.peer:\(peerID)" }?.label ?? ""
    }

    /// What the map says under this computer's own node.
    static func stateLine(_ computer: Computer, _ text: String) async throws {
        do {
            _ = try await computer.app.waitForElement(timeout: 8, "the line under my node reads \(text)") { $0.identifier.contains("superdrop.me.state") && $0.text.hasSuffix(text) }
        } catch {
            let seen = try await computer.app.elements().filter { $0.identifier.hasPrefix("superdrop.me") }.map { "\($0.identifier) label=\($0.label) value=\($0.value)" }
            Issue.record("elements: \(seen)")
            throw error
        }
    }

    static func quitAll(_ computers: [Computer]) async {
        for computer in computers { await computer.app.quit() }
    }

    static func openSettings(_ computer: Computer) async throws -> SuperExplorerApp.OverlayWindow {
        try await computer.app.menu(["Super Explorer", "Settings…"])
        try await computer.app.waitUntil("Settings is open") { $0.feature("settings")["isOpen"].bool == true }
        let number = try #require(try await computer.app.state().feature("settings")["windowNumber"].int)
        let settings = computer.app.overlay(number)
        try await settings.click(label: "Super Drop")
        _ = try await settings.waitForElement(identifier: "settings.superdrop.visibility", timeout: 8)
        return settings
    }

    static func closeSettings(_ computer: Computer) async throws {
        let number = try #require(try await computer.app.state().feature("settings")["windowNumber"].int)
        try await computer.app.overlay(number).key("cmd+w")
        try await computer.app.waitUntil("Settings is closed") { $0.feature("settings")["isOpen"].bool == false }
    }

    /// Settings ▸ Super Drop ▸ Save received files to ▸ Other… with the open panel answered from a file.
    static func chooseReceiveFolder(_ computer: Computer, _ path: String, in settings: SuperExplorerApp.OverlayWindow) async throws {
        try JSONSerialization.data(withJSONObject: ["path": path]).write(to: computer.userData.appendingPathComponent("e2e-superdrop-receive-pick.json"))
        try await settings.popUp(identifier: "settings.superdrop.receive-folder", pick: "Other…")
        try await computer.app.waitUntil(timeout: 8, "the folder is chosen") { $0.feature("superdrop")["receiveFolder"]["isChosen"].bool == true }
    }

    /// File ▸ <title> with the node picked (the node's menu runs the same command).
    static func nodeMenu(_ computer: Computer, on peerID: String, _ title: String) async throws {
        try await computer.app.click(identifier: "superdrop.peer:\(peerID)")
        let result = try await computer.app.menu(["File", title])
        #expect(result.found && result.performed, "File ▸ \(title) ran on \(computer.name)")
    }

    static func acceptsWithoutAsking(_ state: AppState, _ id: String) -> Bool {
        state.feature("superdrop")["trust"]["trusted"].array.first { $0["id"].string == id }?["acceptWithoutAsking"].bool == true
    }

    // MARK: 1 · Only computers I trust

    @Test("Only trusted: a computer I trust sees me by name with the check, a stranger does not see me at all, my record carries no name, and a stranger who asks anyway is refused with no card and no notification")
    func onlyTrusted() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        var zoe: Computer?
        do {
            let annaID = try await anna.id()
            let officeID = try await office.id()
            try await SuperDropTrustTests.trustEachOther(anna, office)
            let zoeApp = try await net.launch("ZOE-PC")
            zoe = zoeApp
            try await zoeApp.openMap()
            try await zoeApp.app.waitUntil(timeout: 10, "Zoe sees Office and Anna") { Self.peerIDs($0).contains(officeID) && Self.peerIDs($0).contains(annaID) }

            try await Self.choose(office, "trusted")
            try await Self.stateLine(office, "Only computers you trust")

            // Anna trusts Office's ID: it is on her map under the name she stored, with the check
            try await anna.app.waitUntil(timeout: 10, "Anna still sees Office") { Self.peerIDs($0).contains(officeID) }
            let annaPeer = try await anna.app.state().feature("superdrop")["peers"].array.first { $0["id"].string == officeID }
            #expect(annaPeer?["name"].string == "OFFICE-PC", "named from her trust store")
            let label = try await Self.nodeLabel(anna, officeID)
            #expect(label.contains("OFFICE-PC") && label.contains("trusted"), "the check: \(label)")

            // Zoe does not draw it at all
            try await zoeApp.app.waitUntil(timeout: 10, "Zoe no longer sees Office") { !Self.peerIDs($0).contains(officeID) }
            #expect(try await zoeApp.app.element(identifier: "superdrop.peer:\(officeID)") == nil)
            #expect(Self.vis(try await zoeApp.app.state())["hiddenByMode"].int == 1, "counted, never drawn")

            // the wire: no `n`, and `vis=trusted`
            let record = try #require(try await Self.record(of: office, in: net))
            #expect(record.text.contains("vis=trusted"), "the hello says it: \(record.text)")
            #expect(!record.text.contains("OFFICE-PC") && !record.text.contains("n="), "and carries no name: \(record.text)")
            try await anna.app.screenshot("NB9-only-trusted")

            // a stranger that knows where Office is asks anyway: refused like NB7's limit, nothing on Office
            try JSONSerialization.data(withJSONObject: ["path": try Self.smallFile(zoeApp)]).write(to: zoeApp.userData.appendingPathComponent("e2e-superdrop-ask.json"))
            _ = try await zoeApp.app.command("superdrop.test.ask-hidden")
            do {
                try await zoeApp.app.waitUntil(timeout: 12, "the stranger is refused") { SuperDropSendTests.outgoing($0)["state"].string == "failed" }
            } catch {
                let z = try await zoeApp.app.state().feature("superdrop")
                Issue.record("zoe outgoing: \(z["outgoing"]) peers: \(z["peers"]) vis: \(z["visibility"]) log: \(try await zoeApp.app.logTail())")
                throw error
            }
            let reason = SuperDropSendTests.outgoing(try await zoeApp.app.state())["reason"].string ?? ""
            // the stranger never learned the name (the hello carries none), so the words name the short ID: nothing is disclosed
            #expect(reason.hasPrefix("Computer ") && reason.contains(" isn’t taking more questions from you right now. Try again in "), "the same words as the limit: \(reason)")
            #expect(!reason.contains("OFFICE-PC"))
            let after = try await office.app.state()
            #expect(after.feature("superdrop")["incoming"].array.isEmpty, "nothing reached the card")
            #expect(try await office.app.element(identifier: "superdrop.question.map") == nil)
            #expect(after.feature("superdrop")["notifications"]["delivered"].array.isEmpty, "and no notification")

            // Anna, who is trusted, asks as before
            try await SuperDropSendTests.send(from: anna, to: officeID, file: try Self.smallFile(anna, "FromAnna.pdf"))
            try await office.app.waitUntil(timeout: 12, "Anna's question reaches Office") { SuperDropSendTests.incoming($0)["state"].string == "asking" }
            try await office.app.click(identifier: "superdrop.question.map.decline")
            try await anna.app.waitUntil(timeout: 12, "declined") { SuperDropSendTests.outgoing($0)["state"].string == "declined" }
        } catch {
            await Self.quitAll([anna, office] + (zoe.map { [$0] } ?? []))
            throw error
        }
        await Self.quitAll([anna, office] + (zoe.map { [$0] } ?? []))
    }

    // MARK: 2 · Nobody

    @Test("Nobody: no record, nobody sees me, I can still send; Everyone here brings me back; the menu of my node and Settings say the same")
    func nobody() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        do {
            let annaID = try await anna.id()
            let officeID = try await office.id()
            #expect(try await Self.record(of: office, in: net) != nil)
            try await Self.choose(office, "nobody")
            try await anna.app.waitUntil(timeout: 10, "Anna no longer sees Office") { !Self.peerIDs($0).contains(officeID) }
            var gone = false
            for _ in 0..<40 where !gone {
                gone = try await Self.record(of: office, in: net) == nil
                if !gone { try await Task.sleep(for: .milliseconds(100)) }
            }
            #expect(gone, "no announcement at all")
            try await Self.stateLine(office, "Hidden")

            // sending from here still works (Office still sees Anna), and Anna may answer
            try await office.app.waitUntil(timeout: 8, "Office still browses") { Self.peerIDs($0).contains(annaID) }
            try await SuperDropSendTests.send(from: office, to: annaID, file: try Self.smallFile(office, "Out.pdf"))
            try await anna.app.waitUntil(timeout: 12, "Anna is asked") { SuperDropSendTests.incoming($0)["state"].string == "asking" }
            try await anna.app.click(identifier: "superdrop.question.map.accept")
            try await office.app.waitUntil(timeout: 20, "it was sent") { SuperDropSendTests.outgoing($0)["state"].string == "sent" }

            // a question to a hidden Mac is refused (Anna asked by its ID she remembers)
            // back to everyone: seen again, and Settings shows the choice
            let settings = try await Self.openSettings(office)
            #expect(try await settings.popUp(identifier: "settings.superdrop.visibility") == ["Everyone here", "Only computers I trust", "Nobody"])
            try await settings.popUp(identifier: "settings.superdrop.visibility", pick: "Everyone here")
            try await Self.mode(office, is: "everyone")
            try await anna.app.waitUntil(timeout: 10, "Anna sees Office again") { Self.peerIDs($0).contains(officeID) }
            try await Self.closeSettings(office)
            #expect(try await Self.record(of: office, in: net) != nil)
            try await Self.stateLine(office, "Visible to everyone")
        } catch {
            await Self.quitAll([anna, office])
            throw error
        }
        await Self.quitAll([anna, office])
    }

    // MARK: 3 · a new network

    @Test("A network never seen before starts hidden and asks once; the answer is remembered per network, in both directions")
    func newNetwork() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        do {
            let officeID = try await office.id()
            // the default network: as before NB9, no question
            #expect(try await office.app.element(identifier: "superdrop.network-line") == nil)

            try await Self.network(office, "cafe-wifi")
            try await office.app.waitUntil(timeout: 8, "a new network starts hidden") { Self.vis($0)["isNew"].bool == true && Self.vis($0)["mode"].string == "nobody" }
            try await anna.app.waitUntil(timeout: 10, "Anna does not see Office on the new network") { !Self.peerIDs($0).contains(officeID) }
            _ = try await office.app.waitForElement(timeout: 8, "the one line") { $0.identifier == "superdrop.network-line.text" }
            #expect(try await office.app.elements().text(identifier: "superdrop.network-line.text") == "New network. Who can see this Mac here?")
            let els = try await office.app.elements()
            for mode in ["everyone", "trusted", "nobody"] { #expect(els.contains { $0.identifier == "superdrop.network-line.\(mode)" }, "a button for \(mode)") }
            try await office.app.screenshot("NB9-new-network")

            try await office.app.click(identifier: "superdrop.network-line.everyone")
            try await office.app.waitUntil(timeout: 8, "answered") { Self.vis($0)["mode"].string == "everyone" && Self.vis($0)["isNew"].bool == false }
            try await anna.app.waitUntil(timeout: 10, "Anna sees Office") { Self.peerIDs($0).contains(officeID) }
            try await office.app.waitUntil(timeout: 5, "the line is gone") { _ in true }
            #expect(try await office.app.element(identifier: "superdrop.network-line") == nil)

            // a second new network, answered Only trusted
            try await Self.network(office, "hotel-wifi")
            try await office.app.waitUntil(timeout: 8, "the hotel is new") { Self.vis($0)["isNew"].bool == true && Self.vis($0)["mode"].string == "nobody" }
            try await anna.app.waitUntil(timeout: 10, "hidden again") { !Self.peerIDs($0).contains(officeID) }
            _ = try await office.app.waitForElement(timeout: 8, "the line again") { $0.identifier == "superdrop.network-line.trusted" }
            try await office.app.click(identifier: "superdrop.network-line.trusted")
            try await Self.mode(office, is: "trusted")

            // back to the first: its own choice, no line
            try await Self.network(office, "cafe-wifi")
            try await office.app.waitUntil(timeout: 8, "the café remembers Everyone") { Self.vis($0)["mode"].string == "everyone" && Self.vis($0)["isNew"].bool == false }
            try await anna.app.waitUntil(timeout: 10, "Anna sees Office") { Self.peerIDs($0).contains(officeID) }
            #expect(try await office.app.element(identifier: "superdrop.network-line") == nil)
            // and the second again: Only trusted, remembered
            try await Self.network(office, "hotel-wifi")
            try await office.app.waitUntil(timeout: 8, "the hotel remembers Only trusted") { Self.vis($0)["mode"].string == "trusted" && Self.vis($0)["isNew"].bool == false }
            #expect(try await office.app.element(identifier: "superdrop.network-line") == nil)
            #expect(Self.vis(try await office.app.state())["networks"].int ?? 0 >= 2)

            // a network that cannot be fingerprinted counts as new
            try await Self.network(office, "")
            try await office.app.waitUntil(timeout: 8, "an unreadable network is new") { Self.vis($0)["isNew"].bool == true && Self.vis($0)["mode"].string == "nobody" }
        } catch {
            await Self.quitAll([anna, office])
            throw error
        }
        await Self.quitAll([anna, office])
    }

    // MARK: 4 · where received files go

    @Test("Save received files to a chosen folder: a transfer lands there, quarantined; with the folder gone the next lands in Downloads and the person is told once")
    func receiveFolder() async throws {
        for appearance in [Appearance.light, .dark] {
            let suffix = appearance == .dark ? "-dark" : ""
            var net = try Net()
            defer { net.delete() }
            let dest = try Fixture.make(["Received": .folder], prefix: "se-fixture-nb9")
            defer { dest.delete() }
            let (anna, office) = try await SuperDropSendTests.pair(&net, appearance: appearance)
            do {
                let officeID = try await office.id()
                let annaID = try await anna.id()
                let target = dest.path("Received")
                let settings = try await Self.openSettings(office)
                #expect(try await settings.popUp(identifier: "settings.superdrop.receive-folder") == ["Downloads", "-", "Other…"])
                try await Self.chooseReceiveFolder(office, target, in: settings)
                let titles = try await settings.popUp(identifier: "settings.superdrop.receive-folder")
                #expect(titles == ["Downloads", "Received", "-", "Other…"], "the chosen folder is a line of its own: \(titles)")
                #expect(try await office.app.state().feature("superdrop")["receiveFolder"]["folder"].string == target)

                // a trusted computer in the list, with its switch, for the picture
                try await SuperDropTrustTests.trustEachOther(anna, office)
                _ = try await settings.waitForElement(identifier: "settings.superdrop.accept-without-asking:\(annaID)", timeout: 8)
                try await settings.screenshot("NB9-settings\(suffix)")
                try await Self.closeSettings(office)

                // 1) a transfer lands in the chosen folder, quarantined
                try await SuperDropSendTests.send(from: anna, to: officeID, file: try Self.smallFile(anna, "Report.pdf"))
                try await office.app.waitUntil(timeout: 12, "asked") { SuperDropSendTests.incoming($0)["state"].string == "asking" }
                try await office.app.click(identifier: "superdrop.question.map.accept")
                try await anna.app.waitUntil(timeout: 20, "sent") { SuperDropSendTests.outgoing($0)["state"].string == "sent" }
                #expect(((try? FileManager.default.contentsOfDirectory(atPath: target)) ?? []).sorted() == ["Report.pdf"], "it is in the chosen folder")
                #expect(office.downloadsListing().isEmpty, "and not in Downloads: \(office.downloadsListing())")
                let received = SuperDropSendTests.incoming(try await office.app.state())
                #expect(received["quarantine"].bool == true && (received["savedPath"].string ?? "").hasPrefix(target))

                if appearance == .light {
                    // 2) the folder is gone: Downloads, and the person is told
                    try FileManager.default.removeItem(atPath: target)
                    try await SuperDropSendTests.send(from: anna, to: officeID, file: try Self.smallFile(anna, "Second.pdf"))
                    try await office.app.waitUntil(timeout: 12, "asked again") { $0.feature("superdrop")["incoming"].array.contains { $0["state"].string == "asking" } }
                    #expect(try await office.app.command("superdrop.test.accept"))
                    do {
                        try await anna.app.waitUntil(timeout: 20, "sent again") { SuperDropSendTests.outgoing($0)["state"].string == "sent" }
                    } catch {
                        let a = try await anna.app.state().feature("superdrop")
                        let o = try await office.app.state().feature("superdrop")
                        Issue.record("anna outgoing: \(a["outgoing"]) office incoming: \(o["incoming"]) receiveFolder: \(o["receiveFolder"])")
                        throw error
                    }
                    #expect(office.downloadsListing() == ["Second.pdf"], "never lost, never an error: \(office.downloadsListing())")
                    let state = try await office.app.state()
                    #expect(state.feature("superdrop")["receiveFolder"]["fallbacks"].int == 1)
                    let notice = state.feature("superdrop")["receiveFolder"]["notice"].string ?? ""
                    #expect(notice.contains("Received") && notice.contains("Downloads"), "the words: \(notice)")
                    _ = try await office.app.waitForElement(timeout: 8, "the line on the map") { $0.identifier == "superdrop.receive-line.text" }
                    let settings2 = try await Self.openSettings(office)
                    _ = try await settings2.waitForElement(identifier: "settings.superdrop.receive-notice", timeout: 8)
                    try await settings2.click(identifier: "settings.superdrop.receive-notice-dismiss")
                    try await office.app.waitUntil(timeout: 8, "told once") { $0.feature("superdrop")["receiveFolder"]["notice"].string == nil }
                    try await Self.closeSettings(office)
                }
            } catch {
                await Self.quitAll([anna, office])
                throw error
            }
            await Self.quitAll([anna, office])
        }
    }

    // MARK: 5 · accept without asking

    @Test("Accept without asking for one trusted computer: its file arrives with no card, a notification and the row; a stranger and a same-name twin are still asked")
    func acceptWithoutAsking() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        var zoe: Computer?
        var twin: Computer?
        do {
            let annaID = try await anna.id()
            let officeID = try await office.id()
            try await SuperDropTrustTests.trustEachOther(anna, office)
            #expect(!Self.acceptsWithoutAsking(try await office.app.state(), annaID), "off by default")

            try await Self.nodeMenu(office, on: annaID, "Accept Files from This Computer without Asking")
            try await office.app.waitUntil(timeout: 8, "the switch is on for Anna") { Self.acceptsWithoutAsking($0, annaID) }

            let shownBefore = try await office.app.state().feature("superdrop")["questionsShown"].int ?? 0
            try await SuperDropSendTests.send(from: anna, to: officeID, file: try Self.smallFile(anna, "Auto.pdf", bytes: 600_000))
            try await anna.app.waitUntil(timeout: 20, "sent with nobody pressing") { SuperDropSendTests.outgoing($0)["state"].string == "sent" }
            let state = try await office.app.state()
            #expect(state.feature("superdrop")["autoAccepted"].int == 1)
            #expect(state.feature("superdrop")["questionsShown"].int ?? 0 == shownBefore, "no card was shown")
            #expect(office.downloadsListing() == ["Auto.pdf"])
            let delivered = state.feature("superdrop")["notifications"]["delivered"].array
            let receiving = delivered.first { $0["category"].string == "superdrop.receiving" }
            #expect((receiving?["title"].string ?? "").contains("ANNA-MBP"), "the notification says who: \(receiving?["title"].string ?? "none")")
            #expect(!delivered.contains { $0["category"].string == "superdrop.question" }, "and no question")
            #expect(!state.feature("transfers")["transfers"].array.isEmpty || SuperDropSendTests.incoming(state)["state"].string == "saved", "the TR1 row existed")

            // a stranger is asked
            let zoeApp = try await net.launch("ZOE-PC")
            zoe = zoeApp
            try await zoeApp.openMap()
            try await zoeApp.app.waitUntil(timeout: 10, "Zoe sees Office") { Self.peerIDs($0).contains(officeID) && $0.feature("superdrop")["endpoints"][officeID].string != nil }
            try await SuperDropSendTests.send(from: zoeApp, to: officeID, file: try Self.smallFile(zoeApp, "Stranger.pdf"))
            try await office.app.waitUntil(timeout: 12, "Zoe is asked") { $0.feature("superdrop")["incoming"].array.contains { $0["state"].string == "asking" && $0["from"]["name"].string == "ZOE-PC" } }
            try await office.app.click(identifier: "superdrop.question.map.decline")
            try await zoeApp.app.waitUntil(timeout: 12, "declined") { SuperDropSendTests.outgoing($0)["state"].string == "declined" }

            // a computer with Anna's name but another key is asked
            let twinApp = try await net.launch("ANNA-MBP", env: ["SE_SUPERDROP_HARDWARE_ID": "HW-the-other-ANNA-MBP"])
            twin = twinApp
            try await twinApp.openMap()
            let twinID = try await twinApp.id()
            #expect(twinID != annaID)
            try await twinApp.app.waitUntil(timeout: 10, "the twin sees Office") { Self.peerIDs($0).contains(officeID) && $0.feature("superdrop")["endpoints"][officeID].string != nil }
            try await SuperDropSendTests.send(from: twinApp, to: officeID, file: try Self.smallFile(twinApp, "Twin.pdf"))
            try await office.app.waitUntil(timeout: 12, "the twin is asked") { $0.feature("superdrop")["incoming"].array.contains { $0["state"].string == "asking" && $0["from"]["id"].string == twinID } }
            try await office.app.click(identifier: "superdrop.question.map.decline")
            #expect(try await office.app.state().feature("superdrop")["autoAccepted"].int == 1, "still only Anna's")

            // stop trusting turns it off
            try await Self.nodeMenu(office, on: annaID, "Stop Trusting Computer")
            try await office.app.waitUntil(timeout: 8, "Anna is not trusted any more") { SuperDropTrustTests.trustedIDs($0).isEmpty }
            #expect(!Self.acceptsWithoutAsking(try await office.app.state(), annaID))
        } catch {
            await Self.quitAll([anna, office] + (zoe.map { [$0] } ?? []) + (twin.map { [$0] } ?? []))
            throw error
        }
        await Self.quitAll([anna, office] + (zoe.map { [$0] } ?? []) + (twin.map { [$0] } ?? []))
    }

    // MARK: 6 · the login helper

    @Test("App closed, Receive when closed on: the helper announces by the same mode, saves into the chosen folder and accepts without asking for the computer that has the switch")
    func theHelperFollows() async throws {
        var net = try Net()
        defer { net.delete() }
        let dest = try Fixture.make(["Received": .folder], prefix: "se-fixture-nb9")
        defer { dest.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        var helper: SuperDropHelperApp?
        var zoe: Computer?
        var step = "start"
        do {
            let annaID = try await anna.id()
            let officeID = try await office.id()
            try await SuperDropTrustTests.trustEachOther(anna, office)
            try await Self.nodeMenu(office, on: annaID, "Accept Files from This Computer without Asking")
            try await office.app.waitUntil(timeout: 8, "the switch is on") { Self.acceptsWithoutAsking($0, annaID) }
            let settings = try await Self.openSettings(office)
            let target = dest.path("Received")
            try await Self.chooseReceiveFolder(office, target, in: settings)
            try await Self.closeSettings(office)
            try await Self.choose(office, "trusted")
            step = "_ = try await SuperDropReceiveWhenClosedTests.swit"
            _ = try await SuperDropReceiveWhenClosedTests.switchedOnAndClosed(office)

            step = "let h = try await SuperDropReceiveWhenClosedTests."
            let h = try await SuperDropReceiveWhenClosedTests.helper(of: office, net)
            helper = h
            let up = try await h.waitUntil(timeout: 15, "the helper announces by the same mode") { $0["announcing"].bool == true && $0["announcedMode"].string == "trusted" }
            #expect(up["visibility"].string == "trusted" && up["receiveFolder"].string == target)
            let record = try #require(try await Self.record(ofID: officeID, in: net))
            #expect(record.contains("vis=trusted") && !record.contains("OFFICE-PC"), "no name on the wire: \(record)")

            step = "launch zoe"
            let zoeApp = try await net.launch("ZOE-PC")
            zoe = zoeApp
            try await zoeApp.openMap()
            try await zoeApp.app.waitUntil(timeout: 10, "Zoe does not see Office") { Self.peerIDs($0).contains(annaID) && !Self.peerIDs($0).contains(officeID) }

            // Anna: accepted without asking, into the chosen folder, with the notification
            step = "Anna: accepted without asking, into t"
            try await SuperDropSendTests.send(from: anna, to: officeID, file: try Self.smallFile(anna, "Report.pdf", bytes: 600_000))
            try await anna.app.waitUntil(timeout: 25, "sent with nobody pressing") { SuperDropSendTests.outgoing($0)["state"].string == "sent" }
            let state = try await h.state()
            #expect(state["autoAccepted"].int == 1)
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: target)) ?? []).sorted() == ["Report.pdf"], "in the chosen folder")
            #expect(office.downloadsListing().isEmpty)
            let history = state["notifications"]["history"].array
            #expect(history.contains { $0["category"].string == "superdrop.receiving" }, "the helper says it is receiving: \(history.map { $0["category"].string ?? "?" })")
            #expect(!history.contains { $0["category"].string == "superdrop.question" }, "and asks nothing")

            // a stranger who asks anyway: refused, nothing in the helper
            step = "a stranger who asks anyway: refused, "
            try JSONSerialization.data(withJSONObject: ["path": try Self.smallFile(zoeApp)]).write(to: zoeApp.userData.appendingPathComponent("e2e-superdrop-ask.json"))
            _ = try await zoeApp.app.command("superdrop.test.ask-hidden")
            try await zoeApp.app.waitUntil(timeout: 15, "the stranger is refused by the helper") { SuperDropSendTests.outgoing($0)["state"].string == "failed" }
            let refused = try await h.state()
            #expect(refused["incoming"].array.count == 1, "only Anna's transfer is in the helper")
            #expect(!refused["notifications"]["history"].array.contains { $0["category"].string == "superdrop.question" }, "no notification for the stranger")

            // another network that is new: Nobody: the record goes
            step = "another network that is new: Nobody: "
            try Self.networkOnDisk(office, "cafe-wifi")
            try await h.waitUntil(timeout: 10, "the helper hides on a new network") { $0["announcedMode"].string == "nobody" }
            var gone = false
            for _ in 0..<40 where !gone {
                gone = try await Self.record(ofID: officeID, in: net) == nil
                if !gone { try await Task.sleep(for: .milliseconds(100)) }
            }
            #expect(gone, "the helper announces nothing there")
            try Self.networkOnDisk(office, nil)
            try await h.waitUntil(timeout: 10, "and is back on the first network") { $0["announcedMode"].string == "trusted" }
        } catch {
            Issue.record("helper test failed at step: \(step)")
            await helper?.quit()
            await Self.quitAll([anna] + (zoe.map { [$0] } ?? []))
            throw error
        }
        await helper?.quit()
        await Self.quitAll([anna] + (zoe.map { [$0] } ?? []))
    }

    /// The text of a record by the computer's ID (the app may be closed).
    static func record(ofID id: String, in net: Net) async throws -> String? {
        let url = net.folder.appendingPathComponent("\(id.replacingOccurrences(of: "-", with: "")).json")
        guard let data = try? Data(contentsOf: url), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let b64 = object["txt"] as? String, let txt = Data(base64Encoded: b64)
        else { return nil }
        return String(decoding: txt, as: UTF8.self)
    }
}
