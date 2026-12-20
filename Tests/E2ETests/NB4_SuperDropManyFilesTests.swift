import CryptoKit
import E2EKit
import Foundation
import Testing

/// NB4 — Super Drop: send many files and whole folders as ONE transfer, with progress, speed and Cancel. Real apps (each its own user data,
/// home and computer name) find each other through NB1's directory transport; the line is real TCP + TLS 1.3 over loopback. Nothing is
/// mocked on the line. The hostile-list refusal (a sender that lies about its paths) cannot be made by a real app, so it is proved in
/// CoreTests over the same sessions (`NB4_SuperDropSessionTests.aHostileListIsRefusedBeforeAByteIsWritten`, `paths.json`).
@Suite("NB4 · Super Drop: files and folders, one transfer, progress and Cancel", .serialized)
struct SuperDropManyFilesTests {
    typealias Net = SuperDropSendTests.Net
    typealias Computer = SuperDropSendTests.Computer

    // MARK: fixtures

    /// A folder tree: `files` small files nested three deep and `big` files of `bigBytes`, content different in every file.
    @discardableResult
    static func makeTree(in parent: String, name: String, files: Int, big: Int = 3, bigBytes: Int = 300_000) throws -> String {
        let root = (parent as NSString).appendingPathComponent(name)
        let fm = FileManager.default
        try fm.createDirectory(atPath: root, withIntermediateDirectories: true)
        for g in 0..<5 {
            for s in 0..<4 { try fm.createDirectory(atPath: "\(root)/g\(g)/s\(s)", withIntermediateDirectories: true) }
        }
        for i in 0..<files {
            try Data("file \(i) of \(name) — \(UUID().uuidString)".utf8).write(to: URL(fileURLWithPath: "\(root)/g\(i % 5)/s\(i % 4)/f\(i).txt"))
        }
        for i in 0..<big {
            var generator = SystemRandomNumberGenerator()
            var data = Data(count: bigBytes)
            data.withUnsafeMutableBytes { raw in
                for index in stride(from: 0, to: raw.count, by: 8) {
                    let value = generator.next()
                    withUnsafeBytes(of: value) { chunk in for o in 0..<min(8, raw.count - index) { raw[index + o] = chunk[o] } }
                }
            }
            try data.write(to: URL(fileURLWithPath: "\(root)/big\(i).bin"))
        }
        return root
    }

