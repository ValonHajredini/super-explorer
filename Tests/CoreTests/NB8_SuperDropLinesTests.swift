import CryptoKit
import Foundation
import Network
import Synchronization
import Testing

@testable import SuperExplorerCore

/// NB8: which road is the best, how many lines at once, who gets which file — the pure rules (rule book §15).
@Suite("NB8 · roads, line count and work list (pure rules)")
struct NB8_SuperDropRulesTests {
    @Test func cableBeatsWifiBeatsTheRestAndBothTogetherShowCable() {
        #expect(SuperDropRoadKind.cable < .wifi && SuperDropRoadKind.wifi < .other)
        #expect(SuperDropRoadKind(.wiredEthernet) == .cable && SuperDropRoadKind(.wifi) == .wifi)
        #expect(SuperDropRoadKind(.loopback) == .other && SuperDropRoadKind(.cellular) == .other && SuperDropRoadKind(.other) == .other)
        let wifi = SuperDropRoad(kind: .wifi, name: "en0"), cable = SuperDropRoad(kind: .cable, name: "en5"), bridge = SuperDropRoad(kind: .other, name: "bridge0")
        #expect(SuperDropRoads.ordered([bridge, wifi, cable, wifi]) == [cable, wifi, bridge])
        #expect(SuperDropRoads.shown([wifi, cable]) == .cable)
        #expect(SuperDropRoads.shown([wifi]) == .wifi)
        #expect(SuperDropRoads.shown([bridge]) == nil)  // a road that cannot be told is not named
        #expect(SuperDropRoads.shown([]) == nil)
        #expect(SuperDropRoads.line(speed: "12 MB/s", road: .cable).contains("Cable"))
        #expect(SuperDropRoads.line(speed: "12 MB/s", road: nil) == "12 MB/s")
        #expect(SuperDropRoadKind(token: "cable") == .cable && SuperDropRoadKind(token: "wifi") == .wifi && SuperDropRoadKind(token: "x") == nil)
    }

    /// Feeds the governor a transfer whose speed is `rate(lines)` bytes/s, tick by tick of 0.25 s, and says how many lines it ends with.
    private func settle(maxLines: Int = 4, rate: (Int) -> Double, seconds: Double = 30, files: Int = 1000) -> (lines: Int, adds: Int, drops: Int) {
        var governor = SuperDropLineGovernor(maxLines: maxLines)
        var lines = 1, adds = 0, drops = 0
        var bytes: Int64 = 0
        var now = 0.0
        while now < seconds {
            now += 0.25
            bytes += Int64(rate(lines) * 0.25)
            switch governor.tick(now: now, lines: lines, bytes: bytes, unstartedFiles: files, remainingBytes: 1 << 40) {
            case .hold: break
            case .add:
                lines += 1
                adds += 1
                governor.lineAdded(now: now, bytes: bytes)
            case .dropLast:
                lines -= 1
                drops += 1
            }
        }
        return (lines, adds, drops)
    }

