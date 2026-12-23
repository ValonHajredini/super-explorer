import E2EKit
import Foundation
import Testing

/// NB14 — Super Drop: share my Wi-Fi with a computer next to me (rule book §21). Real apps (own user data, home, name and hardware ID) that trust each other;
/// one of them is on another network (a second directory-transport folder), the two hear each other through NB13's stand-in radio (`SE_SUPERDROP_BLUETOOTH_DIR`),
/// which here also carries the stream. The Wi-Fi itself is a stand-in (`SE_SUPERDROP_WIFI_DIR`, `<user data>/superdrop/e2e-wifi.json`): **no real Wi-Fi is ever
/// joined, scanned or read, no Location or Keychain question is ever raised.** Joining a "network" moves the joiner's directory transport to that network's
/// folder, so the map changes the way it would for real. The Keychain is a file stand-in. The crypto, the code, the machine, the sheet and the cards are the real code.
@Suite("NB14 · Super Drop: share a Wi-Fi with a computer next to me", .serialized)
struct SuperDropShareWifiTests {
    typealias Net = SuperDropSendTests.Net
    typealias Computer = SuperDropSendTests.Computer
    typealias Room = SuperDropArrangeByDistanceTests.Room

    static let password = "Fixture-pass-7391"
    static let ssid = "Home-Fixture"

    // MARK: the world

    /// Used by one test at a time, from one task: the checker cannot see that.
    final class World: @unchecked Sendable {
        var room: Room
        var other: Net
        let wifi: URL
        var office: Computer!
        var anna: Computer!
        var officeID = ""
        var annaID = ""
        /// `SE_SUPERDROP_SHARE_HANDSHAKE_MS` for every app of this world (nil = the real 10 s).
        var handshakeMs: Int?

        init() throws {
            room = try Room()
            other = try Net()
            wifi = URL(fileURLWithPath: "/private/tmp/se-superdrop-wifi-\(UUID().uuidString.lowercased().prefix(8))", isDirectory: true)
            try FileManager.default.createDirectory(at: wifi.appendingPathComponent("networks"), withIntermediateDirectories: true)
        }

        func delete() {
            room.delete()
            other.delete()
            try? FileManager.default.removeItem(at: wifi)
        }

        func env(at place: (Double, Double)) -> [String: String] {
            var env = room.env(at: place)
            env["SE_SUPERDROP_WIFI_DIR"] = wifi.path
            if let handshakeMs { env["SE_SUPERDROP_SHARE_HANDSHAKE_MS"] = "\(handshakeMs)" }
            return env
        }

        /// The "network" the joiner can join: its name, its password (what the router wants) and the folder that is its map.
        func publishNetwork(ssid: String = SuperDropShareWifiTests.ssid, security: Int = 4, password: String = SuperDropShareWifiTests.password) throws {
            let json: [String: Any] = ["ssid": ssid, "security": security, "password": password, "netDir": room.net.folder.path]
            try JSONSerialization.data(withJSONObject: json).write(to: wifi.appendingPathComponent("networks/\(ssid).json"))
        }

        func setWifi(_ computer: Computer, _ values: [String: Any]) throws {
            let file = computer.userData.appendingPathComponent("superdrop/e2e-wifi.json")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: values).write(to: file)
        }

