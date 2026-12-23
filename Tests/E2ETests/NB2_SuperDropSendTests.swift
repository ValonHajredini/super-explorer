import CryptoKit
import E2EKit
import Foundation
import Testing

/// NB2 — Super Drop: send one file, and the other person accepts or declines. Real apps, each its own user data, home and computer
/// name, find each other through a shared folder (NB1's `SE_SUPERDROP_NETWORK_DIR`); the line itself is real TCP + TLS 1.3 over loopback,
/// with the certificate and ID checks of the rule book (§8). Nothing goes through a mock of the line.
@Suite("NB2 · Super Drop: send a file, the other side answers", .serialized)
struct SuperDropSendTests {
    /// A test network: a shared folder and the computers on it.
    struct Net {
        let folder: URL
        var homes: [Fixture] = []
        var userData: [URL] = []

        init() throws {
            folder = URL(fileURLWithPath: "/private/tmp/se-superdrop-net-\(UUID().uuidString.lowercased().prefix(8))", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        mutating func launch(_ name: String, appearance: Appearance = .light, env extra: [String: String] = [:]) async throws -> Computer {
            let home = try Fixture.makeHome()
            let ud = try N2_TabsAndWindowsTests.makeUserData()
            homes.append(home)
            userData.append(ud)
            var env = ["SE_SUPERDROP_NETWORK_DIR": folder.path, "SE_SUPERDROP_NAME": name, "SE_SUPERDROP_HARDWARE_ID": "HW-\(name)"]
            for (k, v) in extra { env[k] = v }
            let app = try await SuperExplorerApp.launch(startPath: home.path, home: home.path, userData: ud.path, appearance: appearance, env: env)
            return Computer(name: name, app: app, home: home, userData: ud)
        }

        func delete() {
            try? FileManager.default.removeItem(at: folder)
            for home in homes { home.delete() }
            for ud in userData { try? FileManager.default.removeItem(at: ud) }
        }
    }

    struct Computer {
        let name: String
        let app: SuperExplorerApp
        let home: Fixture
        let userData: URL
        var downloads: String { home.path("Downloads") }

        func openMap() async throws {
            try await SuperDropMapTests.openMap(app)
        }
        func sd() async throws -> JSONValue { try await app.state().feature("superdrop") }
        func id() async throws -> String { try await sd()["me"]["id"].string ?? "" }
        /// Everything in Downloads, hidden names too (a staging leftover would show here).
        func downloadsListing() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: downloads)) ?? []).sorted()
        }
        /// What the transfers panel holds for this computer.
        func transfers() async throws -> JSONValue { try await app.state().feature("transfers") }
    }

    /// Two computers that see each other, the maps open on both.
    static func pair(
        _ net: inout Net, a: [String: String] = [:], b: [String: String] = [:], appearance: Appearance = .light
    ) async throws -> (Computer, Computer) {
        let anna = try await net.launch("ANNA-MBP", appearance: appearance, env: a)
        let office = try await net.launch("OFFICE-PC", appearance: appearance, env: b)
        try await anna.openMap()
        try await office.openMap()
        let theirs = try await office.id()
        try await anna.app.waitUntil(timeout: 8, "OFFICE-PC on Anna's map and reachable") {
            $0.feature("superdrop")["peers"].array.contains { $0["id"].string == theirs }
                && $0.feature("superdrop")["endpoints"][theirs].string != nil
        }
        return (anna, office)
    }

    /// A file of random bytes: its content is what the receiver must reproduce.
    static func makeFile(in folder: String, name: String, bytes: Int) throws -> (path: String, sha: String) {
        let path = (folder as NSString).appendingPathComponent(name)
        var data = Data(count: bytes)
        data.withUnsafeMutableBytes { raw in
            var generator = SystemRandomNumberGenerator()
            for index in stride(from: 0, to: raw.count, by: 8) {
                let value = generator.next()
                withUnsafeBytes(of: value) { chunk in
                    for offset in 0..<min(8, raw.count - index) { raw[index + offset] = chunk[offset] }
                }
            }
        }
        try data.write(to: URL(fileURLWithPath: path))
        return (path, sha256(data))
    }

    static func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    static func sha256(ofFileAt path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Choose a file for the next "Send File…" (the open panel's answer), pick the computer on the map and press the button.
    static func send(from sender: Computer, to receiverID: String, file: String) async throws {
        let answer = sender.userData.appendingPathComponent("e2e-superdrop-pick.json")
        try JSONSerialization.data(withJSONObject: ["path": file]).write(to: answer)
        try await sender.app.click(identifier: "superdrop.peer:\(receiverID)")
        try await sender.app.click(identifier: "superdrop.send:\(receiverID)")
    }

    static func outgoing(_ state: AppState) -> JSONValue { state.feature("superdrop")["outgoing"][0] }
    static func incoming(_ state: AppState) -> JSONValue { state.feature("superdrop")["incoming"][0] }

    /// Nothing of a half-written file: no hidden `.se-…` working folder, no partial name.
    static func isClean(_ names: [String], except allowed: Set<String> = []) -> Bool {
        names.filter { !allowed.contains($0) && $0 != ".DS_Store" }.isEmpty
    }

    // MARK: accept

    @Test("Send, the other side asks who / what / how big, Accept: the file lands in Downloads, intact, marked as downloaded, and ⌘Z puts it in the Trash")
    func sendAndAccept() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await Self.pair(&net)
        do {
            let made = try Self.makeFile(in: anna.home.path("Documents"), name: "Report.pdf", bytes: 2_400_000)
            let officeID = try await office.id()
            let annaID = try await anna.id()
            try await Self.send(from: anna, to: officeID, file: made.path)

            // the other computer asks — on the map and in the transfers popover — and nothing has been sent
            try await office.app.waitUntil(timeout: 10, "OFFICE-PC is asked") { Self.incoming($0)["state"].string == "asking" }
            let asked = try await Self.incoming(office.app.state())
            #expect(asked["from"]["name"].string == "ANNA-MBP")
            #expect(asked["from"]["id"].string == annaID)
            #expect(asked["from"]["os"].string == "mac")
            #expect(asked["name"].string == "Report.pdf")
            #expect(asked["size"].int == 2_400_000)
            #expect(asked["bytes"].int == 0)
            try await anna.app.waitUntil(timeout: 5, "Anna waits") { Self.outgoing($0)["state"].string == "waiting" }
            let waiting = try await anna.app.element(identifier: "superdrop.status:\(officeID)")
            #expect(waiting?.text == "Waiting for OFFICE-PC…")
            #expect(try await anna.sd()["outgoing"][0]["bytes"].int == 0, "no byte before the answer")
            #expect(office.downloadsListing().isEmpty)

            // the card on the map
            let els = try await office.app.elements()
            let title = try #require(els.first { $0.identifier == "superdrop.question.map.title" })
            #expect(title.text == "“ANNA-MBP” wants to send you a file")
            let detail = els.first(where: { $0.identifier == "superdrop.question.map.detail" })?.text ?? ""
            #expect(detail.replacingOccurrences(of: ",", with: ".") == "Report.pdf · 2.4 MB", "the size is written the Mac's way")
            #expect(els.contains { $0.identifier == "superdrop.question.map.decline" })
            try await office.app.screenshot("NB2-question-card")

            // the ring is in the toolbar with the question; its popover (it never opens by itself) holds the same card
            let t = try await office.transfers()
            #expect(t["popoverShown"].bool == false)
            #expect(t["questions"].array.count == 1)
            #expect(t["buttons"][0]["question"].bool == true)
            #expect(t["buttons"][0]["hidden"].bool == false)
            try await office.app.click(identifier: "toolbar.transfers.progress")
            try await office.app.waitUntil("the popover is open") { $0.feature("transfers")["popoverShown"].bool == true }
            let card = try await office.app.waitForElement(timeout: 4, "the card in the popover") {
                $0.identifier == "superdrop.question.popover.accept"
            }
            #expect(card.enabled)
            try await office.app.screenshot("NB2-question-card-popover", target: "transfers")

            // Accept in the popover
            try await office.app.click(identifier: "superdrop.question.popover.accept", target: "transfers")
            try await office.app.waitUntil(timeout: 20, "the file is saved") { Self.incoming($0)["state"].string == "saved" }
            try await anna.app.waitUntil(timeout: 20, "Anna sees Sent") { Self.outgoing($0)["state"].string == "sent" }
            #expect(try await anna.app.element(identifier: "superdrop.status:\(officeID)")?.text == "Sent")

            let saved = office.home.path("Downloads/Report.pdf")
            #expect(Self.sha256(ofFileAt: saved) == made.sha, "the same bytes")
            let final = try await Self.incoming(office.app.state())
            #expect(final["savedPath"].string.map { URL(fileURLWithPath: $0).standardizedFileURL.path.hasSuffix("/Downloads/Report.pdf") } == true)
            #expect(final["quarantine"].bool == true, "marked as downloaded from outside")
            #expect(Self.isClean(office.downloadsListing(), except: ["Report.pdf"]), "no working folder left: \(office.downloadsListing())")
            #expect(try await office.transfers()["questions"].array.isEmpty)
            let journal = try await office.app.state().feature("fileops")["journal"].array
            #expect(journal.contains { $0["op"].string == "receive" })

            // ⌘Z takes the file out of Downloads and into the Trash
            _ = try await office.app.command("edit.undo")
            try await office.app.waitUntil(timeout: 8, "the file is gone from Downloads") { _ in
                !FileManager.default.fileExists(atPath: saved)
            }
            let trash = office.userData.appendingPathComponent("Trash").path
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: trash)) ?? []).contains { $0.hasPrefix("Report") })
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    @Test("A second file of the same name gets a new name, never replaces the first")
    func neverOverwrites() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await Self.pair(&net)
        do {
            let first = try Self.makeFile(in: anna.home.path("Documents"), name: "Same.txt", bytes: 5000)
            let officeID = try await office.id()
            try await Self.send(from: anna, to: officeID, file: first.path)
            try await office.app.waitUntil(timeout: 10, "asked") { Self.incoming($0)["state"].string == "asking" }
            _ = try await office.app.command("superdrop.test.accept")
            try await anna.app.waitUntil(timeout: 15, "sent") { Self.outgoing($0)["state"].string == "sent" }
            let second = try Self.makeFile(in: anna.home.path("Desktop"), name: "Same.txt", bytes: 7000)
            try await Self.send(from: anna, to: officeID, file: second.path)
            try await office.app.waitUntil(timeout: 10, "asked again") { $0.feature("superdrop")["incoming"].array.contains { $0["state"].string == "asking" } }
            _ = try await office.app.command("superdrop.test.accept")
            try await anna.app.waitUntil(timeout: 15, "sent again") { Self.outgoing($0)["state"].string == "sent" && Self.outgoing($0)["size"].int == 7000 }
            #expect(Self.sha256(ofFileAt: office.home.path("Downloads/Same.txt")) == first.sha)
            #expect(Self.sha256(ofFileAt: office.home.path("Downloads/Same 2.txt")) == second.sha)
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    @Test("A 50 MB file arrives intact")
    func fiftyMegabytes() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await Self.pair(&net)
        do {
            let made = try Self.makeFile(in: anna.home.path("Documents"), name: "Big.bin", bytes: 50 * 1024 * 1024)
            let officeID = try await office.id()
            try await Self.send(from: anna, to: officeID, file: made.path)
            try await office.app.waitUntil(timeout: 30, "asked") { Self.incoming($0)["state"].string == "asking" }
            _ = try await office.app.command("superdrop.test.accept")
            try await anna.app.waitUntil(timeout: 90, "sent") { Self.outgoing($0)["state"].string == "sent" }
            try await office.app.waitUntil(timeout: 30, "saved") { Self.incoming($0)["state"].string == "saved" }
            #expect(Self.sha256(ofFileAt: office.home.path("Downloads/Big.bin")) == made.sha)
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: decline and silence

    @Test("Decline: the sender sees Declined, and not one byte or one working file is left on the other side")
    func decline() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await Self.pair(&net)
        do {
            let made = try Self.makeFile(in: anna.home.path("Documents"), name: "Secret.zip", bytes: 3_000_000)
            let officeID = try await office.id()
            try await Self.send(from: anna, to: officeID, file: made.path)
            try await office.app.waitUntil(timeout: 10, "asked") { Self.incoming($0)["state"].string == "asking" }
            // a real click on the card on the map
            try await office.app.click(identifier: "superdrop.question.map.decline")
            try await anna.app.waitUntil(timeout: 10, "Declined") { Self.outgoing($0)["state"].string == "declined" }
            #expect(try await anna.app.element(identifier: "superdrop.status:\(officeID)")?.text == "Declined")
            #expect(try await anna.sd()["outgoing"][0]["bytes"].int == 0, "the sender sent nothing")
            let gone = try await Self.incoming(office.app.state())
            #expect(gone["state"].string == "declined")
            #expect(gone["bytes"].int == 0, "the receiver received nothing")
            #expect(office.downloadsListing().isEmpty, "nothing in Downloads, not even a working folder: \(office.downloadsListing())")
            #expect(try await office.transfers()["questions"].array.isEmpty, "the question is gone")
            #expect(try await office.transfers()["transfers"].array.isEmpty, "no transfer was ever started")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    @Test("Nobody answers: the question goes away by itself and the sender sees No answer")
    func noAnswer() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await Self.pair(&net, b: ["SE_SUPERDROP_ANSWER_TIMEOUT_MS": "2500"])
        do {
            let made = try Self.makeFile(in: anna.home.path("Documents"), name: "Late.txt", bytes: 10_000)
            let officeID = try await office.id()
            try await Self.send(from: anna, to: officeID, file: made.path)
            try await office.app.waitUntil(timeout: 10, "asked") { Self.incoming($0)["state"].string == "asking" }
            try await anna.app.waitUntil(timeout: 15, "No answer") { Self.outgoing($0)["state"].string == "noAnswer" }
            #expect(try await anna.app.element(identifier: "superdrop.status:\(officeID)")?.text == "No answer")
            try await office.app.waitUntil(timeout: 5, "the question is gone") { $0.feature("transfers")["questions"].array.isEmpty }
            #expect(try await Self.incoming(office.app.state())["state"].string == "timedOut")
            #expect(try await Self.incoming(office.app.state())["bytes"].int == 0)
            #expect(office.downloadsListing().isEmpty)
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    @Test("Not enough space: the card says so with no Accept, and the sender is told")
    func notEnoughSpace() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await Self.pair(&net, b: ["SE_SUPERDROP_FREE_BYTES": "1000000"])
        do {
            let made = try Self.makeFile(in: anna.home.path("Documents"), name: "Huge.mov", bytes: 600_000)
            let officeID = try await office.id()
            try await Self.send(from: anna, to: officeID, file: made.path)
            try await anna.app.waitUntil(timeout: 12, "the sender is told") { Self.outgoing($0)["state"].string == "failed" }
            // NB5: the words name the computer and the size ("Not enough space on OFFICE-PC for 600 KB")
            let said = try await anna.app.element(identifier: "superdrop.status:\(officeID)")?.text ?? ""
            #expect(said.hasPrefix("Not enough space on OFFICE-PC for "), "\(said)")
            try await office.app.waitUntil(timeout: 5, "the card tells") { Self.incoming($0)["hasRoom"].bool == false }
            let els = try await office.app.elements()
            #expect(els.contains { $0.identifier == "superdrop.question.map.no-room" })
            #expect(!els.contains { $0.identifier == "superdrop.question.map.accept" }, "Accept is not offered")
            #expect(try await Self.incoming(office.app.state())["bytes"].int == 0)
            #expect(office.downloadsListing().isEmpty)
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: cancel

    @Test("Cancel in the middle, from the sender: the other side keeps nothing")
    func senderCancels() async throws {
        var net = try Net()
        defer { net.delete() }
        // The picture of "sending" and the click on Cancel come after the first bytes, and in the VM a compositor capture that
        // cannot be taken costs seconds before the in-process picture is used: at 120 ms the copy (about 11 s) could be over by
        // then and the Cancel button gone ("no element matches superdrop.cancel:…"). 300 ms keeps it going for about 29 s.
        let (anna, office) = try await Self.pair(&net, a: ["SE_COPY_THROTTLE_MS": "300"])
        do {
            let made = try Self.makeFile(in: anna.home.path("Documents"), name: "Long.bin", bytes: 24 * 1024 * 1024)
            let officeID = try await office.id()
            try await Self.send(from: anna, to: officeID, file: made.path)
            try await office.app.waitUntil(timeout: 30, "asked") { Self.incoming($0)["state"].string == "asking" }
            _ = try await office.app.command("superdrop.test.accept")
            try await anna.app.waitUntil(timeout: 20, "it is on its way") { Self.outgoing($0)["state"].string == "sending" && (Self.outgoing($0)["bytes"].int ?? 0) > 0 }
            #expect(try await anna.transfers()["transfers"].array.count == 1, "TR1 has its row on the sender")
            try await anna.app.screenshot("NB2-sending")
            try await anna.app.click(identifier: "superdrop.cancel:\(officeID)")
            try await anna.app.waitUntil(timeout: 10, "Cancelled") { Self.outgoing($0)["state"].string == "cancelled" }
            try await office.app.waitUntil(timeout: 10, "the receiver knows") { Self.incoming($0)["state"].string == "cancelled" }
            try await office.app.waitUntil(timeout: 10, "its row is gone") { $0.feature("transfers")["transfers"].array.isEmpty }
            #expect(office.downloadsListing().isEmpty, "nothing left on the other side: \(office.downloadsListing())")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    @Test("Cancel in the middle, from the receiver's transfers row: the sender sees Cancelled and nothing is left")
    func receiverCancels() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await Self.pair(&net, a: ["SE_COPY_THROTTLE_MS": "120"])
        do {
            let made = try Self.makeFile(in: anna.home.path("Documents"), name: "Long2.bin", bytes: 24 * 1024 * 1024)
            let officeID = try await office.id()
            try await Self.send(from: anna, to: officeID, file: made.path)
            try await office.app.waitUntil(timeout: 30, "asked") { Self.incoming($0)["state"].string == "asking" }
            _ = try await office.app.command("superdrop.test.accept")
            try await office.app.waitUntil(timeout: 20, "receiving") { Self.incoming($0)["state"].string == "receiving" && (Self.incoming($0)["bytes"].int ?? 0) > 0 }
            _ = try await office.app.command("transfers.test.cancel-1")
            try await office.app.waitUntil(timeout: 10, "cancelled here") { Self.incoming($0)["state"].string == "cancelled" }
            try await anna.app.waitUntil(timeout: 10, "cancelled there") { Self.outgoing($0)["state"].string == "cancelled" }
            #expect(office.downloadsListing().isEmpty, "nothing left: \(office.downloadsListing())")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: who is on the other end

    @Test("A computer that answers on a port that is not the one you picked is refused: This is not the computer you picked")
    func impostor() async throws {
        var net = try Net()
        defer { net.delete() }
        let anna = try await net.launch("ANNA-MBP")
        let office = try await net.launch("OFFICE-PC")
        let mallory = try await net.launch("MALLORY-PC")
        do {
            try await anna.openMap(); try await office.openMap(); try await mallory.openMap()
            let officeID = try await office.id()
            let malloryState = try await mallory.sd()
            let malloryPort = try #require(malloryState["tls"]["port"].int)
            try await anna.app.waitUntil(timeout: 10, "both on Anna's map") { $0.feature("superdrop")["peers"].array.count == 2 }
            // Mallory's service now claims OFFICE-PC's ID: OFFICE-PC's own announcement, with Mallory's port and process
            let officeFile = net.folder.appendingPathComponent(officeID.replacingOccurrences(of: "-", with: "") + ".json")
            let data = try Data(contentsOf: officeFile)
            var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            json["port"] = malloryPort
            json["pid"] = try #require(malloryState["pid"].int)
            try JSONSerialization.data(withJSONObject: json).write(to: officeFile, options: .atomic)
            try await anna.app.waitUntil(timeout: 10, "Anna now reaches the ID at Mallory's port") {
                $0.feature("superdrop")["endpoints"][officeID].string?.hasSuffix(":\(malloryPort)") == true
            }

            let made = try Self.makeFile(in: anna.home.path("Documents"), name: "ForOffice.txt", bytes: 4000)
            try await Self.send(from: anna, to: officeID, file: made.path)
            try await anna.app.waitUntil(timeout: 12, "refused") { Self.outgoing($0)["state"].string == "failed" }
            #expect(try await anna.app.element(identifier: "superdrop.status:\(officeID)")?.text == "This is not the computer you picked.")
            #expect(try await anna.sd()["outgoing"][0]["bytes"].int == 0)
            #expect(try await mallory.sd()["incoming"].array.isEmpty, "Mallory was never asked")
            #expect(mallory.downloadsListing().isEmpty)
        } catch {
            await anna.app.quit(); await office.app.quit(); await mallory.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
        await mallory.app.quit()
    }

    // MARK: menu and pictures

    @Test("File ▸ Send Files with Super Drop… is enabled only while a computer is picked; the dark pictures")
    func menuAndDarkPictures() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await Self.pair(&net, appearance: .dark)
        do {
            let officeID = try await office.id()
            let before = try await anna.app.menu(["File", "Send Files with Super Drop…"], perform: false)
            #expect(before.found && before.enabled == false)
            try await anna.app.click(identifier: "superdrop.peer:\(officeID)")
            try await anna.app.waitUntil("picked") { $0.feature("superdrop")["selected"].string == officeID }
            let after = try await anna.app.menu(["File", "Send Files with Super Drop…"], perform: false)
            #expect(after.found && after.enabled == true)

            let made = try Self.makeFile(in: anna.home.path("Documents"), name: "Photos.zip", bytes: 1_200_000)
            let answer = anna.userData.appendingPathComponent("e2e-superdrop-pick.json")
            try JSONSerialization.data(withJSONObject: ["path": made.path]).write(to: answer)
            _ = try await anna.app.command("superdrop.send-file")
            try await office.app.waitUntil(timeout: 10, "asked") { Self.incoming($0)["state"].string == "asking" }
            try await office.app.screenshot("NB2-question-card-dark")
            try await office.app.click(identifier: "toolbar.transfers.progress")
            try await office.app.waitUntil("popover") { $0.feature("transfers")["popoverShown"].bool == true }
            try await office.app.screenshot("NB2-question-card-popover-dark", target: "transfers")
            try await office.app.click(identifier: "superdrop.question.popover.decline", target: "transfers")
            try await anna.app.waitUntil(timeout: 10, "Declined") { Self.outgoing($0)["state"].string == "declined" }
            try await anna.app.screenshot("NB2-declined-dark")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }
}