    @Test func theSharedRoadSamplesHold() throws {
        let doc = try FrameSamples.load("roads.json")
        func kind(_ token: String) throws -> SuperDropRoadKind { try #require(SuperDropRoadKind(token: token)) }
        for (token, rank) in try #require(doc["ranks"] as? [String: Int]) { #expect(try kind(token).rawValue == rank) }
        let types: [String: NWInterface.InterfaceType] = ["wiredEthernet": .wiredEthernet, "wifi": .wifi, "loopback": .loopback, "cellular": .cellular, "other": .other]
        for item in try #require(doc["system_types"] as? [[String: String]]) {
            #expect(SuperDropRoadKind(try #require(types[item["system"]!])).token == item["kind"])
        }
        for item in try #require(doc["shown"] as? [[String: Any]]) {
            let roads = try (item["roads"] as! [String]).map { SuperDropRoad(kind: try kind($0)) }
            #expect(SuperDropRoads.best(roads)?.token == (item["best"] as? String), "\(item["name"]!)")
            #expect(SuperDropRoads.shown(roads)?.token == (item["shown"] as? String), "\(item["name"]!)")
            #expect(SuperDropRoads.ordered(roads).map(\.kind.token) == (item["order"] as! [String]), "\(item["name"]!)")
        }
    }

    @Test func aTransferThatGrowsWithEveryLineGoesToFour() {
        let result = settle(rate: { Double($0) * 10_000_000 })
        #expect(result.lines == 4 && result.drops == 0)
    }

    @Test func aLineThatDoesNotHelpIsTakenAwayAndNoneIsAddedAgain() {
        // one line already fills the road: two are no faster
        let result = settle(rate: { _ in 100_000_000 })
        #expect(result.lines == 1 && result.adds == 1 && result.drops == 1)
        // the second helps by 60 %, the third by nothing
        let two = settle(rate: { $0 == 1 ? 50_000_000 : 80_000_000 })
        #expect(two.lines == 2 && two.drops == 1)
    }

    @Test func noLineIsAddedWhenThereIsNothingToShareOrNothingLeft() {
        var governor = SuperDropLineGovernor()
        var now = 0.0
        var bytes: Int64 = 0
        var added = false
        for _ in 0..<40 {
            now += 0.25
            bytes += 25_000_000
            // one big file under way: nobody else could take anything
            if governor.tick(now: now, lines: 1, bytes: bytes, unstartedFiles: 0, remainingBytes: 1 << 40) == .add { added = true }
        }
        #expect(!added)
        // a transfer that is nearly over
        governor = SuperDropLineGovernor()
        now = 0
        bytes = 0
        for _ in 0..<40 {
            now += 0.25
            bytes += 25_000_000
            if governor.tick(now: now, lines: 1, bytes: bytes, unstartedFiles: 500, remainingBytes: 1_000_000) == .add { added = true }
        }
        #expect(!added)
        // a peer that takes one line
        #expect(settle(maxLines: 1, rate: { Double($0) * 1e7 }).lines == 1)
    }

    @Test func theFirstLineIsLeftAloneForHalfASecond() {
        var governor = SuperDropLineGovernor()
        #expect(governor.tick(now: 0.1, lines: 1, bytes: 1_000_000, unstartedFiles: 100, remainingBytes: 1 << 40) == .hold)
        #expect(governor.tick(now: 0.3, lines: 1, bytes: 3_000_000, unstartedFiles: 100, remainingBytes: 1 << 40) == .hold)
        #expect(governor.tick(now: 0.7, lines: 1, bytes: 7_000_000, unstartedFiles: 100, remainingBytes: 1 << 40) == .add)
    }

    @Test func aNewRoadStartsTheMeasuringAgain() {
        var governor = SuperDropLineGovernor()
        var now = 0.0
        var bytes: Int64 = 0
        var lines = 1
        for _ in 0..<80 {  // a road one line fills: settles on one line
            now += 0.25
            bytes += 25_000_000
            switch governor.tick(now: now, lines: lines, bytes: bytes, unstartedFiles: 100, remainingBytes: 1 << 40) {
            case .add: lines += 1; governor.lineAdded(now: now, bytes: bytes)
            case .dropLast: lines -= 1
            case .hold: break
            }
        }
        #expect(governor.settled && lines == 1)
        governor.reset(now: now, bytes: bytes)
        #expect(!governor.settled)
    }

    @Test func everyFileGoesOutOnceInOrderAndAGivenBackFileGoesFirst() {
        let list = SuperDropWorkList(isFile: [false, true, true, false, true, true, true], first: 0)  // 0 and 3 are folders
        #expect(list.unstarted == 5)
        #expect(list.take() == 1)
        #expect(list.take() == 2)
        let lost = list.take()
        #expect(lost == 4)
        list.giveBack(4)
        #expect(list.take() == 4)
        #expect(list.take() == 5)
        list.skip(6)
        #expect(list.take() == nil && list.isEmpty && list.unstarted == 0)
        list.giveBack(2)
        #expect(!list.isEmpty && list.take() == 2 && list.take() == nil)
    }

    @Test func manyLinesTakeEveryFileExactlyOnce() async {
        let count = 5000
        let list = SuperDropWorkList(isFile: Array(repeating: true, count: count))
        let taken = await withTaskGroup(of: [Int].self) { group in
            for _ in 0..<4 {
                group.addTask {
                    var mine: [Int] = []
                    while let index = list.take() { mine.append(index) }
                    return mine
                }
            }
            var all: [Int] = []
            for await part in group { all += part }
            return all
        }
        #expect(taken.sorted() == Array(0..<count))
    }

    @Test func aResumedTransferTakesOnlyTheFilesFromWhereItContinues() {
        let list = SuperDropWorkList(isFile: [true, true, true, true], first: 2)
        #expect(list.take() == 2 && list.take() == 3 && list.take() == nil)
    }

    @Test func aJoinNeedsTheTransfersIDTheComputerAndTheTokenAndHasRoomForFourLines() {
        final class Host: SuperDropLaneHost, @unchecked Sendable { func attachLane(_ lane: Int, line: SuperDropLine) {} }
        let registry = SuperDropLaneRegistry()
        let host = Host()
        let peer = SuperDropID(bytes: [UInt8](repeating: 1, count: 20))!
        let stranger = SuperDropID(bytes: [UInt8](repeating: 2, count: 20))!
        registry.register(id: "T1", token: "secret", peer: peer, host: host)
        func lane(_ result: SuperDropLaneRegistry.Join) -> Int? { if case .joined(_, let lane) = result { lane } else { nil } }
        #expect(lane(registry.join(id: "T1", token: "wrong", peer: peer)) == nil)
        #expect(lane(registry.join(id: "T1", token: "secret", peer: stranger)) == nil)  // the right token from another computer
        #expect(lane(registry.join(id: "T2", token: "secret", peer: peer)) == nil)
        #expect(lane(registry.join(id: "T1", token: "", peer: peer)) == nil)
        #expect(registry.count(id: "T1") == 1)
        #expect([1, 2, 3].map { _ in lane(registry.join(id: "T1", token: "secret", peer: peer)) } == [1, 2, 3])
        #expect(lane(registry.join(id: "T1", token: "secret", peer: peer)) == nil)  // a fifth line
        #expect(registry.count(id: "T1") == 4)
        registry.leave(id: "T1", lane: 2, host: host)  // a lane that ended may be used again
        #expect(lane(registry.join(id: "T1", token: "secret", peer: peer)) == 2)
        registry.unregister(id: "T1", host: host)  // a finished transfer
        #expect(lane(registry.join(id: "T1", token: "secret", peer: peer)) == nil)
        // a receiver that takes fewer lines
        registry.register(id: "T3", token: "t", peer: peer, host: host, cap: 2)
        #expect(lane(registry.join(id: "T3", token: "t", peer: peer)) == 1 && lane(registry.join(id: "T3", token: "t", peer: peer)) == nil)
    }

    @Test func theTokenIsComparedWholeNeverByItsFirstDifferenceOrItsLength() {
        let token = SuperDropOffer.makeID()
        #expect(SuperDropLaneRegistry.sameToken(token, token))
        #expect(!SuperDropLaneRegistry.sameToken(token, String(token.dropLast())))  // a prefix
        #expect(!SuperDropLaneRegistry.sameToken(token, token + "0"))  // a longer one
        #expect(!SuperDropLaneRegistry.sameToken(token, token + String(repeating: "0", count: 256)))  // longer by a multiple of 256
        #expect(!SuperDropLaneRegistry.sameToken(token, "0" + token.dropFirst()) || token.first == "0")
        #expect(!SuperDropLaneRegistry.sameToken(token, ""))
        #expect(!SuperDropLaneRegistry.sameToken("", "x"))
        #expect(SuperDropLaneRegistry.sameToken("", ""))
    }

    @Test func aReceiverThatTakesNoLinesAtAllNeverTrapsOnAJoin() {
        final class Host: SuperDropLaneHost, @unchecked Sendable { func attachLane(_ lane: Int, line: SuperDropLine) {} }
        let registry = SuperDropLaneRegistry()
        let host = Host()
        let peer = SuperDropID(bytes: [UInt8](repeating: 1, count: 20))!
        for cap in [-3, 0, 1] {
            registry.register(id: "C\(cap)", token: "t", peer: peer, host: host, cap: cap)
            if case .joined = registry.join(id: "C\(cap)", token: "t", peer: peer) { Issue.record("cap \(cap) took a line") }
        }
    }

    /// The receiving machine on three lines of a hostile sender: the rules of §15.4 and §15.5 that stop a file from being written twice or from outside its own bytes.
    private func machineOnThreeLines() -> (SuperDropReceiveMachine, String) {
        let id = "0123456789abcdef0123456789abcdef"
        let entries = (0..<3).map { SuperDropEntry(path: "f\($0).bin", size: 10) }
        var m = SuperDropReceiveMachine(helloName: "B", os: "mac", freeBytes: nil)
        m.peerResumes = true
        _ = m.handle(.start)
        _ = m.handle(.received(.hello(versions: [1], name: "A", os: "mac")))
        _ = m.handle(.received(.offer(SuperDropOffer(id: id, count: 3, folders: 0, size: 30, top: 3, items: entries.map { .init(name: $0.path) }))))
        _ = m.handle(.received(.list(id: id, part: 0, entries: entries, last: true)))
        _ = m.handle(.userAccepted)
        m.laneJoined()
        return (m, id)
    }

    @Test func aHostileSenderCannotWriteOneFileOnTwoLinesOutsideItsBytesOrOverlapping() {
        // a file that is open on line 0 and begun again on line 1 starts over on line 1: it is never open on two lines at once
        var (m, id) = machineOnThreeLines()
        #expect(m.handle(.received(.file(id: id, index: 0)), lane: 0) == [.openFile(index: 0)])
        #expect(m.handle(.received(.file(id: id, index: 0)), lane: 1) == [.dropOpenFile(lane: 0), .openFile(index: 0)])
        #expect(m.openFile(onLane: 0) == nil && m.openFile(onLane: 1) == 0)
        // ... but only from its first byte
        var (m2, id2) = machineOnThreeLines()
        _ = m2.handle(.received(.file(id: id2, index: 0)), lane: 0)
        #expect(m2.handle(.received(.file(id: id2, index: 0, at: 5)), lane: 1).contains(.finish(.failed(.protocolViolation))))
        // data must follow its own file's bytes: no overlap, no gap, nothing past the size
        var (m3, id3) = machineOnThreeLines()
        _ = m3.handle(.received(.file(id: id3, index: 1)), lane: 2)
        #expect(m3.handle(.dataReceived(offset: 0, count: 4), lane: 2) == [])
        var overlap = m3
        #expect(overlap.handle(.dataReceived(offset: 2, count: 4), lane: 2).contains(.finish(.failed(.protocolViolation))))
        var gap = m3
        #expect(gap.handle(.dataReceived(offset: 6, count: 1), lane: 2).contains(.finish(.failed(.protocolViolation))))
        var past = m3
        #expect(past.handle(.dataReceived(offset: 4, count: 7), lane: 2).contains(.finish(.failed(.protocolViolation))))
        // data on a line with no open file, and the end of a file that is open on another line
        var idle = m3
        #expect(idle.handle(.dataReceived(offset: 0, count: 1), lane: 1).contains(.finish(.failed(.protocolViolation))))
        var wrongLane = m3
        _ = wrongLane.handle(.dataReceived(offset: 4, count: 6), lane: 2)
        #expect(wrongLane.handle(.received(.fileEnd(id: id3, index: 1, sha256: String(repeating: "0", count: 64))), lane: 1).contains(.finish(.failed(.protocolViolation))))
        // a file that is whole already is never written again: what a line sends for it is ignored, and only from its first byte
        var (m4, id4) = machineOnThreeLines()
        _ = m4.handle(.received(.file(id: id4, index: 0)), lane: 0)
        _ = m4.handle(.dataReceived(offset: 0, count: 10), lane: 0)
        #expect(m4.handle(.received(.fileEnd(id: id4, index: 0, sha256: String(repeating: "0", count: 64))), lane: 0) == [.checkFile(index: 0, sha256: String(repeating: "0", count: 64))])
        var again = m4
        #expect(again.handle(.received(.file(id: id4, index: 0)), lane: 1) == [])
        #expect(again.isStale(lane: 1) && again.openFile(onLane: 1) == nil)
        var offsetAgain = m4
        #expect(offsetAgain.handle(.received(.file(id: id4, index: 0, at: 3)), lane: 1).contains(.finish(.failed(.protocolViolation))))
    }

    @Test func theHelloSaysHowManyLinesAreTakenAndNoMemberMeansOne() {
        let withLines = SuperDropMessages.encode(.hello(versions: [1], name: "A", os: "mac"), resume: true, lines: 4)
        #expect(SuperDropMessages.helloLines(withLines) == 4)
        #expect(SuperDropMessages.helloLines(SuperDropMessages.encode(.hello(versions: [1], name: "A", os: "mac"), resume: true)) == 1)
        #expect(SuperDropMessages.helloLines(Data(#"{"t":"hello","v":[1],"name":"A","os":"mac","lines":9}"#.utf8)) == 1)
        #expect(SuperDropMessages.helloLines(Data(#"{"t":"hello","v":[1],"name":"A","os":"mac","lines":"4"}"#.utf8)) == 1)
        let id = SuperDropOffer.makeID(), tok = SuperDropOffer.makeID()
        #expect(SuperDropMessages.decode(SuperDropMessages.encode(.join(id: id, tok: tok))) == .success(.join(id: id, tok: tok)))
        #expect(SuperDropMessages.decode(SuperDropMessages.encode(.joined(id: id))) == .success(.joined(id: id)))
        #expect(SuperDropMessages.decode(SuperDropMessages.encode(.accept(id: id, tok: tok))) == .success(.accept(id: id, tok: tok)))
        #expect(SuperDropMessages.decode(Data(#"{"t":"join","id":"\#(id)"}"#.utf8)) != .success(.join(id: id, tok: "")))  // no token, no join
    }
}

