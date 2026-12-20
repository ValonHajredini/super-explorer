import E2EKit
import Foundation
import Testing

/// NB12 — Super Drop: "Why can't I see the other computer?" (rule book §19). Real apps find each other through NB1's directory transport; the
/// checklist's system facts (Local Network, firewall, VPN, no network) are the file `<user data>/e2e-superdrop-facts.json` because a test must not
/// change the owner's real settings and cannot make macOS refuse a permission. Two computers that are on different "networks" (two directory
/// folders) cannot find each other, which is what a guest network does; a typed address then reaches one from the other over a real TLS line.
///
/// Hand checks (cannot be made here): the real Local Network refusal, a real firewall, a real VPN, a real guest network, two real Macs reached
/// by address, a Windows PC, and the look with glass (the VM's pictures are flat).
@Suite("NB12 · Super Drop: why can't I see the other computer", .serialized)
struct SuperDropWhyNotTests {
    typealias Net = SuperDropSendTests.Net
    typealias Computer = SuperDropSendTests.Computer

    // MARK: helpers

    static func sd(_ state: AppState) -> JSONValue { state.feature("superdrop") }
    static func why(_ state: AppState) -> JSONValue { sd(state)["why"] }
    static func check(_ state: AppState, _ id: String) -> JSONValue { why(state)["checks"].array.first { $0["id"].string == id } ?? .null }
    static func peer(_ state: AppState, _ id: String) -> JSONValue { sd(state)["peers"].array.first { $0["id"].string == id } ?? .null }
    static func connect(_ state: AppState) -> JSONValue { sd(state)["connect"] }

    static func facts(_ computer: Computer, _ facts: [String: String]) throws {
        let url = computer.userData.appendingPathComponent("e2e-superdrop-facts.json")
        try JSONSerialization.data(withJSONObject: facts).write(to: url)
    }

    /// Open the checklist from the link under the map and wait for its first answer.
    static func openPanel(_ computer: Computer) async throws {
        try await computer.app.click(identifier: "superdrop.why")
        try await computer.app.waitUntil(timeout: 8, "the checklist is open") { why($0)["open"].bool == true && why($0)["checks"].array.count == 8 }
    }

    static func sentence(_ computer: Computer, _ id: String) async throws -> String {
        try await computer.app.elements().text(identifier: "superdrop.why.sentence:\(id)") ?? ""
    }

    /// A lone computer on its own network: the map is open and it is running.
    static func alone(_ name: String, appearance: Appearance = .light, env: [String: String] = [:]) async throws -> (Net, Computer) {
        var net = try Net()
        let computer = try await net.launch(name, appearance: appearance, env: env)
        try await computer.openMap()
        return (net, computer)
    }

    // MARK: 1 · a refused Local Network, the firewall, a VPN, no network