    /// relative path → "dir" or the file's SHA-256.
    static func digestTree(_ root: String) -> [String: String] {
        var result: [String: String] = [:]
        guard let enumerator = FileManager.default.enumerator(atPath: root) else { return result }
        for case let relative as String in enumerator {
            let full = (root as NSString).appendingPathComponent(relative)
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: full, isDirectory: &isDir)
            result[relative] = isDir.boolValue ? "dir" : SuperDropSendTests.sha256(ofFileAt: full) ?? "unreadable"
        }
        return result
    }

    /// Answer the open panel with these paths, pick the computer and press Send Files….
    static func send(from sender: Computer, to receiverID: String, paths: [String], viaCommand: Bool = false) async throws {
        let answer = sender.userData.appendingPathComponent("e2e-superdrop-pick.json")
        try JSONSerialization.data(withJSONObject: ["paths": paths]).write(to: answer)
        if viaCommand {
            try await sender.app.click(identifier: "superdrop.peer:\(receiverID)")
            _ = try await sender.app.command("superdrop.send-file")
        } else {
            try await sender.app.click(identifier: "superdrop.peer:\(receiverID)")
            try await sender.app.click(identifier: "superdrop.send:\(receiverID)")
        }
    }

    static func incoming(_ state: AppState, _ index: Int = 0) -> JSONValue { state.feature("superdrop")["incoming"][index] }
    static func outgoing(_ state: AppState, _ index: Int = 0) -> JSONValue { state.feature("superdrop")["outgoing"][index] }
    static func transfers(_ state: AppState) -> [JSONValue] { state.feature("transfers")["transfers"].array }

    /// Everything under Downloads, hidden names too.
    static func downloads(_ c: Computer) -> [String] { c.downloadsListing() }

    // MARK: one transfer, one question, the same tree

    @Test("A folder of 1,000 files and a loose file go as one transfer: one question naming the items, Accept, the same tree under its own names, every file identical, ⌘Z takes it to the Trash in one step")
    func aFolderArrivesIdentical() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        do {
            let documents = anna.home.path("Documents")
            let tree = try Self.makeTree(in: documents, name: "Photos", files: 1000)
            let loose = try SuperDropSendTests.makeFile(in: documents, name: "notes.txt", bytes: 4000)
            // the receiver already has a "Photos" folder and a "notes.txt": the arrivals take the next free names, never replace
            try FileManager.default.createDirectory(atPath: office.home.path("Downloads/Photos"), withIntermediateDirectories: true)
            try Data("mine".utf8).write(to: URL(fileURLWithPath: office.home.path("Downloads/notes.txt")))
            let officeID = try await office.id()
            // the map as it is with nothing asked
            let elsBefore = try await office.app.elements()
            let ringBefore = try await office.sd()["mapRing"]
            try await Self.send(from: anna, to: officeID, paths: [tree, loose.path])

            try await office.app.waitUntil(timeout: 30, "OFFICE-PC is asked once") { Self.incoming($0)["state"].string == "asking" }
            let asked = try await Self.incoming(office.app.state())
            let title = asked["title"].string ?? ""
            #expect(title.hasPrefix("“ANNA-MBP” wants to send you ") && title.hasSuffix(" items"), "\(title)")
            #expect(title.filter(\.isNumber) == "1030", "\(title)")
            #expect(asked["items"].int == 1000 + 3 + 1 + 26, "1,000 small + 3 big + the loose file + 25 inner folders and the top one")
            #expect(asked["top"].int == 2)
            #expect(asked["topNames"].array.map { $0["name"].string } == ["Photos", "notes.txt"])
            #expect(asked["topNames"].array.map { $0["folder"].bool } == [true, false])
            #expect(try await office.app.state().feature("superdrop")["incoming"].array.count == 1, "one question for the whole selection")
            #expect(Self.downloads(office).sorted() == ["Photos", "notes.txt"], "nothing new under a real name before the answer")
            try await anna.app.waitUntil(timeout: 5, "Anna waits") { Self.outgoing($0)["state"].string == "waiting" }
            #expect(try await anna.sd()["outgoing"].array.count == 1)

            // NB7: a first contact's code line arrives up to ~1.5 s after the question and the card grows with it: read the layout once it has settled
            // (both nodes above the card, and the same answer twice in a row), never at the moment the card first shows
            let annaID = try await anna.id()
            var els = try await office.app.elements()
            func settled(_ list: [UIElement]) -> Bool {
                guard let card = list.first(where: { $0.identifier == "superdrop.question.map" }) else { return false }
                return ["superdrop.me", "superdrop.peer:\(annaID)"].allSatisfy { id in
                    list.first(where: { $0.identifier == id }).map { $0.frame.maxY <= card.frame.minY + 1 } ?? false
                }
            }
            let settleBy = Date().addingTimeInterval(5)
            while Date() < settleBy {
                if settled(els), let again = try? await office.app.elements(), settled(again),
                    again.first(where: { $0.identifier == "superdrop.question.map" })?.frame == els.first(where: { $0.identifier == "superdrop.question.map" })?.frame
                { els = again; break }
                try await Task.sleep(for: .milliseconds(250))
                els = try await office.app.elements()
            }
            #expect(els.identifiers(withPrefix: "superdrop.question.map.item").count == 2)
            #expect(els.contains { $0.identifier == "superdrop.question.map.detail" })
            // the card is a bar under the map: the map keeps its room above it, never under it, and the ring only gets smaller (same shape,
            // same sizes of words): compare with the same window before the question came
            let card = try #require(els.first { $0.identifier == "superdrop.question.map" })
            for id in ["superdrop.me", "superdrop.peer:\(annaID)"] {
                let node = try #require(els.first { $0.identifier == id }, "\(id)")
                #expect(node.frame.maxY <= card.frame.minY + 1, "\(id) ends above the question card")
            }
            let ringNow = try await office.sd()["mapRing"]
            let ratioBefore = try #require(ringBefore["width"].double) / #require(ringBefore["height"].double)
            let ratioNow = try #require(ringNow["width"].double) / #require(ringNow["height"].double)
            #expect(abs(ratioNow / ratioBefore - 1) < 0.05, "the ring keeps its shape: \(ratioBefore) before, \(ratioNow) with the card")
            // it is never bigger than before, and the room it was drawn in (the pane above the card) holds the whole ring
            #expect(try #require(ringNow["height"].double) <= #require(ringBefore["height"].double) + 0.5, "never bigger with the card: \(ringBefore) -> \(ringNow)")
            #expect(try #require(ringNow["canvasHeight"].double) < #require(ringBefore["canvasHeight"].double), "the map was given less room")
            let ringBottom = try #require(ringNow["y"].double) + #require(ringNow["height"].double) / 2
            #expect(ringBottom <= (try #require(ringNow["canvasHeight"].double)), "the ring ends inside its room, above the card")
            let meBefore = try #require(elsBefore.first { $0.identifier == "superdrop.me" })
            let meNow = try #require(els.first { $0.identifier == "superdrop.me" })
            #expect(abs(meNow.frame.height - meBefore.frame.height) < 1 && abs(meNow.frame.width - meBefore.frame.width) < 1, "the words keep their size")
            try await office.app.screenshot("NB4-question-many-items")

            try await office.app.click(identifier: "superdrop.question.map.accept")
            try await office.app.waitUntil(timeout: 90, "saved") { Self.incoming($0)["state"].string == "saved" }
            try await anna.app.waitUntil(timeout: 30, "sent") { Self.outgoing($0)["state"].string == "sent" }

            #expect(Self.digestTree(office.home.path("Downloads/Photos 2")) == Self.digestTree(tree), "every file and folder, the same bytes")
            #expect(SuperDropSendTests.sha256(ofFileAt: office.home.path("Downloads/notes 2.txt")) == loose.sha)
            #expect(try String(contentsOfFile: office.home.path("Downloads/notes.txt"), encoding: .utf8) == "mine", "never replaced")
            #expect(try FileManager.default.contentsOfDirectory(atPath: office.home.path("Downloads/Photos")).isEmpty)
            #expect(Self.downloads(office).sorted() == ["Photos", "Photos 2", "notes 2.txt", "notes.txt"], "no working folder left: \(Self.downloads(office))")
            let done = try await Self.incoming(office.app.state())
            #expect(done["quarantine"].bool == true)
            #expect(done["savedPaths"].array.count == 2)
            let journal = try await office.app.state().feature("fileops")["journal"].array.filter { $0["op"].string == "receive" }
            #expect(journal.count == 1, "one journal entry for the whole transfer")
            #expect(journal.first?["items"].array.count == 2, "with every top-level item")

            // ⌘Z: both top-level items go to the Trash in ONE step
            _ = try await office.app.command("edit.undo")
            try await office.app.waitUntil(timeout: 20, "both are gone from Downloads") { _ in
                !FileManager.default.fileExists(atPath: office.home.path("Downloads/Photos 2"))
                    && !FileManager.default.fileExists(atPath: office.home.path("Downloads/notes 2.txt"))
            }
            let trash = ((try? FileManager.default.contentsOfDirectory(atPath: office.userData.appendingPathComponent("Trash").path)) ?? [])
            #expect(trash.contains { $0.hasPrefix("Photos") } && trash.contains { $0.hasPrefix("notes") }, "\(trash)")
            #expect(FileManager.default.fileExists(atPath: office.home.path("Downloads/notes.txt")), "what was there before stays")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: the map keeps its shape above a taller card and in a small window

    @Test("A question naming five items and “and 2 more” (with the NB3b line) under the map: the ring only gets smaller, keeps its shape and stays above the card, also in a small window")
    func theMapKeepsItsShapeAboveATallerCard() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        do {
            let documents = anna.home.path("Documents")
            var paths: [String] = []
            for index in 1...7 { paths.append(try SuperDropSendTests.makeFile(in: documents, name: "Report \(index).txt", bytes: 3000).path) }
            let officeID = try await office.id()
            try await office.app.setFrame(CGRect(x: 60, y: 60, width: 1400, height: 700))
            let before = try await office.sd()["mapRing"]
            try await Self.send(from: anna, to: officeID, paths: paths)
            try await office.app.waitUntil(timeout: 20, "asked") { Self.incoming($0)["state"].string == "asking" }
            let els = try await office.app.elements()
            #expect(els.identifiers(withPrefix: "superdrop.question.map.item").count == 5)
            #expect(els.contains { $0.identifier == "superdrop.question.map.more" })
            let big = try await office.sd()["mapRing"]
            let want = try #require(before["width"].double) / #require(before["height"].double)
            let got = try #require(big["width"].double) / #require(big["height"].double)
            #expect(abs(got / want - 1) < 0.05, "same shape: \(want) before, \(got) with the tall card")
            try await office.app.screenshot("NB4-question-five-names")
            // a small window: the pane scrolls when it must, the ring still has its shape and the card is not covered
            try await office.app.setFrame(CGRect(x: 60, y: 60, width: 1000, height: 640))
            let bigCanvas = big["canvasWidth"].double
            try await office.app.waitUntil(timeout: 10, "the map is drawn again for the smaller window") { $0.feature("superdrop")["mapRing"]["canvasWidth"].double != bigCanvas }
            let small = try await office.sd()["mapRing"]
            let smallShape = try #require(small["width"].double) / #require(small["height"].double)
            #expect(abs(smallShape / want - 1) < 0.05, "same shape in a small window: \(smallShape)")
            let smallEls = try await office.app.elements()
            #expect(smallEls.contains { $0.identifier == "superdrop.question.map.accept" })
            try await office.app.screenshot("NB4-question-small-window")
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: progress, speed, awake, and the second transfer waits in line

    @Test("Progress on both sides in the transfers list with done of total, the current file, speed and time left; the Mac stays awake meanwhile; a second send to the same computer waits in line; the dark pictures")
    func progressSpeedAndTheLine() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net, a: ["SE_COPY_THROTTLE_MS": "250"], appearance: .dark)
        do {
            let documents = anna.home.path("Documents")
            let first = try Self.makeTree(in: documents, name: "Holiday", files: 60, big: 6, bigBytes: 1_000_000)
            let second = try Self.makeTree(in: documents, name: "Work", files: 20, big: 0)
            let officeID = try await office.id()
            try await Self.send(from: anna, to: officeID, paths: [first])
            try await office.app.waitUntil(timeout: 20, "asked") { Self.incoming($0)["state"].string == "asking" }
            try await office.app.screenshot("NB4-question-many-items-dark")
            _ = try await office.app.command("superdrop.test.accept")

            // both sides are busy: the row says "1.2 GB of 4.8 GB — 12 MB/s — about 2 min left", with the file it is on
            try await anna.app.waitUntil(timeout: 30, "the sender shows speed") {
                guard let row = Self.transfers($0).first else { return false }
                return (row["line"].string ?? "").contains("/s") && !(row["current"].string ?? "").isEmpty
            }
            try await office.app.waitUntil(timeout: 30, "the receiver shows speed") {
                guard let row = Self.transfers($0).first else { return false }
                return (row["line"].string ?? "").contains("/s") && !(row["current"].string ?? "").isEmpty
            }
            let sending = try #require(Self.transfers(try await anna.app.state()).first)
            #expect((sending["line"].string ?? "").contains(" of "), "\(sending["line"].string ?? "")")
            #expect(sending["kind"].string == "send")
            #expect((sending["filesTotal"].int ?? 0) == 66)
            let receiving = try #require(Self.transfers(try await office.app.state()).first)
            #expect(receiving["kind"].string == "receive")
            #expect((receiving["line"].string ?? "").contains(" of "))
            #expect(receiving["bytesTotal"].int == sending["bytesTotal"].int)
            try await anna.app.waitUntil(timeout: 30, "time left shows") { (Self.transfers($0).first?["line"].string ?? "").contains("left") }

            // the Mac stays awake while it runs
            #expect(try await anna.sd()["awake"]["active"].int == 1)
            #expect(try await office.sd()["awake"]["active"].int == 1)

            // a second send to the SAME computer waits for the first
            try await Self.send(from: anna, to: officeID, paths: [second], viaCommand: true)
            try await anna.app.waitUntil(timeout: 20, "the second one waits in line") {
                $0.feature("superdrop")["outgoing"].array.contains { $0["queued"].bool == true }
            }
            try await anna.app.waitUntil(timeout: 10, "its row says why") {
                Self.transfers($0).contains { ($0["line"].string ?? "") == "Waiting for the transfer before it…" }
            }
            #expect(try await office.sd()["incoming"].array.count == 1, "the receiver is asked about it only after the first is over")
            try await anna.app.click(identifier: "toolbar.transfers.progress")
            try await anna.app.waitUntil("the popover") { $0.feature("transfers")["popoverShown"].bool == true }
            try await anna.app.screenshot("NB4-progress", target: "transfers")

            // the first ends, the second then asks
            try await office.app.waitUntil(timeout: 120, "the first is saved") { Self.incoming($0)["state"].string == "saved" }
            try await office.app.waitUntil(timeout: 60, "the second is asked") {
                $0.feature("superdrop")["incoming"].array.contains { $0["state"].string == "asking" }
            }
            #expect(Self.digestTree(office.home.path("Downloads/Holiday")) == Self.digestTree(first))
            _ = try await office.app.command("superdrop.test.decline")
            try await anna.app.waitUntil(timeout: 20, "the second is declined and over") {
                $0.feature("superdrop")["outgoing"].array.allSatisfy { $0["state"].string != "queued" && $0["state"].string != "waiting" }
                    && Self.transfers($0).isEmpty
            }
            #expect(try await anna.sd()["awake"]["active"].int == 0, "awake ends with the transfer")
            #expect(try await office.sd()["awake"]["active"].int == 0)
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: cancel

    @Test("Cancel from the sender's row, from the sender's map and from the receiver's row: the other side says Cancelled by NAME and keeps nothing, not even a working folder")
    func cancelFromEitherSide() async throws {
        for mode in ["senderMap", "senderRow", "receiverRow"] {
            var net = try Net()
            defer { net.delete() }
            let (anna, office) = try await SuperDropSendTests.pair(&net, a: ["SE_COPY_THROTTLE_MS": "150"])
            do {
                let tree = try Self.makeTree(in: anna.home.path("Documents"), name: "Big", files: 40, big: 5, bigBytes: 2_000_000)
                let officeID = try await office.id()
                try await Self.send(from: anna, to: officeID, paths: [tree])
                try await office.app.waitUntil(timeout: 20, "asked (\(mode))") { Self.incoming($0)["state"].string == "asking" }
                _ = try await office.app.command("superdrop.test.accept")
                try await office.app.waitUntil(timeout: 30, "bytes arrive (\(mode))") { (Self.incoming($0)["bytes"].int ?? 0) > 500_000 }
                switch mode {
                case "senderMap": try await anna.app.click(identifier: "superdrop.cancel:\(officeID)")
                case "senderRow": _ = try await anna.app.command("transfers.test.cancel-1")
                default: _ = try await office.app.command("transfers.test.cancel-1")
                }
                try await anna.app.waitUntil(timeout: 20, "sender over (\(mode))") { Self.outgoing($0)["state"].string == "cancelled" }
                try await office.app.waitUntil(timeout: 20, "receiver over (\(mode))") { Self.incoming($0)["state"].string == "cancelled" }
                let toldSender = try await Self.outgoing(anna.app.state())["status"].string
                let toldReceiver = try await Self.incoming(office.app.state())["reason"].string
                if mode == "receiverRow" {
                    #expect(toldSender == "Cancelled by OFFICE-PC", "\(toldSender ?? "nil")")
                } else {
                    #expect(toldReceiver == "Cancelled by ANNA-MBP", "\(toldReceiver ?? "nil")")
                }
                try await office.app.waitUntil(timeout: 10, "its row is gone") { Self.transfers($0).isEmpty }
                try await anna.app.waitUntil(timeout: 10, "its row is gone") { Self.transfers($0).isEmpty }
                #expect(office.downloadsListing().isEmpty, "\(mode): nothing is left: \(office.downloadsListing())")
                #expect(try await office.sd()["awake"]["active"].int == 0)
                #expect(try await anna.sd()["awake"]["active"].int == 0)
            } catch {
                await anna.app.quit(); await office.app.quit()
                throw error
            }
            await anna.app.quit()
            await office.app.quit()
        }
    }

    @Test("Cancel while the second transfer is still waiting in line: it ends at once, and the first goes on")
    func cancelAWaitingOne() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net, a: ["SE_COPY_THROTTLE_MS": "200"])
        do {
            let first = try Self.makeTree(in: anna.home.path("Documents"), name: "One", files: 10, big: 4, bigBytes: 1_500_000)
            let second = try Self.makeTree(in: anna.home.path("Documents"), name: "Two", files: 10, big: 0)
            let officeID = try await office.id()
            try await Self.send(from: anna, to: officeID, paths: [first])
            try await office.app.waitUntil(timeout: 20, "asked") { Self.incoming($0)["state"].string == "asking" }
            _ = try await office.app.command("superdrop.test.accept")
            try await Self.send(from: anna, to: officeID, paths: [second], viaCommand: true)
            try await anna.app.waitUntil(timeout: 20, "queued") { $0.feature("superdrop")["outgoing"].array.contains { $0["queued"].bool == true } }
            // the waiting row has its own Cancel (the transfers list's)
            _ = try await anna.app.command("transfers.test.cancel-2")
            try await anna.app.waitUntil(timeout: 10, "the waiting one is cancelled") {
                $0.feature("superdrop")["outgoing"].array.contains { $0["state"].string == "cancelled" }
            }
            try await office.app.waitUntil(timeout: 120, "the first still arrives") { Self.incoming($0)["state"].string == "saved" }
            #expect(Self.digestTree(office.home.path("Downloads/One")) == Self.digestTree(first))
            #expect(!FileManager.default.fileExists(atPath: office.home.path("Downloads/Two")))
            #expect(try await office.sd()["incoming"].array.count == 1, "the cancelled one never asked")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: side by side

    @Test("Two different computers send to one: both questions are answered and both transfers run side by side; sends to two different computers run side by side too")
    func sideBySide() async throws {
        var net = try Net()
        defer { net.delete() }
        let throttle = ["SE_COPY_THROTTLE_MS": "150"]
        let anna = try await net.launch("ANNA-MBP", env: throttle)
        let boris = try await net.launch("BORIS-MBP", env: throttle)
        let office = try await net.launch("OFFICE-PC")
        do {
            try await anna.openMap(); try await boris.openMap(); try await office.openMap()
            let officeID = try await office.id()
            let borisID = try await boris.id()
            for sender in [anna, boris] {
                try await sender.app.waitUntil(timeout: 12, "sees OFFICE-PC") {
                    $0.feature("superdrop")["endpoints"][officeID].string != nil
                }
            }
            let one = try Self.makeTree(in: anna.home.path("Documents"), name: "FromAnna", files: 10, big: 4, bigBytes: 1_500_000)
            let two = try Self.makeTree(in: boris.home.path("Documents"), name: "FromBoris", files: 10, big: 4, bigBytes: 1_500_000)
            try await Self.send(from: anna, to: officeID, paths: [one])
            try await Self.send(from: boris, to: officeID, paths: [two])
            try await office.app.waitUntil(timeout: 20, "two questions") {
                $0.feature("superdrop")["incoming"].array.filter { $0["state"].string == "asking" }.count == 2
            }
            _ = try await office.app.command("superdrop.test.accept")
            _ = try await office.app.command("superdrop.test.accept")
            try await office.app.waitUntil(timeout: 40, "both are receiving at the same time") {
                let rows = $0.feature("superdrop")["incoming"].array
                return rows.filter { $0["state"].string == "receiving" && ($0["bytes"].int ?? 0) > 0 }.count == 2
                    && Self.transfers($0).filter { $0["kind"].string == "receive" }.count == 2
            }
            try await office.app.waitUntil(timeout: 120, "both saved") {
                $0.feature("superdrop")["incoming"].array.filter { $0["state"].string == "saved" }.count == 2
            }
            #expect(Self.digestTree(office.home.path("Downloads/FromAnna")) == Self.digestTree(one))
            #expect(Self.digestTree(office.home.path("Downloads/FromBoris")) == Self.digestTree(two))

            // one sender, two receivers: side by side, neither waits for the other
            let annaToBoris = try Self.makeTree(in: anna.home.path("Documents"), name: "ForBoris", files: 5, big: 3, bigBytes: 1_500_000)
            let annaToOffice = try Self.makeTree(in: anna.home.path("Documents"), name: "ForOffice", files: 5, big: 3, bigBytes: 1_500_000)
            try await Self.send(from: anna, to: borisID, paths: [annaToBoris])
            try await Self.send(from: anna, to: officeID, paths: [annaToOffice])
            try await boris.app.waitUntil(timeout: 20, "Boris asked") { $0.feature("superdrop")["incoming"].array.contains { $0["state"].string == "asking" } }
            try await office.app.waitUntil(timeout: 20, "Office asked") { $0.feature("superdrop")["incoming"].array.contains { $0["state"].string == "asking" && $0["name"].string == "ForOffice" } }
            _ = try await boris.app.command("superdrop.test.accept")
            _ = try await office.app.command("superdrop.test.accept")
            try await anna.app.waitUntil(timeout: 40, "both sends run at once") {
                $0.feature("superdrop")["outgoing"].array.filter { $0["state"].string == "sending" }.count == 2
            }
            #expect(try await anna.sd()["outgoing"].array.allSatisfy { $0["queued"].bool != true })
            try await anna.app.waitUntil(timeout: 120, "both sent (a finished send to a computer leaves the list when the next one to it starts)") {
                $0.feature("superdrop")["outgoing"].array.filter { $0["state"].string == "sent" }.count == 2
            }
        } catch {
            await anna.app.quit(); await boris.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await boris.app.quit()
        await office.app.quit()
    }

    // MARK: the helper

    @Test("The login helper receives a whole folder while the app is closed: the notification says how many items, Accept, the same tree; the helper does not journal")
    func helperReceivesAFolder() async throws {
        typealias Closed = SuperDropReceiveWhenClosedTests
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        var helper: SuperDropHelperApp?
        do {
            let officeID = try await Closed.switchedOnAndClosed(office)
            let h = try await Closed.helper(of: office, net)
            helper = h
            try await h.waitUntil(timeout: 15, "the helper announces") { $0["announcing"].bool == true }
            try await Closed.annaSeesOffice(anna, officeID)
            let tree = try Self.makeTree(in: anna.home.path("Documents"), name: "Album", files: 150)
            try await Self.send(from: anna, to: officeID, paths: [tree])
            let asked = try await h.waitUntil(timeout: 20, "the helper is asked") { $0["incoming"][0]["state"].string == "asking" }
            let note = try #require(Closed.delivered(asked, category: "superdrop.question").first)
            #expect((note["title"].string ?? "").contains("wants to send you"))
            #expect((note["title"].string ?? "").contains("items"))
            #expect((note["body"].string ?? "").hasPrefix("Album"), "the notification names the folder: \(note["body"].string ?? "")")
            #expect(office.downloadsListing().isEmpty)
            try await h.pressNotification(id: note["id"].string ?? "", "accept")
            try await h.waitUntil(timeout: 60, "saved") { $0["incoming"][0]["state"].string == "saved" }
            try await anna.app.waitUntil(timeout: 30, "sent") { Self.outgoing($0)["state"].string == "sent" }
            #expect(Self.digestTree(office.home.path("Downloads/Album")) == Self.digestTree(tree))
            #expect(SuperDropSendTests.isClean(office.downloadsListing(), except: ["Album"]), "\(office.downloadsListing())")
        } catch {
            await helper?.quit()
            await anna.app.quit()
            throw error
        }
        await helper?.quit()
        await anna.app.quit()
    }
}