/// Real lines: more of them on one transfer, over TLS on loopback (rule book §15.3–§15.5).
@Suite("NB8 · more lines on one transfer (loopback TLS)", .serialized)
struct NB8_SuperDropLinesSessionTests {
    /// A tree of `count` files of `bytes` each, in folders of 20.
    static func tree(_ h: SessionHarness, count: Int, bytes: Int) throws -> URL {
        try NB8_SuperDropBenchTests.makeTree(h, name: "Tree", count: count, bytes: bytes, perFolder: 20)
    }

    private func equal(_ a: URL, _ b: URL) throws -> Bool {
        let fm = FileManager.default
        let names = (fm.enumerator(atPath: a.path)?.allObjects as? [String] ?? []).sorted()
        guard names == (fm.enumerator(atPath: b.path)?.allObjects as? [String] ?? []).sorted() else { return false }
        for name in names {
            var isDirectory: ObjCBool = false
            fm.fileExists(atPath: a.appendingPathComponent(name).path, isDirectory: &isDirectory)
            if isDirectory.boolValue { continue }
            if SHA256.hash(data: try Data(contentsOf: a.appendingPathComponent(name))) != SHA256.hash(data: try Data(contentsOf: b.appendingPathComponent(name))) { return false }
        }
        return true
    }