        var everyone: [Computer] { [office, anna].compactMap { $0 } }
    }

    /// Office (the sharer, on the home network) and Anna (the joiner, on another network), trusting each other, Bluetooth on, Anna drawn "On another network".
    static func world(wifi: [String: Any]? = ["ssid": ssid, "security": 4], publish: Bool = true, appearance: Appearance = .light, handshakeMs: Int? = nil) async throws -> World {
        let w = try World()
        w.handshakeMs = handshakeMs
        do {
            w.office = try await w.room.net.launch("OFFICE-PC", appearance: appearance, env: w.env(at: (0, 0)))
            w.anna = try await w.room.net.launch("ANNA-MBP", appearance: appearance, env: w.env(at: (2, 0)))
            try await w.office.openMap()
            try await w.anna.openMap()
            w.annaID = try await w.anna.id()
            w.officeID = try await w.office.id()
            try await SuperDropArrangeByDistanceTests.sees(w.office, w.annaID)
            try await SuperDropArrangeByDistanceTests.turnOn(w.office)
            try await SuperDropArrangeByDistanceTests.turnOn(w.anna)
            try await SuperDropTrustTests.trustEachOther(w.office, w.anna)
            try await w.office.app.waitUntil(timeout: 15, "Office holds Anna's key") { SuperDropArrangeByDistanceTests.bt($0)["held"].strings.contains(w.annaID) }
            try await w.anna.app.waitUntil(timeout: 15, "Anna holds Office's key") { SuperDropArrangeByDistanceTests.bt($0)["held"].strings.contains(w.officeID) }
            if let wifi { try w.setWifi(w.office, wifi) }
            if publish { try w.publishNetwork() }

            // Anna goes to another network: her own data, the same air
            await w.anna.app.quit()
            let annaApp = try await SuperDropArrangeByDistanceTests.relaunch(w.anna, w.other, air: w.env(at: (2, 0)), appearance: appearance)
            w.anna = annaApp
            try await w.anna.openMap()
            try await SuperDropArrangeByDistanceTests.turnOn(w.anna)
            try await w.office.app.waitUntil(timeout: 40, "Anna is on another network") { SuperDropArrangeByDistanceTests.peer($0, w.annaID)["anotherNetwork"].bool == true }
            return w
        } catch {
            for computer in w.everyone { await computer.app.quit() }
            w.delete()
            throw error
        }
    }

    static func finish(_ w: World) async {
        for computer in w.everyone { await computer.app.quit() }
        w.delete()
    }

    // MARK: helpers

    static func share(_ state: AppState) -> JSONValue { state.feature("superdrop")["shareWifi"] }
    static func session(_ state: AppState, role: String) -> JSONValue { share(state)["sessions"].array.last { $0["role"].string == role } ?? .null }

    /// Open the sheet from the node's own button.
    static func openSheet(_ w: World) async throws {
        try await w.office.app.click(identifier: "superdrop.peer:\(w.annaID)")
        try await w.office.app.click(identifier: "superdrop.share-wifi:\(w.annaID)")
        _ = try await w.office.app.waitForSheetElement(timeout: 8, "the share sheet") { $0.identifier == "superdrop.share.sheet.title" }
    }

    static func fill(_ w: World, password: String, remember: Bool = false) async throws {
        try await w.office.app.sheetClick(identifier: "superdrop.share.sheet.password")
        try await w.office.app.sheetType(password)
        if remember { try await w.office.app.sheetClick(identifier: "superdrop.share.sheet.remember") }
    }

    static func pressShare(_ w: World) async throws {
        try await w.office.app.sheetClick(identifier: "superdrop.share.sheet.share")
        try await w.office.app.waitForNoSheet(timeout: 8)
    }

    /// The code is on both screens and is the same six digits.
    @discardableResult
    static func compare(_ w: World) async throws -> String {
        let sharer = try await w.office.app.waitForElement(timeout: 20, "the code on the sharer") { $0.identifier == "superdrop.share.map.code" }
        let joiner = try await w.anna.app.waitForElement(timeout: 20, "the code on the joiner") { $0.identifier == "superdrop.share.map.code" }
        let a = SuperDropTrustTests.digits(sharer.text.isEmpty ? sharer.label : sharer.text)
        let b = SuperDropTrustTests.digits(joiner.text.isEmpty ? joiner.label : joiner.text)
        #expect(a.count == 6 && a == b, "the same six digits on both screens: \(a) / \(b)")
        return a
    }

    static func message(_ computer: Computer, _ role: String) async throws -> String {
        try await computer.app.elements().text(identifier: "superdrop.share.map.message") ?? ""
    }

    static func filesHolding(_ secret: String, under folder: URL, except allowed: Set<String>) -> [String] {
        var found: [String] = []
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { return [] }
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true, (values?.fileSize ?? 0) < 20_000_000 else { continue }
            if allowed.contains(url.lastPathComponent) { continue }
            if let data = try? Data(contentsOf: url), data.range(of: Data(secret.utf8)) != nil { found.append(url.lastPathComponent) }
        }
        return found
    }

    /// Everything the password could have leaked into on one computer: its log, its user data, the state it reports.
    static func leaks(of secret: String, in computer: Computer, except allowed: Set<String> = []) async throws -> [String] {
        var found: [String] = []
        let log = URL(fileURLWithPath: computer.app.socketPath).deletingLastPathComponent().appendingPathComponent("app.log")
        if let text = try? String(contentsOf: log, encoding: .utf8), text.contains(secret) { found.append("app.log") }
        found += filesHolding(secret, under: computer.userData, except: allowed)
        let state = try await computer.app.state()
        if "\(state.feature("superdrop"))".contains(secret) { found.append("state") }
        if "\(state.feature("transfers"))".contains(secret) { found.append("transfers state") }
        return found
    }

    // MARK: 1 · share end to end

    @Test("Share the Wi-Fi: the sheet, the same code on both screens, only after both pressed does the password go; the joiner joins, the dotted node becomes a normal one and a file goes through")
    func shareEndToEnd() async throws {
        let w = try await Self.world()
        do {
            // the button is on the dotted node, and the command and the node's menu offer it
            let actions = SuperDropArrangeByDistanceTests.peer(try await w.office.app.state(), w.annaID)["actions"].strings
            #expect(actions.contains("Share Wi-Fi…"), "VoiceOver has the action: \(actions)")
            try await w.office.app.click(identifier: "superdrop.peer:\(w.annaID)")
            let menu = try await w.office.app.menu(["File", "Share Wi-Fi with Computer…"], perform: false)
            #expect(menu.found && menu.enabled == true, "File ▸ Share Wi-Fi with Computer… is there")
            try await Self.openSheet(w)
            let sheet = try await w.office.app.state().feature("superdrop")["shareWifi"]["sheet"]
            #expect(sheet["ssid"].string == Self.ssid, "the name is read from this Mac: \(sheet)")
            #expect(sheet["warning"].string == "OFFICE-PC will keep this password until you change it. For visitors, share a guest Wi-Fi." || (sheet["warning"].string ?? "").contains("will keep this password until you change it. For visitors, share a guest Wi-Fi."))
            #expect(sheet["keychainAvailable"].bool == true)
            #expect(sheet["remember"].bool == false, "Remember is off")
            try await Self.fill(w, password: Self.password)
            try await w.office.app.sheetScreenshot("NB14-share-sheet")
            try await Self.pressShare(w)

            // nothing is sent yet: the code on both, and the password has not left
            let code = try await Self.compare(w)
            try await w.office.app.waitUntil(timeout: 8, "the sharer waits for the press") { Self.session($0, role: "sharer")["needsPress"].bool == true }
            try await w.anna.app.screenshot("NB14-join")
            let joinerCard = try await w.anna.app.elements().text(identifier: "superdrop.share.map.title") ?? ""
            #expect(joinerCard.contains("OFFICE-PC wants to share the Wi-Fi “\(Self.ssid)”"), "the question: \(joinerCard)")
            try await w.office.app.screenshot("NB14-code")

            // the joiner presses Join first: still nothing is sent
            try await w.anna.app.click(identifier: "superdrop.share.map.yes")
            try await Task.sleep(for: .seconds(1.5))
            let beforeSharer = try await w.office.app.state()
            #expect(Self.session(beforeSharer, role: "sharer")["passwordSent"].bool == false, "the sharer has not pressed: nothing was sent")
            let joinerState = try await w.anna.app.state()
            #expect(Self.share(joinerState)["platform"]["joinRequests"].int == 0, "no join before the password arrived")
            #expect(Self.session(joinerState, role: "joiner")["phase"].string != nil)

            try await w.office.app.click(identifier: "superdrop.share.map.yes")
            try await w.anna.app.waitUntil(timeout: 20, "Anna joined") { Self.share($0)["platform"]["joined"].strings == [Self.ssid] }
            try await w.office.app.waitUntil(timeout: 20, "the sharer reads that it worked") { Self.session($0, role: "sharer")["outcome"].string == "joined" }
            try await w.anna.app.waitUntil(timeout: 20, "the joiner reads that it worked") { Self.session($0, role: "joiner")["outcome"].string == "joined" }
            let sharerLine = try await Self.message(w.office, "sharer")
            let joinerLine = try await Self.message(w.anna, "joiner")
            #expect(sharerLine == "Shared the Wi-Fi “\(Self.ssid)” with ANNA-MBP.", "sharer: \(sharerLine)")
            #expect(joinerLine == "Joined “\(Self.ssid)”.", "joiner: \(joinerLine)")
            #expect(Self.session(try await w.office.app.state(), role: "sharer")["passwordSent"].bool == true)
            #expect(code.count == 6)
            try await w.anna.app.screenshot("NB14-joined")

            // she is on the network: a normal node, and a file goes through over it
            try await w.office.app.waitUntil(timeout: 40, "Anna is a normal node") {
                let p = SuperDropArrangeByDistanceTests.peer($0, w.annaID)
                return p["id"].string == w.annaID && p["anotherNetwork"].bool == false
                    && $0.feature("superdrop")["endpoints"][w.annaID].string != nil
            }
            let after = SuperDropArrangeByDistanceTests.peer(try await w.office.app.state(), w.annaID)["actions"].strings
            #expect(!after.contains("Share Wi-Fi…"), "no Wi-Fi action on a computer that is on this network: \(after)")
            try await w.office.app.click(identifier: "superdrop.peer:\(w.annaID)")
            #expect(try await w.office.app.element(identifier: "superdrop.share-wifi:\(w.annaID)") == nil, "no button either")
            let gone = try await w.office.app.menu(["File", "Share Wi-Fi with Computer…"], perform: false)
            #expect(gone.found == false || gone.enabled == false, "the File line is dimmed or gone")
            let made = try SuperDropSendTests.makeFile(in: w.office.home.path("Documents"), name: "Report.pdf", bytes: 300_000)
            try await SuperDropSendTests.send(from: w.office, to: w.annaID, file: made.path)
            try await w.anna.app.waitUntil(timeout: 15, "Anna is asked") { SuperDropSendTests.incoming($0)["state"].string == "asking" }
            #expect(try await w.anna.app.command("superdrop.test.accept"))
            try await w.anna.app.waitUntil(timeout: 20, "the file is saved") { SuperDropSendTests.incoming($0)["state"].string == "saved" }
            #expect(SuperDropSendTests.sha256(ofFileAt: w.anna.home.path("Downloads/Report.pdf")) == made.sha)

            // the password is nowhere
            for computer in w.everyone {
                let leaked = try await Self.leaks(of: Self.password, in: computer)
                #expect(leaked.isEmpty, "\(computer.name): the password is in \(leaked)")
            }
            // the sharer's state names the SSID and says passwordSent, never the password or its length
            let text = "\(Self.share(try await w.office.app.state()))"
            #expect(!text.contains(Self.password) && !text.contains("\(Self.password.count)"), "no password, no length")
        } catch {
            await Self.finish(w)
            throw error
        }
        await Self.finish(w)
    }

    // MARK: 2 · the joiner says no

    @Test("Not Now on the joiner: both read \"The password was not sent.\"; nothing was written, nothing joined; Anna stays on the other network")
    func joinerNotNow() async throws {
        let w = try await Self.world()
        do {
            try await Self.openSheet(w)
            try await Self.fill(w, password: Self.password)
            try await Self.pressShare(w)
            try await Self.compare(w)
            try await w.anna.app.click(identifier: "superdrop.share.map.no")
            try await w.office.app.waitUntil(timeout: 20, "the sharer reads it") { Self.session($0, role: "sharer")["outcome"].string?.hasPrefix("notSent") == true }
            try await w.anna.app.waitUntil(timeout: 20, "the joiner reads it") { Self.session($0, role: "joiner")["outcome"].string?.hasPrefix("notSent") == true }
            for computer in w.everyone {
                let line = try await Self.message(computer, "x")
                #expect(line.hasPrefix("The password was not sent."), "\(computer.name): \(line)")
                #expect(try await Self.leaks(of: Self.password, in: computer).isEmpty)
            }
            let s = try await w.office.app.state()
            #expect(Self.session(s, role: "sharer")["passwordSent"].bool == false)
            let a = try await w.anna.app.state()
            #expect(Self.share(a)["platform"]["joinRequests"].int == 0, "nothing was joined")
            #expect(SuperDropArrangeByDistanceTests.peer(s, w.annaID)["anotherNetwork"].bool == true, "still on another network")
        } catch {
            await Self.finish(w)
            throw error
        }
        await Self.finish(w)
    }

    @Test("The sharer cancels at the code: nothing was sent, the joiner's card says so")
    func sharerCancels() async throws {
        let w = try await Self.world()
        do {
            try await Self.openSheet(w)
            try await Self.fill(w, password: Self.password)
            try await Self.pressShare(w)
            try await Self.compare(w)
            try await w.office.app.click(identifier: "superdrop.share.map.no")
            for computer in w.everyone {
                try await computer.app.waitUntil(timeout: 20, "\(computer.name) reads it") { Self.share($0)["sessions"].array.contains { $0["outcome"].string?.hasPrefix("notSent") == true } }
                let line = try await Self.message(computer, "x")
                #expect(line.hasPrefix("The password was not sent."), "\(computer.name): \(line)")
            }
            #expect(Self.share(try await w.anna.app.state())["platform"]["joinRequests"].int == 0)
            #expect(Self.session(try await w.office.app.state(), role: "sharer")["passwordSent"].bool == false)
        } catch {
            await Self.finish(w)
            throw error
        }
        await Self.finish(w)
    }

    @Test("A wrong code (the sharer's nonce is not the committed one): the codes cannot agree and nothing is sent; both say the password was not sent")
    func wrongCode() async throws {
        let w = try await Self.world()
        do {
            #expect(try await w.office.app.command("superdrop.test.share-corrupt-nonce"))
            try await Self.openSheet(w)
            try await Self.fill(w, password: Self.password)
            try await Self.pressShare(w)
            // the joiner's side notices that the nonce does not open the commitment and ends the channel: nothing was shown to press
            for computer in w.everyone {
                try await computer.app.waitUntil(timeout: 25, "\(computer.name) ends the share") { Self.share($0)["sessions"].array.contains { $0["outcome"].string?.hasPrefix("notSent") == true } }
            }
            #expect(Self.session(try await w.office.app.state(), role: "sharer")["passwordSent"].bool == false)
            #expect(Self.share(try await w.anna.app.state())["platform"]["joinRequests"].int == 0)
            for computer in w.everyone {
                let line = try await Self.message(computer, "x")
                #expect(line.hasPrefix("The password was not sent."), "\(computer.name): \(line)")
                #expect(try await Self.leaks(of: Self.password, in: computer).isEmpty)
            }
        } catch {
            await Self.finish(w)
            throw error
        }
        await Self.finish(w)
    }

    // MARK: 3 · what cannot be shared

    @Test("An enterprise network is refused in words before anything is asked; no link is opened, nothing travels")
    func enterprise() async throws {
        let w = try await Self.world(wifi: ["ssid": "Corp-Fixture", "security": 10])
        do {
            try await Self.openSheet(w)
            let refusal = try await w.office.app.waitForSheetElement(timeout: 8, "the refusal") { $0.identifier == "superdrop.share.sheet.refusal" }
            #expect((refusal.text + refusal.label + refusal.value).contains("This Wi-Fi uses a personal login, so it can’t be shared."), "\(refusal)")
            let sheet = Self.share(try await w.office.app.state())["sheet"]
            #expect(sheet["plan"].string?.contains("refuse") == true && sheet["needsPassword"].bool == false || sheet["refusal"].string?.isEmpty == false, "\(sheet)")
            try await w.office.app.sheetClick(identifier: "superdrop.share.sheet.share")
            try await Task.sleep(for: .seconds(1))
            let s = try await w.office.app.state()
            #expect(Self.share(s)["sessions"].array.isEmpty, "no share started")
            #expect(SuperDropArrangeByDistanceTests.bt(s)["linksOpened"].int ?? 0 == 0, "no link was opened")
            try await w.office.app.sheetClick(identifier: "superdrop.share.sheet.cancel")
            try await w.office.app.waitForNoSheet(timeout: 8)
        } catch {
            await Self.finish(w)
            throw error
        }
        await Self.finish(w)
    }

    // MARK: 4 · the name

    @Test("Location: one sentence first, the question only after Continue; a refusal leaves the name to be typed")
    func locationRefused() async throws {
        let w = try await Self.world(wifi: ["ssid": Self.ssid, "security": 4, "location": "notDetermined", "locationAnswer": "denied"])
        do {
            try await Self.openSheet(w)
            let sentence = try await w.office.app.waitForSheetElement(timeout: 8, "the Location sentence") { $0.identifier == "superdrop.share.sheet.location" }
            #expect((sentence.text + sentence.label + sentence.value).contains("To fill in your Wi-Fi name, macOS asks for Location access."))
            #expect(Self.share(try await w.office.app.state())["platform"]["locationAsks"].int == 0, "no question before Continue")
            try await w.office.app.sheetClick(identifier: "superdrop.share.sheet.continue")
            _ = try await w.office.app.waitForSheetElement(timeout: 8, "the form") { $0.identifier == "superdrop.share.sheet.ssid" }
            let s = Self.share(try await w.office.app.state())
            #expect(s["platform"]["locationAsks"].int == 1)
            #expect(s["sheet"]["ssid"].string == "", "Location was refused: the name is empty and typed by the person")
            try await w.office.app.sheetClick(identifier: "superdrop.share.sheet.ssid")
            try await w.office.app.sheetType(Self.ssid)
            try await Self.fill(w, password: Self.password)
            try await Self.pressShare(w)
            try await Self.compare(w)
            try await w.anna.app.click(identifier: "superdrop.share.map.no")
            try await w.office.app.waitUntil(timeout: 20, "ends") { Self.session($0, role: "sharer")["outcome"].string?.hasPrefix("notSent") == true }
        } catch {
            await Self.finish(w)
            throw error
        }
        await Self.finish(w)
    }

    // MARK: 5 · a wrong password

    @Test("The password is wrong: the joiner reads why, the sharer reads that the other Mac couldn't join; Anna stays where she was")
    func wrongPassword() async throws {
        let w = try await Self.world(publish: false)
        do {
            try w.publishNetwork(password: "The-real-one-1234")
            try await Self.openSheet(w)
            try await Self.fill(w, password: Self.password)
            try await Self.pressShare(w)
            try await Self.compare(w)
            try await w.anna.app.click(identifier: "superdrop.share.map.yes")
            try await w.office.app.click(identifier: "superdrop.share.map.yes")
            try await w.anna.app.waitUntil(timeout: 20, "the join failed") { Self.session($0, role: "joiner")["outcome"].string == "joinFailed:wrongPassword" }
            let line = try await Self.message(w.anna, "joiner")
            #expect(line.contains("was not accepted"), "the joiner reads why: \(line)")
            try await w.office.app.waitUntil(timeout: 20, "the sharer is told") { Self.session($0, role: "sharer")["outcome"].string?.hasPrefix("joinFailed") == true }
            let sharerLine = try await Self.message(w.office, "sharer")
            #expect(sharerLine.contains("ANNA-MBP couldn’t join"), "\(sharerLine)")
            let s = try await w.office.app.state()
            #expect(SuperDropArrangeByDistanceTests.peer(s, w.annaID)["anotherNetwork"].bool == true)
            #expect(Self.share(try await w.anna.app.state())["platform"]["joined"].strings.isEmpty)
            for computer in w.everyone { #expect(try await Self.leaks(of: Self.password, in: computer).isEmpty) }
        } catch {
            await Self.finish(w)
            throw error
        }
        await Self.finish(w)
    }

    // MARK: 6 · remember in the Keychain

    @Test("Remember in the Keychain: off by default and never a file; on keeps the password only in the (stand-in) Keychain and offers it again; off forgets it")
    func rememberInTheKeychain() async throws {
        let w = try await Self.world()
        do {
            let store = w.office.userData.appendingPathComponent("superdrop/e2e-wifi-keychain.json")
            // off: nothing is stored
            try await Self.openSheet(w)
            try await Self.fill(w, password: Self.password)
            try await Self.pressShare(w)
            try await Self.compare(w)
            try await w.anna.app.click(identifier: "superdrop.share.map.no")
            try await w.office.app.waitUntil(timeout: 20, "ends") { Self.session($0, role: "sharer")["outcome"].string?.hasPrefix("notSent") == true }
            #expect(Self.share(try await w.office.app.state())["keychain"]["saves"].int == 0)
            #expect(!FileManager.default.fileExists(atPath: store.path) || !((try? String(contentsOf: store, encoding: .utf8)) ?? "").contains(Self.password))
            try await w.office.app.click(identifier: "superdrop.share.map.done")
            try await w.anna.app.click(identifier: "superdrop.share.map.done")

            // on: the stand-in Keychain has it, and nothing else does
            try await Self.openSheet(w)
            try await Self.fill(w, password: Self.password, remember: true)
            try await Self.pressShare(w)
            try await Self.compare(w)
            let s = Self.share(try await w.office.app.state())
            #expect(s["keychain"]["saves"].int == 1)
            #expect(s["keychain"]["names"].strings == [Self.ssid])
            #expect(((try? String(contentsOf: store, encoding: .utf8)) ?? "").contains(Self.password), "the Keychain stand-in holds it")
            let leaked = try await Self.leaks(of: Self.password, in: w.office, except: ["e2e-wifi-keychain.json"])
            #expect(leaked.isEmpty, "only the Keychain holds it: \(leaked)")
            try await w.anna.app.click(identifier: "superdrop.share.map.no")
            try await w.office.app.waitUntil(timeout: 20, "ends") { Self.session($0, role: "sharer")["outcome"].string?.hasPrefix("notSent") == true }
            try await w.office.app.click(identifier: "superdrop.share.map.done")
            try await w.anna.app.click(identifier: "superdrop.share.map.done")

            // the next sheet offers it back (name typed → saved password filled in), and turning Remember off forgets it
            try await Self.openSheet(w)
            let again = Self.share(try await w.office.app.state())["sheet"]
            #expect(again["rememberedFound"].bool == true && again["remember"].bool == true, "the saved password is offered: \(again)")
            try await w.office.app.sheetClick(identifier: "superdrop.share.sheet.remember")
            try await Self.pressShare(w)
            try await Self.compare(w)
            #expect(Self.share(try await w.office.app.state())["keychain"]["names"].strings.isEmpty, "Remember off forgets it")
            try await w.anna.app.click(identifier: "superdrop.share.map.no")
        } catch {
            await Self.finish(w)
            throw error
        }
        await Self.finish(w)
    }

    // MARK: 7 · the sheet in the dark

    @Test("The sheet and the code card in the dark appearance")
    func darkPictures() async throws {
        let w = try await Self.world(appearance: .dark)
        do {
            try await Self.openSheet(w)
            try await Self.fill(w, password: Self.password)
            try await w.office.app.sheetScreenshot("NB14-share-sheet-dark")
            try await Self.pressShare(w)
            try await Self.compare(w)
            try await w.anna.app.click(identifier: "superdrop.share.map.no")
            try await w.office.app.waitUntil(timeout: 20, "ends") { Self.session($0, role: "sharer")["outcome"].string?.hasPrefix("notSent") == true }
        } catch {
            await Self.finish(w)
            throw error
        }
        await Self.finish(w)
    }

    // MARK: 8 · a computer nobody proved (condition: handshake deadline, one at a time, no room, nothing shown)

    /// A fake central: it only writes the files the folder radio uses for a link. `id` is hex.
    static func knock(_ w: World, id: String) async throws {
        let pid = try await w.anna.app.state().pid
        try Data("{}".utf8).write(to: w.room.air.appendingPathComponent("connect-\(pid)-\(id).json"))
    }

    struct FileWaitTimeout: Error, CustomStringConvertible { let name: String; var description: String { "timed out waiting for \(name)" } }

    static func exists(_ w: World, _ name: String) -> Bool { FileManager.default.fileExists(atPath: w.room.air.appendingPathComponent(name).path) }

    static func waitFile(_ w: World, _ name: String, timeout: Double = 10) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !exists(w, name) {
            if Date() > end { throw FileWaitTimeout(name: name) }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    @Test("A silent central is cut off at the handshake deadline, a second one waits outside, a flood is cut at 256 bytes, and Nobody means no answer at all; none of it shows a card or a notification")
    func computerNobodyProved() async throws {
        let w = try await Self.world(handshakeMs: 3000)
        do {
            func anna() async throws -> JSONValue { Self.share(try await w.anna.app.state()) }
            // 1 · one silent central holds the only place; the second link is closed unanswered
            try await Self.knock(w, id: "a1a1a1a1")
            try await Self.waitFile(w, "link-a1a1a1a1.up")
            try await Self.knock(w, id: "b2b2b2b2")
            try await Self.waitFile(w, "link-b2b2b2b2.closed-r")
            #expect(try await anna()["refusedLinks"].int == 1, "one share to receive at a time")
            #expect(!Self.exists(w, "link-b2b2b2b2.up") || Self.exists(w, "link-b2b2b2b2.closed-r"))
            // 2 · the first one says nothing: cut off at the deadline
            try await w.anna.app.waitUntil(timeout: 15, "the silent central is cut off") { Self.share($0)["handshakeTimeouts"].int == 1 }
            try await Self.waitFile(w, "link-a1a1a1a1.closed-r")
            // 3 · a flood before any handshake: cut off at once, not at the deadline
            try await Self.knock(w, id: "c3c3c3c3")
            try await Self.waitFile(w, "link-c3c3c3c3.up")
            let flood = w.room.air.appendingPathComponent("link-c3c3c3c3.i2r")
            let handle = try FileHandle(forWritingTo: flood)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data([0, 0, 0x3e, 0x80, 1]) + Data(repeating: 0, count: 600))
            try handle.close()
            try await Self.waitFile(w, "link-c3c3c3c3.closed-r", timeout: 2.5)
            // 4 · Nobody: no service, so a link is not even accepted
            _ = try await w.anna.app.command("superdrop.visibility.nobody")
            try await w.anna.app.waitUntil(timeout: 10, "Anna stops advertising") { SuperDropArrangeByDistanceTests.bt($0)["advertising"].bool == false }
            try await Self.knock(w, id: "d4d4d4d4")
            try await Task.sleep(for: .seconds(2))
            #expect(!Self.exists(w, "link-d4d4d4d4.up"), "Nobody: no answer")
            // ...and visible again: answered (the check above bites)
            _ = try await w.anna.app.command("superdrop.visibility.everyone")
            try await w.anna.app.waitUntil(timeout: 10, "Anna advertises") { SuperDropArrangeByDistanceTests.bt($0)["advertising"].bool == true }
            try await Self.knock(w, id: "e5e5e5e5")
            try await Self.waitFile(w, "link-e5e5e5e5.up")
            // nothing was ever shown for any of them
            let s = try await anna()
            #expect(s["sessions"].array.isEmpty, "no card, no session: \(s["sessions"])")
            #expect(s["sheetsShown"].int == 0)
        } catch {
            await Self.finish(w)
            throw error
        }
        await Self.finish(w)
    }

    // MARK: 9 · the joiner's Location reason

    @Test("The joiner reads one sentence about Location before macOS asks; Continue asks; a refusal that stops the scan is said in plain words with where to change it")
    func joinerLocation() async throws {
        let w = try await Self.world()
        do {
            try w.setWifi(w.anna, ["ssid": "Other-Net", "security": 4, "location": "notDetermined", "locationAnswer": "denied", "scanNeedsLocation": true])
            try await Self.openSheet(w)
            try await Self.fill(w, password: Self.password)
            try await Self.pressShare(w)
            try await Self.compare(w)
            try await w.anna.app.click(identifier: "superdrop.share.map.yes")
            try await w.anna.app.waitUntil(timeout: 10, "the reason is shown") { Self.session($0, role: "joiner")["locationPending"].bool == true }
            let reason = try await Self.message(w.anna, "joiner")
            #expect(reason.contains("To look for this Wi-Fi by its name, macOS asks for Location access."), "\(reason)")
            #expect(Self.share(try await w.anna.app.state())["platform"]["locationAsks"].int == 0, "no question before Continue")
            try await w.office.app.click(identifier: "superdrop.share.map.yes")
            try await w.anna.app.click(identifier: "superdrop.share.map.location-continue")
            try await w.anna.app.waitUntil(timeout: 20, "the join failed") { Self.session($0, role: "joiner")["outcome"].string == "joinFailed:notFound" }
            let s = Self.share(try await w.anna.app.state())
            #expect(s["platform"]["locationAsks"].int == 1)
            let words = try await Self.message(w.anna, "joiner")
            #expect(words.contains("Location Services"), "the refusal is said in plain words: \(words)")
            for computer in w.everyone { #expect(try await Self.leaks(of: Self.password, in: computer).isEmpty) }
        } catch {
            await Self.finish(w)
            throw error
        }
        await Self.finish(w)
    }
}