    @Test("The checklist says what is wrong in the fixed order, with one fix button; the settings it opens are fixed addresses")
    func theChecklist() async throws {
        let (net, anna) = try await Self.alone("ANNA-MBP")
        defer { net.delete() }
        do {
            // nothing wrong: all ticked but "found" (still looking)
            try await Self.openPanel(anna)
            let s0 = try await anna.app.state()
            #expect(Self.why(s0)["checks"].array.compactMap { $0["id"].string } == ["running", "localNetwork", "firewall", "network", "vpn", "visibility", "found", "versions"], "the fixed order")
            #expect(Self.check(s0, "running")["status"].string == "ok")
            let names = ["running": "Super Drop is running", "localNetwork": "Local Network access", "firewall": "The firewall", "network": "A network", "vpn": "A VPN", "visibility": "Who can see this Mac", "found": "Computers on this network", "versions": "Versions"]
            let els0 = try await anna.app.elements()
            for (id, name) in names { #expect(els0.first { $0.identifier == "superdrop.why.name:\(id)" }?.text == name || els0.first { $0.identifier == "superdrop.why.name:\(id)" }?.label == name, "the row of \(id) names its check") }
            #expect(Self.check(s0, "visibility")["status"].string == "ok")
            #expect(Self.check(s0, "found")["status"].string == "unknown", "still looking: \(Self.check(s0, "found"))")
            #expect(Self.why(s0)["firewallReads"].int == nil || Self.why(s0)["firewallReads"].int ?? 0 >= 0)

            // 1 · Local Network refused
            try Self.facts(anna, ["localNetwork": "denied", "firewall": "off", "vpn": "off"])
            try await anna.app.click(identifier: "superdrop.why.again")
            try await anna.app.waitUntil(timeout: 8, "Local Network is the problem") { Self.check($0, "localNetwork")["status"].string == "problem" }
            let s1 = try await anna.app.state()
            #expect(Self.check(s1, "localNetwork")["sentence"].string == "macOS doesn’t allow Super Explorer to find computers on your network.")
            #expect(Self.check(s1, "localNetwork")["fix"].string == "openPrivacySettings")
            #expect(Self.check(s1, "found")["sentence"].string == "Not checked yet. Fix “Local Network access” first.", "the look waits for what it depends on, and names it")
            #expect(Self.why(s1)["firstProblem"].string == "localNetwork")
            _ = try await anna.app.waitForElement(timeout: 5, "the fix button") { $0.identifier == "superdrop.why.fix:localNetwork" }
            try await anna.app.click(identifier: "superdrop.why.fix:localNetwork")
            try await anna.app.waitUntil(timeout: 5, "the privacy settings were asked for") {
                Self.why($0)["settingsOpened"].array.compactMap(\.string).contains("x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")
            }
            let h1 = try await Self.sentence(anna, "localNetwork")
            #expect(h1 == "macOS doesn’t allow Super Explorer to find computers on your network.", "the sentence is on screen")

            // 2 · the firewall: blocks, then "can't tell"
            try Self.facts(anna, ["localNetwork": "unknown", "firewall": "blocked", "vpn": "off"])
            try await anna.app.waitUntil(timeout: 8, "the firewall is the problem") { Self.check($0, "firewall")["status"].string == "problem" }
            let s2 = try await anna.app.state()
            #expect(Self.check(s2, "firewall")["sentence"].string == "The firewall blocks connections to Super Explorer.")
            #expect(Self.check(s2, "firewall")["fix"].string == "openFirewallSettings")
            #expect(Self.check(s2, "localNetwork")["status"].string == "unknown", "an unreadable fact is \"can't tell\", never a problem")
            try await anna.app.click(identifier: "superdrop.why.fix:firewall")
            try await anna.app.waitUntil(timeout: 5, "the firewall settings were asked for") {
                Self.why($0)["settingsOpened"].array.compactMap(\.string).contains("x-apple.systempreferences:com.apple.Network-Settings.extension")
            }
            try Self.facts(anna, ["firewall": "unknown", "vpn": "off"])
            try await anna.app.waitUntil(timeout: 8, "the firewall can't be read") { Self.check($0, "firewall")["status"].string == "unknown" }
            let h2 = try await anna.app.state()
            #expect(Self.check(h2, "firewall")["sentence"].string == "Can’t tell what the firewall does.")
            let h3 = try await anna.app.state()
            #expect(Self.check(h3, "firewall")["fix"].string == "", "no button for what can't be read")

            // 3 · a VPN, and no network
            try Self.facts(anna, ["firewall": "off", "vpn": "on"])
            try await anna.app.waitUntil(timeout: 8, "the VPN is the problem") { Self.check($0, "vpn")["status"].string == "problem" }
            let s3 = try await anna.app.state()
            #expect((Self.check(s3, "vpn")["sentence"].string ?? "").hasPrefix("A VPN is on and may keep this Mac from seeing computers on your network."))
            #expect(Self.check(s3, "vpn")["fix"].string == "", "a VPN has no button")
            try Self.facts(anna, ["firewall": "off", "vpn": "off", "network": "none"])
            try await anna.app.waitUntil(timeout: 8, "no network") { Self.check($0, "network")["status"].string == "problem" }
            let h4 = try await anna.app.state()
            #expect(Self.check(h4, "network")["sentence"].string == "This Mac isn’t on a network.")

            // the real firewall and VPN are never read while the facts are a test's
            let h5 = try await anna.app.state()
            #expect(Self.why(h5)["firewallReads"].int == 0, "no socketfilterfw under a seam")

            // close, and the menu line brings it back
            try await anna.app.click(identifier: "superdrop.why.close")
            try await anna.app.waitUntil(timeout: 5, "the checklist is closed") { Self.why($0)["open"].bool == false }
            let item = try await anna.app.menu(["Go", "Why Can’t I See a Computer?"])
            #expect(item.found && item.performed, "Go ▸ Why Can’t I See a Computer? ran")
            try await anna.app.waitUntil(timeout: 8, "the checklist is open again") { Self.why($0)["open"].bool == true }
        } catch {
            await anna.app.quit()
            throw error
        }
        await anna.app.quit()
    }

    @Test("A lone computer, 15 seconds on: nobody answered; the guest-network sentence offers Connect by Address…, which opens the sheet; my own address is on my block")
    func guestNetwork() async throws {
        let (net, anna) = try await Self.alone("ANNA-MBP")
        defer { net.delete() }
        do {
            try Self.facts(anna, ["localNetwork": "unknown", "firewall": "off", "vpn": "off"])
            try await Self.openPanel(anna)
            let h6 = try await anna.app.state()
            #expect(Self.check(h6, "found")["status"].string == "unknown", "not before the app has looked for a while")
            try await anna.app.waitUntil(timeout: 40, "nobody answered") { Self.check($0, "found")["status"].string == "problem" }
            let s = try await anna.app.state()
            let found = Self.check(s, "found")
            #expect((found["sentence"].string ?? "").hasPrefix("No other computer has answered on this network."))
            #expect((found["sentence"].string ?? "").contains("Guest networks and some office networks keep computers apart"))
            #expect(found["fix"].string == "connectByAddress")

            // my address is on my block, selectable text; no port is shown only when it is the default (a directory transport has a random one)
            let address = try #require(Self.sd(s)["address"].string)
            #expect(address.hasPrefix("127.0.0.1"), "this computer's address: \(address)")
            let els = try await anna.app.elements()
            let shownAddress = els.first { $0.identifier == "superdrop.me.address" }
            #expect(shownAddress != nil && [shownAddress?.text, shownAddress?.label, shownAddress?.value].contains { ($0 ?? "").contains(address) }, "the address on my block: \(String(describing: shownAddress)) vs \(address); mine: \(els.filter { $0.identifier.hasPrefix("superdrop.me") }.map { "\($0.identifier)=\($0.text)" })")

            try await anna.app.click(identifier: "superdrop.why.fix:found")
            let field = try await anna.app.waitForSheetElement(timeout: 8, "the address field") { $0.identifier == "superdrop.connect.field" }
            #expect(field.identifier == "superdrop.connect.field")
            let h7 = try await anna.app.state()
            #expect(Self.connect(h7)["sheetShown"].bool == true)
            try await anna.app.click(identifier: "superdrop.connect.cancel")
            try await anna.app.waitForNoSheet()
        } catch {
            await anna.app.quit()
            throw error
        }
        await anna.app.quit()
    }

    // MARK: 2 · connect by address

    @Test("A computer on another network is reached by its typed address: the line is checked, it is on the map, a file goes through; wrong addresses say so; a hidden computer refuses; it is remembered")
    func connectByAddress() async throws {
        var netA = try Net()
        var netB = try Net()
        defer { netA.delete(); netB.delete() }
        let anna = try await netA.launch("ANNA-MBP")
        let office = try await netB.launch("OFFICE-PC")
        let zoe = try await netB.launch("ZOE-PC")
        var annaApp = anna
        do {
            try await anna.openMap()
            try await office.openMap()
            try await zoe.openMap()
            let officeID = try await office.id()
            let zoeID = try await zoe.id()
            let officeAddress = try #require(try await office.sd()["address"].string, "Office knows its own address")
            let zoeAddress = try #require(try await zoe.sd()["address"].string)
            try await Task.sleep(for: .seconds(2))
            let s0 = try await anna.app.state()
            #expect(Self.peer(s0, officeID).isNull, "Anna cannot see Office: a different network")

            // a wrong address says so
            let wrong = anna.userData.appendingPathComponent("e2e-superdrop-connect.json")
            try JSONSerialization.data(withJSONObject: ["address": "127.0.0.1:1"]).write(to: wrong)
            _ = try await anna.app.command("superdrop.test.connect-to")
            try await anna.app.waitUntil(timeout: 15, "nothing answered") { Self.connect($0)["lastError"].string == "Nothing answered at 127.0.0.1:1." }
            try await anna.app.waitForSheetElement(timeout: 8, "the sheet comes back with the words") { $0.identifier == "superdrop.connect.field" }
            try await anna.app.click(identifier: "superdrop.connect.cancel")
            try await anna.app.waitForNoSheet()
            try JSONSerialization.data(withJSONObject: ["address": "not an address"]).write(to: wrong)
            _ = try await anna.app.command("superdrop.test.connect-to")
            try await anna.app.waitUntil(timeout: 8, "that isn't an address") { Self.connect($0)["lastError"].string == "That isn’t an address." }
            try await anna.app.waitForSheetElement(timeout: 8, "the sheet again") { $0.identifier == "superdrop.connect.field" }
            try await anna.app.click(identifier: "superdrop.connect.cancel")
            try await anna.app.waitForNoSheet()

            // a computer that hides itself refuses, and is not added
            _ = try await zoe.app.command("superdrop.visibility.nobody")
            try await zoe.app.waitUntil(timeout: 8, "Zoe is hidden") { Self.sd($0)["visibility"]["mode"].string == "nobody" }
            try JSONSerialization.data(withJSONObject: ["address": zoeAddress]).write(to: wrong)
            _ = try await anna.app.command("superdrop.test.connect-to")
            try await anna.app.waitUntil(timeout: 15, "Zoe did not take the connection") {
                (Self.connect($0)["lastError"].string ?? "").hasPrefix("The computer at") && (Self.connect($0)["lastError"].string ?? "").contains("didn’t take the connection")
            }
            let h8 = try await anna.app.state()
            #expect(Self.peer(h8, zoeID).isNull, "a hidden computer is not added by a typed address")
            let h9 = try await zoe.app.state()
            #expect(Self.sd(h9)["incoming"].array.isEmpty, "Zoe was asked nothing and showed no card")
            try await anna.app.waitForSheetElement(timeout: 8, "the sheet again") { $0.identifier == "superdrop.connect.field" }
            try await anna.app.click(identifier: "superdrop.connect.cancel")
            try await anna.app.waitForNoSheet()

            // the real path: File ▸ Connect to Computer by Address…, type, Connect
            let item = try await anna.app.menu(["File", "Connect to Computer by Address…"])
            #expect(item.found && item.performed)
            let field = try await anna.app.waitForSheetElement(timeout: 8, "the address field") { $0.identifier == "superdrop.connect.field" }
            try await anna.app.click(identifier: field.identifier)
            try await anna.app.sheetType(officeAddress)
            _ = try await anna.app.sheetScreenshot("NB12-connect-by-address")
            try await anna.app.click(identifier: "superdrop.connect.confirm")
            try await anna.app.waitUntil(timeout: 20, "Office is on Anna's map") { !Self.peer($0, officeID).isNull }
            try await anna.app.waitForNoSheet()
            let s1 = try await anna.app.state()
            #expect(Self.sd(s1)["addedByAddress"].array.compactMap(\.string) == [officeID], "Added by address: \(Self.sd(s1)["addedByAddress"])")
            let label = try await anna.app.elements().first { $0.identifier == "superdrop.peer:\(officeID)" }?.label ?? ""
            #expect(label.contains("added by address"), "the node says so: \(label)")
            #expect(Self.sd(s1)["typed"].array.contains { $0["id"].string == officeID && $0["address"].string == officeAddress }, "remembered by ID with its address")
            #expect(Self.peer(s1, officeID)["actions"].array.compactMap(\.string).contains("Send Files…"))

            // a file goes through, the same way as on a shared network
            let made = try SuperDropSendTests.makeFile(in: anna.home.path("Documents"), name: "Typed.pdf", bytes: 300_000)
            try await SuperDropSendTests.send(from: anna, to: officeID, file: made.path)
            try await office.app.waitUntil(timeout: 15, "Office is asked") { $0.feature("superdrop")["incoming"].array.contains { $0["state"].string == "asking" } }
            _ = try await office.app.command("superdrop.test.accept")
            try await anna.app.waitUntil(timeout: 20, "Anna sees Sent") { SuperDropSendTests.outgoing($0)["state"].string == "sent" }
            try await office.app.waitUntil(timeout: 20, "the file is saved") { SuperDropSendTests.incoming($0)["state"].string == "saved" }
            #expect(SuperDropSendTests.sha256(ofFileAt: office.home.path("Downloads/Typed.pdf")) == made.sha)

            // quit and come back: remembered, quietly tried again, back on the map
            await anna.app.quit()
            try? FileManager.default.removeItem(at: anna.userData.appendingPathComponent("settings/session.json"))
            let relaunched = try await SuperDropReceiveWhenClosedTests.relaunch(anna, netA)
            annaApp = Computer(name: anna.name, app: relaunched, home: anna.home, userData: anna.userData)
            try await annaApp.openMap()
            try await annaApp.app.waitUntil(timeout: 25, "Office is back on the map, by the remembered address") { !Self.peer($0, officeID).isNull }
            let h10 = try await annaApp.app.state()
            #expect(Self.sd(h10)["connect"]["log"].array.contains { $0["quiet"].string == "yes" && $0["outcome"].string == "added" }, "a quiet retry did it")

            // Forget Address takes it away again
            try await SuperDropArrangeTests.runAction(annaApp, officeID, "Forget Address")
            try await annaApp.app.waitUntil(timeout: 8, "forgotten") { Self.sd($0)["typed"].array.isEmpty && Self.peer($0, officeID).isNull }
        } catch {
            await annaApp.app.quit()
            await office.app.quit()
            await zoe.app.quit()
            throw error
        }
        await annaApp.app.quit()
        await office.app.quit()
        await zoe.app.quit()
    }

    // MARK: 2b · a remembered address is tried quietly, and only where it was added and only when this Mac shows itself (§19.4)

    @Test("A remembered address is not tried while this Mac is Nobody here, nor on another network; a certificate of another computer closes at once and adds nothing")
    func quietRetriesKeepTheirRules() async throws {
        var netA = try Net()
        var netB = try Net()
        defer { netA.delete(); netB.delete() }
        let anna = try await netA.launch("ANNA-MBP")
        let office = try await netB.launch("OFFICE-PC")
        var annaApp = anna
        func relaunch(_ env: [String: String] = [:]) async throws {
            await annaApp.app.quit()
            try? FileManager.default.removeItem(at: anna.userData.appendingPathComponent("settings/session.json"))
            let again = try await SuperDropReceiveWhenClosedTests.relaunch(anna, netA, env: env)
            annaApp = Computer(name: anna.name, app: again, home: anna.home, userData: anna.userData)
            try await annaApp.openMap()
        }
        do {
            try await anna.openMap()
            try await office.openMap()
            let officeID = try await office.id()
            let officeAddress = try #require(try await office.sd()["address"].string)
            let wrong = anna.userData.appendingPathComponent("e2e-superdrop-connect.json")
            try JSONSerialization.data(withJSONObject: ["address": officeAddress]).write(to: wrong)
            _ = try await anna.app.command("superdrop.test.connect-to")
            try await anna.app.waitUntil(timeout: 20, "Office is on the map by its address") { !Self.peer($0, officeID).isNull }
            try await anna.app.waitForNoSheet()
            let s0 = try await anna.app.state()
            #expect(Self.sd(s0)["typed"].array.first?["networks"].int == 1, "the entry remembers the network it answered on")

            // 1 · Nobody here: the remembered address is not touched, not even a handshake reaches the other computer
            _ = try await anna.app.command("superdrop.visibility.nobody")
            try await anna.app.waitUntil(timeout: 8, "Anna is Nobody here") { Self.sd($0)["visibility"]["mode"].string == "nobody" }
            try await relaunch()
            try await annaApp.app.waitUntil(timeout: 20, "the quiet retry was considered and refused") { (Self.connect($0)["retriesSkipped"].int ?? 0) >= 1 }
            let h1 = try await annaApp.app.state()
            #expect(Self.connect(h1)["retries"].int == 0, "no retry while Nobody")
            #expect(Self.peer(h1, officeID)["offline"].bool != false, "Office is not on the map as a computer that is there (grey or absent): \(Self.peer(h1, officeID))")

            // 2 · Everyone again: now it is tried, and Office is back
            _ = try await annaApp.app.command("superdrop.visibility.everyone")
            try await annaApp.app.waitUntil(timeout: 25, "Office is back by the remembered address") { !Self.peer($0, officeID).isNull }
            let h2 = try await annaApp.app.state()
            #expect((Self.connect(h2)["retries"].int ?? 0) >= 1)

            // 3 · another network (a café where this Mac shows itself): the address was added at home, so it is not tried
            try await relaunch(["SE_SUPERDROP_NETWORK_ID": "cafe"])
            // answer the café's question once it is asked, as a person does (a choice made before the network is read would be the old network's)
            try await annaApp.app.waitUntil(timeout: 20, "the café is a new network") { Self.sd($0)["visibility"]["isNew"].bool == true }
            _ = try await annaApp.app.command("superdrop.visibility.everyone")
            try await annaApp.app.waitUntil(timeout: 8, "Anna shows herself in the café") { Self.sd($0)["visibility"]["mode"].string == "everyone" }
            try await relaunch(["SE_SUPERDROP_NETWORK_ID": "cafe"])
            try await annaApp.app.waitUntil(timeout: 20, "considered and refused in the café") { (Self.connect($0)["retriesSkipped"].int ?? 0) >= 1 }
            let h3 = try await annaApp.app.state()
            #expect(Self.connect(h3)["retries"].int == 0 && Self.peer(h3, officeID)["offline"].bool != false, "not tried on another network")

            // 4 · the address now answers with a certificate of ANOTHER computer: closed at once, nothing is added, the entry stays as it was
            await annaApp.app.quit()  // (so the file is not written while it is changed; `relaunch` quits a second time, which is harmless)
            let store = anna.userData.appendingPathComponent("settings/superdrop-typed.json")
            let text = try String(contentsOf: store, encoding: .utf8)
            #expect(text.contains(officeID))
            let impostor = (officeID.first == "A" ? "B" : "A") + officeID.dropFirst()  // another computer's ID, in the same shape
            try text.replacingOccurrences(of: officeID, with: impostor).write(to: store, atomically: true, encoding: .utf8)
            try await relaunch()
            try await annaApp.app.waitUntil(timeout: 25, "the retry ran and said wrong computer") { Self.connect($0)["log"].array.contains { $0["outcome"].string == "wrong-computer" } }
            let h4 = try await annaApp.app.state()
            #expect(Self.peer(h4, officeID).isNull, "the computer that really answered was not added")
            #expect(Self.sd(h4)["typed"].array.allSatisfy { $0["live"].bool == false }, "the remembered one did not come alive")
            #expect(Self.peer(h4, impostor).isNull || Self.peer(h4, impostor)["offline"].bool == true, "it stays grey")
            #expect(Self.sd(h4)["typed"].array.count == 1 && Self.sd(h4)["typed"].array.first?["id"].string == impostor, "the entry is as it was")
            let officeIncoming = Self.sd(try await office.app.state())["incoming"].array
            #expect(Self.sd(h4)["outgoing"].array.isEmpty && officeIncoming.isEmpty, "nothing was sent or asked")
        } catch {
            await annaApp.app.quit()
            await office.app.quit()
            throw error
        }
        await annaApp.app.quit()
        await office.app.quit()
    }

    // MARK: 3 · a computer that needs an update

    @Test("An older computer is named on both maps with the reason; Send Files… is dimmed; Check for Updates runs the update check; nothing is sent or asked")
    func needsAnUpdate() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(
            &net, a: ["SE_SUPERDROP_PROTOCOLS": "2", "SE_SUPERDROP_APP_VERSION": "2.0.0"], b: ["SE_SUPERDROP_APP_VERSION": "0.9.0", "SE_UPDATE_FEED": "http://127.0.0.1:9/none"])
        do {
            let annaID = try await anna.id()
            let officeID = try await office.id()
            // Anna speaks only version 2, Office only version 1: each map names the other
            try await anna.app.waitUntil(timeout: 15, "Office needs an update, on Anna's map") { !(Self.sd($0)["incompatible"].array.first { $0["id"].string == officeID }?.isNull ?? true) }
            try await office.app.waitUntil(timeout: 15, "Anna is newer, on Office's map") { !(Self.sd($0)["incompatible"].array.first { $0["id"].string == annaID }?.isNull ?? true) }
            let onAnna = try #require(Self.sd(try await anna.app.state())["incompatible"].array.first { $0["id"].string == officeID })
            #expect(onAnna["subtitle"].string == "Needs an update")
            #expect(onAnna["reason"].string == "OFFICE-PC has Super Explorer 0.9.0, which can’t work with this one. It needs an update.", "\(onAnna["reason"])")
            let onOffice = try #require(Self.sd(try await office.app.state())["incompatible"].array.first { $0["id"].string == annaID })
            #expect(onOffice["subtitle"].string == "Newer version")
            #expect(onOffice["reason"].string == "This Mac needs an update to work with ANNA-MBP.")

            // Send Files… is dimmed on both, with the reason under the node
            for (computer, other, reason) in [(anna, officeID, onAnna["reason"].string ?? ""), (office, annaID, onOffice["reason"].string ?? "")] {
                try await computer.app.click(identifier: "superdrop.peer:\(other)")
                _ = try await computer.app.waitForElement(timeout: 8, "the reason") { $0.identifier == "superdrop.update-reason:\(other)" }
                let shown = try await computer.app.elements().text(identifier: "superdrop.update-reason:\(other)")
                #expect(shown == reason, "the reason on \(computer.name): \(shown ?? "none")")
                let h11 = try await computer.app.state()
                #expect(!Self.peer(h11, other)["actions"].array.compactMap(\.string).contains("Send Files…"), "\(computer.name): Send Files… is not offered")
            }
            let h12 = try await anna.app.state()
            let h13 = try await office.app.state()
            #expect(Self.sd(h12)["outgoing"].array.isEmpty && Self.sd(h13)["incoming"].array.isEmpty, "nothing was sent or asked")
            // Check for Updates belongs to the Mac that is the old one: Office has it (and it runs the same check as the menu), Anna's Office is the old one, so her map has none
            let annaEls = try await anna.app.elements()
            #expect(annaEls.first { $0.identifier == "superdrop.check-updates:\(officeID)" } == nil, "the newer Mac has nothing to update, so no button")
            _ = try await anna.app.screenshot("NB12-needs-update")
            try await office.app.click(identifier: "superdrop.peer:\(annaID)")
            _ = try await office.app.waitForElement(timeout: 8, "Office's button") { $0.identifier == "superdrop.check-updates:\(annaID)" }
            let before = try await office.app.state().feature("updates")["requests"].int ?? 0
            try await office.app.click(identifier: "superdrop.check-updates:\(annaID)")
            try await office.app.waitUntil(timeout: 10, "the update check ran") { ($0.feature("updates")["requests"].int ?? 0) > before }
            _ = try await office.app.screenshot("NB12-needs-update-older")

            // the checklist lists it: on the older computer's map it says what to do, on the newer one it names the computer
            try await Self.openPanel(anna)
            let versions = Self.check(try await anna.app.state(), "versions")
            #expect(versions["status"].string == "problem")
            #expect(versions["sentence"].string == onAnna["reason"].string)
            #expect(versions["fix"].string == "", "the newer computer has nothing to update")
            try await Self.openPanel(office)
            let onOfficeCheck = Self.check(try await office.app.state(), "versions")
            #expect(onOfficeCheck["status"].string == "problem")
            #expect(onOfficeCheck["sentence"].string == onOffice["reason"].string)
            #expect(onOfficeCheck["fix"].string == "checkForUpdates")
        } catch {
            await anna.app.quit()
            await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: 4 · pictures

    @Test("The checklist's pictures, light and dark: a refused Local Network and a VPN")
    func pictures() async throws {
        for appearance in [Appearance.light, .dark] {
            let (net, anna) = try await Self.alone("ANNA-MBP", appearance: appearance)
            defer { net.delete() }
            do {
                try Self.facts(anna, ["localNetwork": "denied", "firewall": "off", "vpn": "on"])
                try await Self.openPanel(anna)
                try await anna.app.waitUntil(timeout: 8, "both problems are up") {
                    Self.check($0, "localNetwork")["status"].string == "problem" && Self.check($0, "vpn")["status"].string == "problem"
                }
                _ = try await anna.app.screenshot(appearance == .light ? "NB12-why-panel" : "NB12-why-panel-dark")
            } catch {
                await anna.app.quit()
                throw error
            }
            await anna.app.quit()
        }
    }
}