    /// A transfer where every line carries 5 MB/s, so that more lines help: the governor adds them up to four.
    private func runThrottled(_ h: SessionHarness, _ root: URL, configure: (SuperDropSenderSession) -> Void = { _ in }, whileRunning: (SuperDropSenderSession, SenderLog) async -> Void = { _, _ in }) async throws -> (SuperDropSenderSession, SenderLog) {
        let (sender, log) = try h.sender(forAll: [root], pieceBytes: 100_000, throttle: 20)
        sender.lineRule = SuperDropLineGovernor(maxLines: 4, startAfter: 0.2, interval: 0.4, minGain: 0.10, minRemaining: 0.5)
        configure(sender)
        sender.start()
        #expect(await h.until { h.questions.count == 1 })
        h.sessions.all[0].accept()
        await whileRunning(sender, log)
        #expect(await h.until({ log.end.get != nil && h.receiverEnds.count >= 1 }, seconds: 60))
        return (sender, log)
    }

    @Test func aTransferThatGainsFromMoreLinesUsesUpToFourAndArrivesWhole() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        h.book = SuperDropReceiveBook()
        let root = try Self.tree(h, count: 120, bytes: 300_000)
        let (sender, log) = try await runThrottled(h, root)
        #expect(log.end.get == .done)
        #expect(sender.peakLines == 4)  // never more
        #expect(sender.linesOpened >= 3)
        #expect(h.questions.count == 1)  // one question for the whole transfer, not one per line
        #expect(h.receiverEnds.all.filter { $0 != .notOurs } == [.done])  // the extra lines say hello and join, and are let go as no new transfer
        #expect(try equal(root, h.downloads.appendingPathComponent("Tree")))
        #expect(h.book?.lines.count(id: sender.offer.id) ?? 0 == 0)
    }

    @Test func aPeerWithoutTheCapabilityGetsExactlyOneLine() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        h.book = SuperDropReceiveBook()
        h.configure = { $0.maxLines = 1 }  // an older app: its hello has no `lines`
        let root = try Self.tree(h, count: 30, bytes: 300_000)
        let (sender, log) = try await runThrottled(h, root)
        #expect(log.end.get == .done)
        #expect(sender.peakLines == 1 && sender.linesOpened == 0)
        #expect(try equal(root, h.downloads.appendingPathComponent("Tree")))
    }

    @Test func aSenderThatDoesNotSpeakLinesStaysOnOneLine() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        h.book = SuperDropReceiveBook()
        let root = try Self.tree(h, count: 30, bytes: 300_000)
        let (sender, log) = try await runThrottled(h, root, configure: { $0.speaksLines = false })
        #expect(log.end.get == .done)
        #expect(sender.peakLines == 1 && sender.linesOpened == 0)
        #expect(try equal(root, h.downloads.appendingPathComponent("Tree")))
    }

    @Test func aLineThatIsCutMidWayLeavesTheRestToTheOthers() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        h.book = SuperDropReceiveBook()
        let root = try Self.tree(h, count: 60, bytes: 300_000)
        let cut = Box(false)
        let (sender, log) = try await runThrottled(h, root, whileRunning: { sender, _ in
            // wait until three lines carry the transfer, then cut one extra line and later the first one
            #expect(await h.until({ sender.lineSnapshot().count >= 3 }, seconds: 20))
            try? await Task.sleep(for: .milliseconds(300))
            sender.cutLane(sender.lineSnapshot().count > 2 ? 1 : 0)
            cut.set(true)
            try? await Task.sleep(for: .milliseconds(700))
            sender.cutLane(0)
        })
        #expect(cut.get)
        #expect(log.end.get == .done)  // not paused: lines were left
        #expect(h.questions.count == 1)
        #expect(try equal(root, h.downloads.appendingPathComponent("Tree")))
    }

    @Test func aCancelOnAnyLineEndsTheWholeTransferAndNothingStays() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        h.book = SuperDropReceiveBook()
        let root = try Self.tree(h, count: 60, bytes: 300_000)
        let (sender, log) = try h.sender(forAll: [root], pieceBytes: 100_000, throttle: 20)
        sender.lineRule = SuperDropLineGovernor(maxLines: 4, startAfter: 0.2, interval: 0.4, minGain: 0.10, minRemaining: 0.5)
        sender.start()
        #expect(await h.until { h.questions.count == 1 })
        h.sessions.all[0].accept()
        #expect(await h.until({ sender.lineSnapshot().count >= 2 }, seconds: 20))
        h.sessions.all[0].cancel()
        #expect(await h.until({ log.end.get != nil && h.receiverEnds.all.contains { $0 != .notOurs } }, seconds: 20))
        #expect(log.end.get != .done)
        #expect(h.visibleNames.isEmpty)
        #expect(await h.until({ sender.lineSnapshot().count <= 1 }, seconds: 10))
    }

    @Test func aJoinWithTheWrongTokenOrTheWrongComputerIsRefusedAndWritesNothing() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        h.book = SuperDropReceiveBook()
        let big = try h.makeFile("Big.bin", bytes: 4_000_000)
        let (sender, log) = try h.sender(for: big, pieceBytes: 100_000, throttle: 20)
        // one big file: no other file to share, so the transfer stays on its one line while the rogue lines try to join it
        sender.start()
        #expect(await h.until { h.questions.count == 1 })
        h.sessions.all[0].accept()
        #expect(await h.until { h.receivedBytes.get > 200_000 })
        let id = sender.offer.id
        let answers = await withTaskGroup(of: String.self) { group in
            for (tls, token, transfer) in [(h.senderTLS, "00", id), (h.senderTLS, "", id), (h.senderTLS, "00", "nope"), (try! SuperDropTLS(key: P256.Signing.PrivateKey()), "00", id)] {
                group.addTask { await Self.rogueJoin(port: h.port, tls: tls, id: transfer, token: token, receiver: h.receiverID) }
            }
            var all: [String] = []
            for await answer in group { all.append(answer) }
            return all
        }
        #expect(answers.allSatisfy { $0 != "joined" })
        #expect(h.book?.lines.count(id: id) == 1)
        #expect(await h.until({ log.end.get != nil }, seconds: 60))
        #expect(log.end.get == .done)
        #expect(try Data(contentsOf: h.downloads.appendingPathComponent("Big.bin")) == Data(contentsOf: big))
    }

    /// What the receiver answers a line that says hello and then `join`: the first control frame's type, or `closed`.
    static func rogueJoin(port: UInt16, tls: SuperDropTLS, id: String, token: String, receiver: SuperDropID) async -> String {
        await withCheckedContinuation { continuation in
            let once = Mutex(false)
            func finish(_ text: String) { if once.withLock({ let was = $0; $0 = true; return !was }) { continuation.resume(returning: text) } }
            let queue = DispatchQueue(label: "test.rogue")
            let line = SuperDropLine(connection: NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: tls.parameters(expecting: receiver)), queue: queue)
            line.onReady = { _ in line.send(.control(SuperDropMessages.encode(.hello(versions: SuperDropVersions.supported, name: "Rogue", os: "mac"), resume: true, lines: 4))) }
            var sawHello = false
            line.onFrame = { frame in
                guard case .control(let data) = frame, case .success(let message) = SuperDropMessages.decode(data) else { return finish("bad") }
                switch message {
                case .hello where !sawHello:
                    sawHello = true
                    line.send(.control(SuperDropMessages.encode(.join(id: id, tok: token))))
                case .joined: finish("joined")
                case .error(let code, _, _): finish("error:\(code)")
                default: finish("other")
                }
            }
            line.onBadFrame = { finish("bad") }
            line.onEnd = { _ in finish("closed") }
            queue.asyncAfter(deadline: .now() + 10) { finish("timeout"); line.close() }
            line.start()
        }
    }
}
