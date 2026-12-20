import E2EKit
import Foundation
import Testing

/// NB6 — Super Drop: a broken connection continues where it stopped. Real apps (each its own user data, home and computer name) find each
/// other through NB1's directory transport; the line is real TCP + TLS 1.3 over loopback; `SE_COPY_THROTTLE_MS` makes the sender slow enough to
/// cut the line in the middle of a file. "Pulling the cable" is the e2e-only command `superdrop.test.cut-line` (every line breaks, none comes up
/// until `superdrop.test.restore-line`); an app restart gives the computer a new port, which is a new address.
@Suite("NB6 · Super Drop: a broken connection continues where it stopped", .serialized)
struct NB6_SuperDropResumeTests {
    typealias Net = SuperDropSendTests.Net
    typealias Computer = SuperDropSendTests.Computer
    typealias Many = SuperDropManyFilesTests

    // MARK: helpers

    static func sdState(_ state: AppState) -> JSONValue { state.feature("superdrop") }
    static func out(_ state: AppState) -> JSONValue { sdState(state)["outgoing"][0] }
    static func inc(_ state: AppState) -> JSONValue { sdState(state)["incoming"][0] }
    static func rows(_ state: AppState) -> [JSONValue] { state.feature("transfers")["transfers"].array }

    /// A file of `bytes` of random data.
    static func big(_ computer: Computer, _ name: String = "Report.bin", bytes: Int = 6_000_000) throws -> (path: String, sha: String) {
        try SuperDropSendTests.makeFile(in: computer.home.path("Documents"), name: name, bytes: bytes)
    }

    /// The app again, with the same user data, home, name and hardware ID: the same computer on a new port.
    static func relaunch(_ old: Computer, _ net: Net, env extra: [String: String] = [:], appearance: Appearance = .light) async throws -> Computer {
        var env = ["SE_SUPERDROP_NETWORK_DIR": net.folder.path, "SE_SUPERDROP_NAME": old.name, "SE_SUPERDROP_HARDWARE_ID": "HW-\(old.name)"]
        for (k, v) in extra { env[k] = v }
        let app = try await SuperExplorerApp.launch(startPath: old.home.path, home: old.home.path, userData: old.userData.path, appearance: appearance, env: env)
        let computer = Computer(name: old.name, app: app, home: old.home, userData: old.userData)
        try await computer.openMap()
        return computer
    }

    static func waitForPeer(_ computer: Computer, _ peerID: String) async throws {
        try await computer.app.waitUntil(timeout: 20, "\(computer.name) sees the other computer again") {
            sdState($0)["peers"].array.contains { $0["id"].string == peerID } && sdState($0)["endpoints"][peerID].string != nil
        }
    }

    /// Start a send of `path` from `anna` to `office`, accept it, and wait until `fraction` of the bytes are on the receiver.
    static func startAndAccept(_ anna: Computer, _ office: Computer, path: String, size: Int, fraction: Double = 0.4) async throws {
        let officeID = try await office.id()
        let answer = anna.userData.appendingPathComponent("e2e-superdrop-pick.json")
        try JSONSerialization.data(withJSONObject: ["path": path]).write(to: answer)
        try await anna.app.click(identifier: "superdrop.peer:\(officeID)")
        try await anna.app.click(identifier: "superdrop.send:\(officeID)")
        try await office.app.waitUntil(timeout: 15, "OFFICE-PC is asked") { inc($0)["state"].string == "asking" }
        _ = try await office.app.command("superdrop.test.accept")
        try await office.app.waitUntil(timeout: 60, "\(Int(fraction * 100)) % has arrived") { (inc($0)["bytes"].int ?? 0) > Int(Double(size) * fraction) }
    }

    /// Both sides say Paused (the receiver's and the sender's rows, the map's lines).
    static func bothPaused(_ anna: Computer, _ office: Computer) async throws {
        let annaID = try await anna.id()
        let officeID = try await office.id()
        try await anna.app.waitUntil(timeout: 20, "the sender's row says Paused") {
            out($0)["state"].string == "paused" && rows($0).contains { ($0["line"].string ?? "") == "Paused — waiting for OFFICE-PC" }
        }
        try await office.app.waitUntil(timeout: 20, "the receiver's row says Paused") {
            inc($0)["state"].string == "paused" && rows($0).contains { ($0["line"].string ?? "") == "Paused — waiting for ANNA-MBP" }
        }
        #expect(try await anna.app.element(identifier: "superdrop.status:\(officeID)")?.text == "Paused — waiting for OFFICE-PC")
        #expect(try await office.app.element(identifier: "superdrop.incoming-status:\(annaID)")?.text == "Paused — waiting for ANNA-MBP")
    }

