import E2EKit
import Foundation
import Testing

/// NB8 — Super Drop: always the fastest road, and the person sees which one (rule book §15). Real apps find each other through NB1's directory transport; the e2e
/// seam lets a computer declare several ROADS (`SE_SUPERDROP_ROADS`, `superdrop.test.add-road.<kind>` / `remove-road.<kind>`), each a TLS listener of its own, and lets the
/// sender slow each kind of road down (`SE_SUPERDROP_ROAD_THROTTLE_MS`, e.g. `wifi=40,cable=10`: a pause after every 256 KiB on a line of that road). Nothing is mocked on the line.
/// The numbers of the real loopback line are measured by `make superdrop-bench`; here the behaviour is proved.
@Suite("NB8 · Super Drop: the fastest road, and which one", .serialized)
struct NB8_SuperDropRoadTests {
    typealias Net = SuperDropSendTests.Net
    typealias Computer = SuperDropSendTests.Computer

    /// What a polling closure collects (the closure is concurrent, so a plain captured var is not allowed).
    final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var values = Set<String>()
        private var peak = 1
        func note(_ value: String?) { if let value { lock.lock(); values.insert(value); lock.unlock() } }
        func note(lines: Int?) { if let lines { lock.lock(); peak = max(peak, lines); lock.unlock() } }
        var states: Set<String> { lock.lock(); defer { lock.unlock() }; return values }
        var mostLines: Int { lock.lock(); defer { lock.unlock() }; return peak }
    }

    static let slowWifi = ["SE_SUPERDROP_ROAD_THROTTLE_MS": "wifi=250,cable=15"]

    // MARK: fixtures and helpers

    /// `files` files of `bytes` each in 5 folders; every file differs.
    @discardableResult
    static func makeBulk(in parent: String, name: String, files: Int, bytes: Int) throws -> String {
        let root = (parent as NSString).appendingPathComponent(name)
        let fm = FileManager.default
        for g in 0..<5 { try fm.createDirectory(atPath: "\(root)/g\(g)", withIntermediateDirectories: true) }
        var block = Data(count: 64 * 1024)
        var generator = SystemRandomNumberGenerator()
        block.withUnsafeMutableBytes { raw in for index in stride(from: 0, to: raw.count, by: 8) { raw.storeBytes(of: generator.next(), toByteOffset: index, as: UInt64.self) } }
        for i in 0..<files {
            var data = Data(capacity: bytes)
            while data.count < bytes { data.append(block.prefix(bytes - data.count)) }
            data.withUnsafeMutableBytes { raw in raw.storeBytes(of: UInt64(i) &* 0x9E37_79B9_7F4A_7C15, toByteOffset: 0, as: UInt64.self) }
            try data.write(to: URL(fileURLWithPath: "\(root)/g\(i % 5)/f\(i).bin"))
        }
        return root
    }

    static func outgoing(_ state: AppState, _ index: Int = 0) -> JSONValue { state.feature("superdrop")["outgoing"][index] }
    static func peer(_ state: AppState, _ id: String) -> JSONValue? { state.feature("superdrop")["peers"].array.first { $0["id"].string == id } }

    /// Two computers; the receiver declares `roads`, the sender slows roads down as `senderEnv` says. Waits for the sender to see the receiver on its roads.
    static func pairOnRoads(_ net: inout Net, roads: String, senderEnv: [String: String] = [:], receiverEnv: [String: String] = [:], appearance: Appearance = .light) async throws -> (Computer, Computer) {
        var b = receiverEnv
        b["SE_SUPERDROP_ROADS"] = roads
        let (anna, office) = try await SuperDropSendTests.pair(&net, a: senderEnv, b: b, appearance: appearance)
        let officeID = try await office.id()
        let expected = roads.split(separator: ",").map(String.init).count
        try await anna.app.waitUntil(timeout: 10, "OFFICE-PC is seen on its roads") { (Self.peer($0, officeID)?["roads"].array.count ?? 0) == expected }
        return (anna, office)
    }

    static func plug(_ computer: Computer, _ kind: String, _ plugged: Bool) async throws {
        _ = try await computer.app.command("superdrop.test.\(plugged ? "add" : "remove")-road.\(kind)")
    }

    /// Bytes per second over `seconds`, from the sender's own count.
    static func measure(_ anna: Computer, seconds: Double) async throws -> Double {
        let first = try await Self.outgoing(anna.app.state())["bytes"].double ?? 0
        let started = Date()
        try await Task.sleep(for: .seconds(seconds))
        let last = try await Self.outgoing(anna.app.state())["bytes"].double ?? 0
        return (last - first) / Date().timeIntervalSince(started)
    }

    static func accept(_ office: Computer) async throws {
        try await office.app.waitUntil(timeout: 30, "OFFICE-PC is asked") { SuperDropManyFilesTests.incoming($0)["state"].string == "asking" }
        try await office.app.click(identifier: "superdrop.question.map.accept")
    }

    // MARK: 1. the map says the road

    @Test("The map says Cable when the computer can be reached over a cable and over Wi-Fi, Wi-Fi when only that is up, and nothing when it cannot be told; the SF Symbol and the VoiceOver text agree")
    func theMapShowsTheRoad() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await Self.pairOnRoads(&net, roads: "wifi,cable")
        do {
            let officeID = try await office.id()
            let first = try #require(Self.peer(try await anna.app.state(), officeID))
            #expect(first["road"].string == "cable", "cable and Wi-Fi to one computer: Cable")
            #expect(first["roadWord"].string == "Cable")
            #expect(first["roads"].array.map(\.string) == ["cable", "wifi"], "best first: \(first["roads"])")
            let node = try #require(try await anna.app.elements().first { $0.identifier == "superdrop.peer:\(officeID)" })
            #expect((node.label ?? "").contains("Cable"), "VoiceOver says the road: \(node.label ?? "")")

            try await Self.plug(office, "cable", false)
            try await anna.app.waitUntil(timeout: 10, "the cable is gone: Wi-Fi") { Self.peer($0, officeID)?["road"].string == "wifi" }
            let wifi = try #require(try await anna.app.elements().first { $0.identifier == "superdrop.peer:\(officeID)" })
            #expect((wifi.label ?? "").contains("Wi-Fi") && !(wifi.label ?? "").contains("Cable"), "\(wifi.label ?? "")")

            try await Self.plug(office, "wifi", false)
            try await anna.app.waitUntil(timeout: 10, "no road told: no word") { Self.peer($0, officeID)?["road"].string == "" }
            let none = try #require(try await anna.app.elements().first { $0.identifier == "superdrop.peer:\(officeID)" })
            #expect(!(none.label ?? "").contains("Wi-Fi") && !(none.label ?? "").contains("Cable"), "nothing told: nothing said: \(none.label ?? "")")

            try await Self.plug(office, "cable", true)
            try await anna.app.waitUntil(timeout: 10, "a cable plugged in: Cable") { Self.peer($0, officeID)?["road"].string == "cable" }
            try await anna.app.screenshot("NB8-road-cable")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    @Test("The same map in dark")
    func theMapShowsTheRoadInDark() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await Self.pairOnRoads(&net, roads: "wifi,cable", appearance: .dark)
        do {
            let officeID = try await office.id()
            try await anna.app.waitUntil(timeout: 10, "Cable") { Self.peer($0, officeID)?["road"].string == "cable" }
            try await anna.app.screenshot("NB8-road-cable-dark")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: 2 and 3. a cable plugged in mid-transfer, then pulled out

    @Test("A transfer on Wi-Fi gets a cable plugged in: it is clearly faster, never says Paused, asks nothing again, and every file arrives whole")
    func aCableComesAndGoesWhileItRuns() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await Self.pairOnRoads(&net, roads: "wifi", senderEnv: Self.slowWifi)
        do {
            let tree = try Self.makeBulk(in: anna.home.path("Documents"), name: "Trip", files: 50, bytes: 3_500_000)
            let officeID = try await office.id()
            try await SuperDropManyFilesTests.send(from: anna, to: officeID, paths: [tree])
            try await Self.accept(office)

            // collect every state the sender goes through: "paused" must never be one of them
            let seen = Seen()
            try await anna.app.waitUntil(timeout: 30, "sending over Wi-Fi") {
                let model = Self.outgoing($0)
                seen.note(model["state"].string)
                return model["state"].string == "sending" && (model["bytes"].double ?? 0) > 6_000_000
            }
            let before = try await Self.measure(anna, seconds: 2)
            let early = try await Self.outgoing(anna.app.state())
            #expect(early["road"].string == "wifi", "the row says the road it runs on: \(early["road"])")
            let wifiRows = try await anna.app.state().feature("transfers")["transfers"].array.map { $0["speed"].string ?? "" }
            #expect(wifiRows.contains { $0.hasSuffix("over Wi-Fi") }, "the speed line names it: \(wifiRows)")

            let atPlug = try await Self.outgoing(anna.app.state())["bytes"].double ?? 0
            let plugged = Date()
            try await Self.plug(office, "cable", true)
            // sample the sender's byte count from the plug on; the best second is the rate with the cable
            var points: [(Date, Double)] = [(Date(), atPlug)]
            var notes: [String] = []
            var cableLines = false
            var shot = false
            var mapLine = ""
            while Date().timeIntervalSince(plugged) < 60 {
                try await Task.sleep(for: .milliseconds(300))
                let state = try await anna.app.state()
                let m = Self.outgoing(state)
                seen.note(m["state"].string)
                points.append((Date(), m["bytes"].double ?? 0))
                notes.append("\(Int((m["bytes"].double ?? 0) / 1000))k/\(m["state"].string ?? "")/\(m["lines"].int ?? -1)/\(m["road"].string ?? "")")
                if m["road"].string == "cable" && (m["lines"].int ?? 0) >= 2 { cableLines = true }
                let rows = state.feature("transfers")["transfers"].array.map { $0["speed"].string ?? "" }
                if !shot, cableLines, rows.contains(where: { $0.hasSuffix("over Cable") }),
                    let line = try? await anna.app.elements().text(identifier: "superdrop.status:\(officeID)"), line.hasPrefix("Sending"), line.hasSuffix("over Cable")
                {
                    shot = true
                    // the map while it runs over the cable: its status line under the node carries the speed and the road, as the row's does
                    // (the popover's own list cannot be drawn in-process: its text is empty there)
                    mapLine = line
                    // in-process: the compositor capture waits for the (flat, in the VM) fallback for many seconds, by which time the transfer would be over
                    try await anna.app.screenshot("NB8-faster", method: .inProcess)
                }
                if m["state"].string == "sent" || m["state"].string == "saved" { break }
            }
            #expect(cableLines, "a line on the cable carries it too: \(notes)")
            #expect(shot, "the speed line names the cable")
            #expect(mapLine.contains("MB/s over Cable") || mapLine.contains("kB/s over Cable") || mapLine.contains("KB/s over Cable"), "the map's status line says how fast and over which road: \(mapLine)")
            var best = 0.0
            for i in points.indices { for j in points.indices where j > i && points[j].0.timeIntervalSince(points[i].0) >= 1 {
                best = max(best, (points[j].1 - points[i].1) / points[j].0.timeIntervalSince(points[i].0)); break
            } }
            try await office.app.waitUntil(timeout: 120, "saved") {
                seen.note(Self.outgoing($0)["state"].string)
                return SuperDropManyFilesTests.incoming($0)["state"].string == "saved"
            }
            try await anna.app.waitUntil(timeout: 30, "sent") { Self.outgoing($0)["state"].string == "sent" }
            #expect(best > before * 2, "clearly faster with the cable: \(Int(before / 1000)) kB/s before, \(Int(best / 1000)) kB/s at best afterwards (\(points.count) samples, from \(Int(atPlug / 1_000_000)) MB at the plug) \(notes.enumerated().filter { $0.offset % 6 == 0 }.map(\.element))")

            #expect(!seen.states.contains("paused") && !seen.states.contains("noContact"), "never Paused: \(seen.states)")
            #expect(try await office.sd()["incoming"].array.count == 1, "one question for the whole transfer, none for the lines")
            #expect(SuperDropManyFilesTests.digestTree(office.home.path("Downloads/Trip")) == SuperDropManyFilesTests.digestTree(tree), "every file, the same bytes (SHA-256)")
            let sent = try await Self.outgoing(anna.app.state())
            #expect((sent["peakLines"].int ?? 0) >= 2 && (sent["peakLines"].int ?? 0) <= 4, "\(sent["peakLines"])")
            #expect(SuperDropManyFilesTests.downloads(office) == ["Trip"], "no working folder left")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    @Test("The cable is pulled out while a Wi-Fi line is alive: the transfer goes on over it, never says Paused, asks nothing again, and every file arrives whole")
    func aCableIsPulledOutWhileItRuns() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await Self.pairOnRoads(&net, roads: "wifi,cable", senderEnv: ["SE_SUPERDROP_ROAD_THROTTLE_MS": "wifi=40,cable=40"])
        do {
            let tree = try Self.makeBulk(in: anna.home.path("Documents"), name: "Pull", files: 40, bytes: 2_000_000)
            let officeID = try await office.id()
            try await SuperDropManyFilesTests.send(from: anna, to: officeID, paths: [tree])
            try await Self.accept(office)
            let seen = Seen()
            try await anna.app.waitUntil(timeout: 40, "sending, with the cable in use") {
                seen.note($0.feature("superdrop")["outgoing"][0]["state"].string)
                return Self.outgoing($0)["state"].string == "sending" && (Self.outgoing($0)["bytes"].double ?? 0) > 8_000_000
            }
            let road = try await Self.outgoing(anna.app.state())["road"].string
            #expect(road == "cable", "it started on the cable: \(road ?? "")")
            let atPull = try await Self.outgoing(anna.app.state())["bytes"].double ?? 0
            try await Self.plug(office, "cable", false)
            try await anna.app.waitUntil(timeout: 30, "bytes keep coming over Wi-Fi") {
                seen.note(Self.outgoing($0)["state"].string)
                return (Self.outgoing($0)["bytes"].double ?? 0) > atPull + 6_000_000 && Self.outgoing($0)["state"].string != "paused"
            }
            try await office.app.waitUntil(timeout: 120, "saved") {
                seen.note(Self.outgoing($0)["state"].string)
                return SuperDropManyFilesTests.incoming($0)["state"].string == "saved"
            }
            try await anna.app.waitUntil(timeout: 30, "sent") { Self.outgoing($0)["state"].string == "sent" }
            #expect(!seen.states.contains("paused") && !seen.states.contains("noContact"), "never Paused: \(seen.states)")
            #expect(try await office.sd()["incoming"].array.count == 1, "no new question")
            #expect(SuperDropManyFilesTests.digestTree(office.home.path("Downloads/Pull")) == SuperDropManyFilesTests.digestTree(tree), "every file, the same bytes (SHA-256)")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: 4. a slow line gets company, never more than four

    @Test("When each line is slow, the sender opens more of them by measuring, never more than four, and the transfer gets faster")
    func moreLinesWhenTheyHelp() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await Self.pairOnRoads(&net, roads: "wifi", senderEnv: ["SE_SUPERDROP_ROAD_THROTTLE_MS": "wifi=60"])
        do {
            let tree = try Self.makeBulk(in: anna.home.path("Documents"), name: "Album", files: 80, bytes: 1_500_000)
            let officeID = try await office.id()
            try await SuperDropManyFilesTests.send(from: anna, to: officeID, paths: [tree])
            try await Self.accept(office)
            let seen = Seen()
            try await anna.app.waitUntil(timeout: 30, "sending") { Self.outgoing($0)["state"].string == "sending" && (Self.outgoing($0)["bytes"].double ?? 0) > 2_000_000 }
            let one = try await Self.measure(anna, seconds: 1.5)
            try await anna.app.waitUntil(timeout: 60, "the sender opened more lines") {
                seen.note(lines: Self.outgoing($0)["lines"].int)
                return (Self.outgoing($0)["lines"].int ?? 1) >= 3 || Self.outgoing($0)["state"].string == "sent"
            }
            let many = try await Self.measure(anna, seconds: 1.5)
            try await office.app.waitUntil(timeout: 120, "saved") {
                seen.note(lines: Self.outgoing($0)["lines"].int)
                return SuperDropManyFilesTests.incoming($0)["state"].string == "saved"
            }
            let done = try await Self.outgoing(anna.app.state())
            #expect(seen.mostLines >= 2, "more than one line was used")
            #expect((done["peakLines"].int ?? 0) >= 2 && (done["peakLines"].int ?? 0) <= 4, "never more than four: \(done["peakLines"])")
            #expect(many > one * 1.5 || (done["peakLines"].int ?? 0) >= 3, "faster with more lines: \(Int(one / 1000)) kB/s, then \(Int(many / 1000)) kB/s")
            #expect(SuperDropManyFilesTests.digestTree(office.home.path("Downloads/Album")) == SuperDropManyFilesTests.digestTree(tree))
            #expect(try await office.sd()["incoming"].array.count == 1)
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: 5. many small files over several lines

    @Test("2,000 small files in folders arrive whole over several lines: names, structure, quarantine and a Mac attribute as over one line")
    func manySmallFilesOverSeveralLines() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await Self.pairOnRoads(&net, roads: "wifi", senderEnv: ["SE_SUPERDROP_ROAD_THROTTLE_MS": "wifi=6"])
        do {
            let tree = try SuperDropManyFilesTests.makeTree(in: anna.home.path("Documents"), name: "Many", files: 2000, big: 2, bigBytes: 200_000)
            try NB5b_SuperDropMacDataTests.setAttribute("com.example.nb8", Data("kept".utf8), on: "\(tree)/g0/s0/f0.txt")
            let officeID = try await office.id()
            try await SuperDropManyFilesTests.send(from: anna, to: officeID, paths: [tree])
            try await Self.accept(office)
            try await office.app.waitUntil(timeout: 150, "saved") { SuperDropManyFilesTests.incoming($0)["state"].string == "saved" }
            try await anna.app.waitUntil(timeout: 30, "sent") { Self.outgoing($0)["state"].string == "sent" }
            let done = try await Self.outgoing(anna.app.state())
            #expect((done["peakLines"].int ?? 0) >= 2 && (done["peakLines"].int ?? 0) <= 4, "\(done["peakLines"])")
            #expect(SuperDropManyFilesTests.digestTree(office.home.path("Downloads/Many")) == SuperDropManyFilesTests.digestTree(tree), "every name, folder and byte")
            #expect(NB5b_SuperDropMacDataTests.attribute("com.example.nb8", of: office.home.path("Downloads/Many/g0/s0/f0.txt")) == Data("kept".utf8), "the Mac attribute came with the file")
            #expect(NB5b_SuperDropMacDataTests.attribute("com.apple.quarantine", of: office.home.path("Downloads/Many/g1/s1/f1.txt")) != nil, "marked as downloaded")
            #expect(try await SuperDropManyFilesTests.incoming(office.app.state())["quarantine"].bool == true)
            #expect(SuperDropManyFilesTests.downloads(office) == ["Many"])
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: 6. a computer that does not know lines

    @Test("A computer that says nothing of lines gets exactly one line and everything works as before")
    func anOldComputerGetsOneLine() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await Self.pairOnRoads(
            &net, roads: "wifi", senderEnv: ["SE_SUPERDROP_ROAD_THROTTLE_MS": "wifi=60"], receiverEnv: ["SE_SUPERDROP_LINES": "1"])
        do {
            let tree = try Self.makeBulk(in: anna.home.path("Documents"), name: "Old", files: 30, bytes: 600_000)
            let officeID = try await office.id()
            try await SuperDropManyFilesTests.send(from: anna, to: officeID, paths: [tree])
            try await Self.accept(office)
            let seen = Seen()
            try await office.app.waitUntil(timeout: 120, "saved") {
                seen.note(lines: Self.outgoing($0)["lines"].int)
                return SuperDropManyFilesTests.incoming($0)["state"].string == "saved"
            }
            try await anna.app.waitUntil(timeout: 30, "sent") { Self.outgoing($0)["state"].string == "sent" }
            let done = try await Self.outgoing(anna.app.state())
            #expect(done["peakLines"].int == 1, "one line only: \(done["peakLines"])")
            #expect(done["linesOpened"].int == 0)
            #expect(SuperDropManyFilesTests.digestTree(office.home.path("Downloads/Old")) == SuperDropManyFilesTests.digestTree(tree))
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }
}