    // MARK: 1. the line breaks and comes back

    @Test("The line breaks at about 45 %: both rows and the map say Paused, the bar stays where it was, nothing that arrived is removed; the line comes back and it continues with no second question and the file is identical")
    func aCutLineContinues() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net, a: ["SE_COPY_THROTTLE_MS": "200"])
        do {
            let made = try Self.big(anna)
            try await Self.startAndAccept(anna, office, path: made.path, size: 6_000_000, fraction: 0.4)
            _ = try await anna.app.command("superdrop.test.cut-line")
            try await Self.bothPaused(anna, office)
            let held = try await office.app.state()
            let before = Self.inc(held)["bytes"].int ?? 0
            #expect(before > 2_000_000 && before < 6_000_000)
            // the bar stays; Cancel is still there; nothing shows under the real name and the working folder holds what arrived
            let row = try #require(Self.rows(held).first)
            #expect((row["fraction"].double ?? 0) > 0.3 && (row["fraction"].double ?? 1) < 0.9)
            #expect(row["paused"].string == "waiting")
            #expect(try await office.app.element(identifier: "superdrop.cancel-incoming:\(anna.id())") != nil)
            #expect(office.downloadsListing().contains { $0.hasPrefix(".se-") }, "\(office.downloadsListing())")
            #expect(!office.downloadsListing().contains("Report.bin"))
            // a pause is not "running": the ring is visible but does not spin
            #expect(held.feature("transfers")["buttons"][0]["spinning"].bool != true)
            // the pictures: the receiver's row and map while paused
            try await office.app.screenshot("NB6-paused")
            try await office.app.click(identifier: "toolbar.transfers.progress")
            try await office.app.waitUntil("the popover") { $0.feature("transfers")["popoverShown"].bool == true }
            try await office.app.screenshot("NB6-paused-row", target: "transfers")

            // the cable is back (and the network says so)
            let kicks = try await anna.sd()["resume"]["kicks"].int ?? 0
            _ = try await anna.app.command("superdrop.test.restore-line")
            _ = try await anna.app.command("superdrop.test.network-change")
            #expect(try await anna.sd()["resume"]["kicks"].int ?? 0 > kicks)
            try await office.app.waitUntil(timeout: 90, "saved") { Self.inc($0)["state"].string == "saved" }
            try await anna.app.waitUntil(timeout: 30, "sent") { Self.out($0)["state"].string == "sent" }
            #expect(try await office.sd()["incoming"].array.count == 1, "no second question")
            #expect(try await office.sd()["questionsShown"].int ?? 0 <= 1)
            #expect(try await office.sd()["resume"]["resumes"].int == 1)
            #expect(SuperDropSendTests.sha256(ofFileAt: office.home.path("Downloads/Report.bin")) == made.sha)
            #expect(SuperDropSendTests.isClean(office.downloadsListing(), except: ["Report.bin"]), "\(office.downloadsListing())")
            // the bar never went back: what the receiver held was counted as sent
            #expect((try await anna.sd()["outgoing"][0]["bytes"].int ?? 0) >= 6_000_000 - 1)
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    @Test("The dark picture of a paused transfer on the receiving map")
    func pausedDark() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net, a: ["SE_COPY_THROTTLE_MS": "200"], appearance: .dark)
        do {
            let made = try Self.big(anna, bytes: 4_000_000)
            try await Self.startAndAccept(anna, office, path: made.path, size: 4_000_000, fraction: 0.4)
            _ = try await anna.app.command("superdrop.test.cut-line")
            try await Self.bothPaused(anna, office)
            try await office.app.screenshot("NB6-paused-dark")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: 2. either app quit and started again

    @Test("The receiving app quits mid-transfer (⌘Q is a pause) and starts again under a new port: the sender finds it by its ID and the file continues, without a question")
    func receiverRestarts() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net, a: ["SE_COPY_THROTTLE_MS": "200"])
        var office2: Computer?
        do {
            let made = try Self.big(anna)
            try await Self.startAndAccept(anna, office, path: made.path, size: 6_000_000, fraction: 0.4)
            let officeID = try await office.id()
            let annaID = try await anna.id()
            await office.app.quit()
            try await anna.app.waitUntil(timeout: 30, "the sender is paused") { Self.out($0)["state"].string == "paused" }
            #expect(office.downloadsListing().contains { $0.hasPrefix(".se-") }, "the working folder stays: \(office.downloadsListing())")
            let again = try await Self.relaunch(office, net)
            office2 = again
            #expect(try await again.id() == officeID, "the same computer")
            try await Self.waitForPeer(anna, officeID)
            try await Self.waitForPeer(again, annaID)
            // the restarted receiver shows the transfer as paused before the sender is back, then continues
            try await again.app.waitUntil(timeout: 90, "saved") { Self.inc($0)["state"].string == "saved" }
            try await anna.app.waitUntil(timeout: 30, "sent") { Self.out($0)["state"].string == "sent" }
            #expect(try await again.sd()["incoming"].array.count == 1)
            #expect(SuperDropSendTests.sha256(ofFileAt: again.home.path("Downloads/Report.bin")) == made.sha)
            #expect(SuperDropSendTests.isClean(again.downloadsListing(), except: ["Report.bin"]), "\(again.downloadsListing())")
        } catch {
            await anna.app.quit(); await office.app.quit(); await office2?.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
        await office2?.app.quit()
    }

    @Test("The sending app quits mid-transfer and starts again: it picks the paused send up by itself and the receiver continues")
    func senderRestarts() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net, a: ["SE_COPY_THROTTLE_MS": "200"])
        var anna2: Computer?
        do {
            let made = try Self.big(anna)
            try await Self.startAndAccept(anna, office, path: made.path, size: 6_000_000, fraction: 0.4)
            let officeID = try await office.id()
            await anna.app.quit()
            try await office.app.waitUntil(timeout: 30, "the receiver is paused") { Self.inc($0)["state"].string == "paused" }
            let again = try await Self.relaunch(anna, net, env: ["SE_COPY_THROTTLE_MS": "200"])
            anna2 = again
            try await Self.waitForPeer(again, officeID)
            try await again.app.waitUntil(timeout: 20, "the sender has its paused send back") { sd in
                Self.sdState(sd)["outgoing"].array.count == 1
            }
            try await office.app.waitUntil(timeout: 90, "saved") { Self.inc($0)["state"].string == "saved" }
            try await again.app.waitUntil(timeout: 30, "sent") { Self.out($0)["state"].string == "sent" }
            #expect(try await office.sd()["incoming"].array.count == 1, "no second question")
            #expect(SuperDropSendTests.sha256(ofFileAt: office.home.path("Downloads/Report.bin")) == made.sha)
        } catch {
            await anna.app.quit(); await office.app.quit(); await anna2?.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
        await anna2?.app.quit()
    }

    // MARK: 3. sleep and wake, network change

    @Test("After a sleep and wake, and after the network changed, the paused send looks for the computer again and continues")
    func wakeAndNetwork() async throws {
        for event in ["superdrop.test.wake", "superdrop.test.network-change"] {
            var net = try Net()
            defer { net.delete() }
            let (anna, office) = try await SuperDropSendTests.pair(&net, a: ["SE_COPY_THROTTLE_MS": "200"])
            do {
                let made = try Self.big(anna, bytes: 4_000_000)
                try await Self.startAndAccept(anna, office, path: made.path, size: 4_000_000, fraction: 0.4)
                _ = try await anna.app.command("superdrop.test.cut-line")
                try await Self.bothPaused(anna, office)
                let kicks = try await anna.sd()["resume"]["kicks"].int ?? 0
                _ = try await anna.app.command("superdrop.test.restore-line")
                _ = try await anna.app.command(event)
                try await anna.app.waitUntil(timeout: 5, "\(event) was heard") { Self.sdState($0)["resume"]["kicks"].int ?? 0 > kicks }
                try await office.app.waitUntil(timeout: 60, "saved after \(event)") { Self.inc($0)["state"].string == "saved" }
                #expect(SuperDropSendTests.sha256(ofFileAt: office.home.path("Downloads/Report.bin")) == made.sha)
                #expect(try await office.sd()["incoming"].array.count == 1)
            } catch {
                await anna.app.quit(); await office.app.quit()
                throw error
            }
            await anna.app.quit()
            await office.app.quit()
        }
    }

    // MARK: 4. a file that changed while the line was away

    @Test("A file of the set changed while paused: only that file starts over, the others keep what they have, the finished one is not sent again")
    func aChangedFileStartsOver() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net, a: ["SE_COPY_THROTTLE_MS": "200"])
        do {
            let folder = anna.home.path("Documents/Set")
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            for name in ["a.bin", "b.bin", "c.bin"] { _ = try SuperDropSendTests.makeFile(in: folder, name: name, bytes: 2_000_000) }
            let officeID = try await office.id()
            let answer = anna.userData.appendingPathComponent("e2e-superdrop-pick.json")
            try JSONSerialization.data(withJSONObject: ["path": folder]).write(to: answer)
            try await anna.app.click(identifier: "superdrop.peer:\(officeID)")
            try await anna.app.click(identifier: "superdrop.send:\(officeID)")
            try await office.app.waitUntil(timeout: 15, "asked") { Self.inc($0)["state"].string == "asking" }
            _ = try await office.app.command("superdrop.test.accept")
            // a is whole, b is in progress
            try await office.app.waitUntil(timeout: 60, "into b") { (Self.inc($0)["bytes"].int ?? 0) > 2_800_000 }
            _ = try await anna.app.command("superdrop.test.cut-line")
            try await Self.bothPaused(anna, office)
            // b is rewritten while the line is away (another size)
            _ = try SuperDropSendTests.makeFile(in: folder, name: "b.bin", bytes: 2_300_000)
            _ = try await anna.app.command("superdrop.test.restore-line")
            _ = try await anna.app.command("superdrop.test.network-change")
            try await office.app.waitUntil(timeout: 90, "saved") { Self.inc($0)["state"].string == "saved" }
            #expect(Many.digestTree(office.home.path("Downloads/Set")) == Many.digestTree(folder))
            #expect(try await office.sd()["incoming"].array.count == 1, "no second question")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: 5. 24 hours (shortened by the e2e seam)

    @Test("After the contact limit both sides say No contact with NAME for 24 hours; Try again waits for another round; Remove on the receiver deletes what it holds and the sender gives up")
    func noContact() async throws {
        var net = try Net()
        defer { net.delete() }
        let limit = ["SE_SUPERDROP_CONTACT_LIMIT_MS": "6000"]
        let (anna, office) = try await SuperDropSendTests.pair(&net, a: limit.merging(["SE_COPY_THROTTLE_MS": "200"]) { $1 }, b: limit)
        do {
            let made = try Self.big(anna)
            let annaID = try await anna.id()
            let officeID = try await office.id()
            try await Self.startAndAccept(anna, office, path: made.path, size: 6_000_000, fraction: 0.4)
            _ = try await anna.app.command("superdrop.test.cut-line")
            try await anna.app.waitUntil(timeout: 30, "the sender says No contact") {
                Self.out($0)["state"].string == "noContact" && Self.rows($0).contains { ($0["line"].string ?? "") == "No contact with OFFICE-PC for 24 hours" }
            }
            try await office.app.waitUntil(timeout: 30, "the receiver says No contact") {
                Self.inc($0)["state"].string == "noContact" && Self.rows($0).contains { ($0["line"].string ?? "") == "No contact with ANNA-MBP for 24 hours" }
            }
            #expect(try await office.app.element(identifier: "superdrop.try-again:\(annaID)") != nil)
            #expect(try await anna.app.element(identifier: "superdrop.try-again:\(officeID)") != nil)
            try await office.app.screenshot("NB6-no-contact")
            #expect(office.downloadsListing().contains { $0.hasPrefix(".se-") }, "it still holds what arrived")

            // Try again on the receiver: it waits for another round, and says so
            try await office.app.click(identifier: "superdrop.try-again:\(annaID)")
            try await office.app.waitUntil(timeout: 5, "waits again") { Self.inc($0)["state"].string == "paused" }
            try await office.app.waitUntil(timeout: 30, "and runs out again") { Self.inc($0)["state"].string == "noContact" }

            // Remove: the receiver deletes what it holds; when the cable is back the sender is told it is gone and ends it
            try await office.app.click(identifier: "superdrop.cancel-incoming:\(annaID)")
            try await office.app.waitUntil(timeout: 10, "gone") { Self.sdState($0)["incoming"].array.allSatisfy { $0["state"].string != "noContact" } }
            #expect(office.downloadsListing().isEmpty, "\(office.downloadsListing())")
            _ = try await anna.app.command("superdrop.test.restore-line")
            try await anna.app.click(identifier: "superdrop.try-again:\(officeID)")
            try await anna.app.waitUntil(timeout: 40, "the sender gives up") {
                Self.sdState($0)["outgoing"].array.allSatisfy { $0["paused"].bool != true } && Self.rows($0).isEmpty
            }
            #expect(office.downloadsListing().isEmpty, "nothing came back: \(office.downloadsListing())")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    @Test("Try again after the contact limit and a returning line: the transfer continues")
    func tryAgainContinues() async throws {
        var net = try Net()
        defer { net.delete() }
        let limit = ["SE_SUPERDROP_CONTACT_LIMIT_MS": "6000"]
        let (anna, office) = try await SuperDropSendTests.pair(&net, a: limit.merging(["SE_COPY_THROTTLE_MS": "200"]) { $1 }, b: limit)
        do {
            let made = try Self.big(anna, bytes: 4_000_000)
            let annaID = try await anna.id()
            let officeID = try await office.id()
            try await Self.startAndAccept(anna, office, path: made.path, size: 4_000_000, fraction: 0.4)
            _ = try await anna.app.command("superdrop.test.cut-line")
            try await anna.app.waitUntil(timeout: 30, "No contact on the sender") { Self.out($0)["state"].string == "noContact" }
            try await office.app.waitUntil(timeout: 30, "No contact on the receiver") { Self.inc($0)["state"].string == "noContact" }
            _ = try await anna.app.command("superdrop.test.restore-line")
            try await anna.app.click(identifier: "superdrop.try-again:\(officeID)")
            try await office.app.click(identifier: "superdrop.try-again:\(annaID)")
            try await office.app.waitUntil(timeout: 60, "saved") { Self.inc($0)["state"].string == "saved" }
            #expect(SuperDropSendTests.sha256(ofFileAt: office.home.path("Downloads/Report.bin")) == made.sha)
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: 6. only the same computer

    @Test("A different computer that asks to continue the transfer is answered as if it did not exist and nothing is written; the real sender continues after")
    func anImpostorGetsNothing() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net, a: ["SE_COPY_THROTTLE_MS": "200"])
        var mallory: Computer?
        do {
            let made = try Self.big(anna)
            try await Self.startAndAccept(anna, office, path: made.path, size: 6_000_000, fraction: 0.4)
            _ = try await anna.app.command("superdrop.test.cut-line")
            try await Self.bothPaused(anna, office)
            let before = try await office.app.state()
            let heldBytes = Self.inc(before)["bytes"].int ?? 0
            // another computer takes Anna's record (the transfer's ID) and asks the receiver to continue it
            let m = try await net.launch("MALLORY-PC")
            mallory = m
            try await m.openMap()
            let officeID = try await office.id()
            try await Self.waitForPeer(m, officeID)
            let record = anna.userData.appendingPathComponent("superdrop/outgoing")
            let files = try FileManager.default.contentsOfDirectory(atPath: record.path).filter { $0.hasSuffix(".json") }
            #expect(files.count == 1)
            let target = m.userData.appendingPathComponent("superdrop/outgoing")
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: record.appendingPathComponent(files[0]), to: target.appendingPathComponent(files[0]))
            await m.app.quit()
            let m2 = try await Self.relaunch(m, net)
            mallory = m2
            try await Self.waitForPeer(m2, officeID)
            // it tries, is told "unknown" and gives up; the receiver wrote nothing and stays paused for its real sender
            try await m2.app.waitUntil(timeout: 40, "the impostor's attempt ends") { state in
                Self.sdState(state)["resume"]["reconnects"].int ?? 0 >= 1 && Self.sdState(state)["outgoing"].array.allSatisfy { $0["state"].string != "sending" }
            }
            let after = try await office.app.state()
            #expect(Self.inc(after)["state"].string == "paused")
            #expect((Self.inc(after)["bytes"].int ?? 0) == heldBytes, "nothing was written")
            #expect(!office.downloadsListing().contains("Report.bin"))
            // the real owner still continues
            _ = try await anna.app.command("superdrop.test.restore-line")
            _ = try await anna.app.command("superdrop.test.network-change")
            try await office.app.waitUntil(timeout: 90, "saved") { Self.inc($0)["state"].string == "saved" }
            #expect(SuperDropSendTests.sha256(ofFileAt: office.home.path("Downloads/Report.bin")) == made.sha)
        } catch {
            await anna.app.quit(); await office.app.quit(); await mallory?.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
        await mallory?.app.quit()
    }
}
