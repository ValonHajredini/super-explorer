import CryptoKit
import Foundation
import Network
import Synchronization
import Testing

@testable import SuperExplorerCore

/// Two computers on loopback: the whole conversation of rule book §9 over real TLS, real files, real renames.
final class SessionHarness: @unchecked Sendable {
    let folder: URL
    let downloads: URL
    let source: URL
    let ops: FileOperations
    let receiverKey = P256.Signing.PrivateKey()
    let senderKey = P256.Signing.PrivateKey()
    let receiverTLS: SuperDropTLS
    let senderTLS: SuperDropTLS
    let listener: NWListener
    let questions = SyncList<SuperDropReceiverSession.Question>()
    let receiverEnds = SyncList<SuperDropOutcome>()
    let savedFiles = SyncList<[URL]>()
    let sessions = SyncList<SuperDropReceiverSession>()
    let weakSessions = SyncList<WeakSession>()
    let keepSessions: Bool
    let idleSeconds: Double
    let receivedBytes = Box<Int64>(0)
    let answerSeconds: Double
    let freeBytes: Int64?
    let rules: SuperDropNameRules
    let queue = DispatchQueue(label: "test.harness.receiver")
    /// NB6: set it and every receiving session speaks resume (§13) and holds an accepted transfer in it.
    nonisolated(unsafe) var book: SuperDropReceiveBook?
    /// NB7: what a test adds to every receiving session before it starts (the pairing hooks, the admission rule).
    nonisolated(unsafe) var configure: (@Sendable (SuperDropReceiverSession) -> Void)?
    /// NB7: the question hook replaces the default one (which shows every question).
    nonisolated(unsafe) var verdict: (@Sendable (SuperDropReceiverSession.Question) -> SuperDropReceiverSession.Verdict)?

    var port: UInt16 { listener.port?.rawValue ?? 0 }
    var receiverID: SuperDropID { receiverTLS.id }

    init(answerSeconds: Double = 120, freeBytes: Int64? = nil, idleSeconds: Double = 60, keepSessions: Bool = true, rules: SuperDropNameRules = .mac) async throws {
        self.rules = rules
        self.keepSessions = keepSessions
        self.idleSeconds = idleSeconds
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("se-nb2-\(UUID().uuidString.prefix(8))")
        downloads = folder.appendingPathComponent("Downloads")
        source = folder.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        ops = FileOperations(ledger: StagingLedger(file: folder.appendingPathComponent("ledger.json")))
        receiverTLS = try SuperDropTLS(key: receiverKey)
        senderTLS = try SuperDropTLS(key: senderKey)
        self.answerSeconds = answerSeconds
        self.freeBytes = freeBytes
        listener = try NWListener(using: receiverTLS.parameters(expecting: nil), on: .any)
        listener.newConnectionHandler = { [self] connection in
            let line = SuperDropLine(connection: connection, queue: DispatchQueue(label: "test.harness.line"))
            let session = SuperDropReceiverSession(
                line: line, helloName: "Receiver", os: "mac", destination: downloads, ops: ops,
                freeBytes: { [freeBytes] in freeBytes }, rules: rules, answerSeconds: answerSeconds, idleSeconds: idleSeconds)
            session.onQuestion = { [self] question in
                questions.add(question)
                return verdict?(question) ?? .show
            }
            configure?(session)
            session.book = book
            session.onBytes = { [self] bytes in receivedBytes.set(bytes) }
            session.onEnd = { [self] outcome, urls in
                _ = session.peerID  // like the app: the hook holds its session, so the session must let the hook go when it is over
                receiverEnds.add(outcome)
                savedFiles.add(urls)
            }
            if keepSessions { sessions.add(session) } else { weakSessions.add(WeakSession(session)) }
            session.start()
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Mutex(false)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.withLock({ let was = $0; $0 = true; return !was }) { continuation.resume() }
                case .failed(let error): if once.withLock({ let was = $0; $0 = true; return !was }) { continuation.resume(throwing: error) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func makeFile(_ name: String, bytes: Int) throws -> URL {
        let url = source.appendingPathComponent(name)
        var data = Data(count: bytes)
        for index in stride(from: 0, to: bytes, by: 4093) { data[index] = UInt8(truncatingIfNeeded: index / 7) }
        try data.write(to: url)
        return url
    }

    /// A sender session towards `port`, expecting `peer`.
    func sender(for file: URL, peer: SuperDropID? = nil, port: UInt16? = nil, pieceBytes: Int = 1 << 20, throttle: Int = 0, answerSeconds: Double = 130)
        throws -> (SuperDropSenderSession, SenderLog)
    {
        try sender(forAll: [file], peer: peer, port: port, pieceBytes: pieceBytes, throttle: throttle, answerSeconds: answerSeconds)
    }

    /// A sender session for files and folders (the walk is the app's).
    func sender(
        forAll files: [URL], peer: SuperDropID? = nil, port: UInt16? = nil, pieceBytes: Int = 1 << 20, throttle: Int = 0, answerSeconds: Double = 130,
        hostile: Bool = false, standIn: Bool = false
    ) throws -> (SuperDropSenderSession, SenderLog) {
        let manifest = try SuperDropWalker.walk(files, hostile: hostile, standIn: standIn)
        let offer = manifest.offer()
        let session = SuperDropSenderSession(
            manifest: manifest, offer: offer, peer: peer ?? receiverID,
            endpoint: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port ?? self.port)!), tls: senderTLS,
            helloName: "Sender", os: "mac", answerSeconds: answerSeconds, pieceBytes: pieceBytes, throttleMilliseconds: throttle)
        let log = SenderLog()
        session.onPhase = { log.phases.add($0) }
        session.onBytes = { log.bytes.set($0) }
        session.onEnd = { log.end.set($0) }
        return (session, log)
    }

    func until(_ condition: @Sendable () -> Bool, seconds: Double = 8) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    /// Everything in Downloads that is not the hidden working folder, by name.
    var visibleNames: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: downloads.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }
    var allNames: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: downloads.path)) ?? []).sorted() }

    func stop() {
        listener.cancel()
        try? FileManager.default.removeItem(at: folder)
    }
}

final class WeakSession: @unchecked Sendable {
    weak var value: AnyObject?
    init(_ value: AnyObject) { self.value = value }
}

final class SenderLog: Sendable {
    let phases = SyncList<SuperDropSenderSession.Phase>()
    let bytes = Box<Int64>(0)
    let end = Box<SuperDropOutcome?>(nil)
}

@Suite("NB2 · send one file over the real line (loopback)", .serialized)
struct NB2_SuperDropSessionTests {
    @Test func acceptedFileArrivesWholeMarkedAndNamedOnce() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let file = try h.makeFile("Report.pdf", bytes: 3_000_000)
        let (sender, log) = try h.sender(for: file)
        sender.start()
        #expect(await h.until { h.questions.count == 1 })
        let question = h.questions.all[0]
        #expect(question.peer == h.senderTLS.id)  // the ID is the certificate's
        #expect(question.offer.name == "Report.pdf")
        #expect(question.offer.size == 3_000_000)
        #expect(question.peerName == "Sender")
        #expect(question.hasRoom)
        // nothing is sent before the answer
        try await Task.sleep(for: .milliseconds(300))
        #expect(h.receivedBytes.get == 0)
        #expect(sender.bytesSent == 0)
        #expect(h.visibleNames.isEmpty)
        h.sessions.all[0].accept()
        #expect(await h.until { log.end.get != nil && h.receiverEnds.count == 1 })
        #expect(log.end.get == .done)
        #expect(h.receiverEnds.all == [.done])
        #expect(h.visibleNames == ["Report.pdf"])
        let landed = h.downloads.appendingPathComponent("Report.pdf")
        #expect(try Data(contentsOf: landed) == Data(contentsOf: file))
        #expect(SuperDropQuarantine.attribute(of: landed)?.hasPrefix("00") == true)
        #expect(h.savedFiles.all.first?.map(\.lastPathComponent) == ["Report.pdf"])
        // the working folder is gone
        #expect(h.allNames == ["Report.pdf"])
        #expect(log.bytes.get == 3_000_000)
    }

    @Test func aSecondFileWithTheSameNameIsNumberedNeverReplaced() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let file = try h.makeFile("a.txt", bytes: 1000)
        try Data("mine".utf8).write(to: h.downloads.appendingPathComponent("a.txt"))
        let (sender, log) = try h.sender(for: file)
        sender.start()
        #expect(await h.until { h.questions.count == 1 })
        h.sessions.all[0].accept()
        #expect(await h.until { log.end.get != nil })
        #expect(h.visibleNames == ["a 2.txt", "a.txt"])
        #expect(try String(contentsOf: h.downloads.appendingPathComponent("a.txt"), encoding: .utf8) == "mine")
    }

    @Test func declineSendsNothing() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let file = try h.makeFile("big.bin", bytes: 2_000_000)
        let (sender, log) = try h.sender(for: file)
        sender.start()
        #expect(await h.until { h.questions.count == 1 })
        h.sessions.all[0].decline()
        #expect(await h.until { log.end.get != nil })
        #expect(log.end.get == .declined)
        #expect(sender.bytesSent == 0)
        #expect(h.receivedBytes.get == 0)
        #expect(h.allNames.isEmpty)
        #expect(await h.until { h.receiverEnds.count == 1 })
        #expect(h.receiverEnds.all == [.declined])
    }

    @Test func nobodyAnswersAndTheQuestionRunsOut() async throws {
        let h = try await SessionHarness(answerSeconds: 0.6)
        defer { h.stop() }
        let file = try h.makeFile("x.bin", bytes: 100_000)
        let (sender, log) = try h.sender(for: file)
        sender.start()
        #expect(await h.until { log.end.get != nil })
        #expect(log.end.get == .noAnswer)
        #expect(await h.until { h.receiverEnds.count == 1 })
        #expect(h.receiverEnds.all == [.noAnswer])
        #expect(h.receivedBytes.get == 0)
        #expect(h.allNames.isEmpty)
    }

    @Test func notEnoughRoomIsSaidAndNothingIsSent() async throws {
        let h = try await SessionHarness(freeBytes: 1_000_000)
        defer { h.stop() }
        let file = try h.makeFile("x.bin", bytes: 500_000)  // leaves less than the 64 MiB reserve
        let (sender, log) = try h.sender(for: file)
        sender.start()
        #expect(await h.until { log.end.get != nil })
        #expect(log.end.get == .noSpace)
        #expect(h.questions.all.first?.hasRoom == false)
        #expect(h.receivedBytes.get == 0)
    }

    @Test func theSenderCancelsHalfWayAndNothingStays() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let file = try h.makeFile("big.bin", bytes: 6_000_000)
        let (sender, log) = try h.sender(for: file, pieceBytes: 100_000, throttle: 20)
        sender.start()
        #expect(await h.until { h.questions.count == 1 })
        h.sessions.all[0].accept()
        #expect(await h.until { h.receivedBytes.get > 300_000 })
        sender.cancel()
        #expect(await h.until { log.end.get != nil && h.receiverEnds.count == 1 })
        #expect(log.end.get == .cancelledByUser)
        #expect(h.receiverEnds.all == [.cancelledByPeer])
        #expect(h.allNames == [])
    }

    @Test func theReceiverCancelsHalfWayAndNothingStays() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let file = try h.makeFile("big.bin", bytes: 6_000_000)
        let (sender, log) = try h.sender(for: file, pieceBytes: 100_000, throttle: 20)
        sender.start()
        #expect(await h.until { h.questions.count == 1 })
        h.sessions.all[0].accept()
        #expect(await h.until { h.receivedBytes.get > 300_000 })
        h.sessions.all[0].cancel()
        #expect(await h.until { log.end.get != nil && h.receiverEnds.count == 1 })
        #expect(log.end.get == .cancelledByPeer)
        #expect(h.receiverEnds.all == [.cancelledByUser])
        #expect(h.allNames == [])
    }

    @Test func aFileThatChangedItsSizeAfterTheWalkStopsTheTransferAndNothingStays() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let file = try h.makeFile("doc.bin", bytes: 200_000)
        let (sender, log) = try h.sender(for: file)
        // the file grows between the walk (which counted its bytes) and the sending
        try Data(count: 250_000).write(to: file)
        sender.start()
        #expect(await h.until { h.questions.count == 1 })
        h.sessions.all[0].accept()
        #expect(await h.until { log.end.get != nil && h.receiverEnds.count == 1 })
        #expect(log.end.get == .failed(.disk))
        #expect(h.receiverEnds.all == [.cancelledByPeer])
        #expect(h.allNames == [])
    }

    @Test func anImpostorIsNotTheComputerThatWasPicked() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let file = try h.makeFile("x.bin", bytes: 1000)
        let other = SuperDropID.make(publicKeyX963: P256.Signing.PrivateKey().publicKey.x963Representation)!
        let (sender, log) = try h.sender(for: file, peer: other)
        sender.start()
        #expect(await h.until { log.end.get != nil })
        #expect(log.end.get == .failed(.wrongComputer))
        #expect(h.questions.isEmpty)
    }

    @Test func aSenderThatStopsAfterAcceptIsLetGoAndNothingStays() async throws {
        let h = try await SessionHarness(idleSeconds: 0.6)
        defer { h.stop() }
        let file = try h.makeFile("stuck.bin", bytes: 3_000_000)
        // one piece, then nothing for seconds: a sender that accepted and then stalled
        let (sender, log) = try h.sender(for: file, pieceBytes: 100_000, throttle: 4000)
        sender.start()
        #expect(await h.until { h.questions.count == 1 })
        h.sessions.all[0].accept()
        #expect(await h.until({ h.receiverEnds.count == 1 }, seconds: 6))
        #expect(h.receiverEnds.all == [.failed(.timedOut)])
        #expect(h.allNames == [])
        #expect(await h.until { log.end.get != nil })
        sender.cancel()
    }

    @Test func sessionsAreReleasedWhenTheyAreOver() async throws {
        let h = try await SessionHarness(answerSeconds: 0.4, keepSessions: false)
        defer { h.stop() }
        let file = try h.makeFile("x.bin", bytes: 1000)
        var weakSender: WeakSession?
        do {
            let (sender, log) = try h.sender(for: file)
            weakSender = WeakSession(sender)
            sender.start()
            #expect(await h.until { log.end.get != nil })
            #expect(log.end.get == .noAnswer)
        }
        #expect(await h.until { h.receiverEnds.count == 1 })
        let senderRef = weakSender!
        #expect(await h.until { senderRef.value == nil && h.weakSessions.all.allSatisfy { $0.value == nil } }, "sender and receiver sessions must be released")
    }

    @Test func aFileOf50MegabytesArrivesIntact() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let file = try h.makeFile("big.bin", bytes: 50_000_000)
        let (sender, log) = try h.sender(for: file, pieceBytes: 8 << 20)
        sender.start()
        #expect(await h.until { h.questions.count == 1 })
        h.sessions.all[0].accept()
        #expect(await h.until({ log.end.get != nil }, seconds: 30))
        #expect(log.end.get == .done)
        let landed = h.downloads.appendingPathComponent("big.bin")
        #expect(try SHA256.hash(data: Data(contentsOf: file)) == SHA256.hash(data: Data(contentsOf: landed)))
        #expect(try Data(contentsOf: landed).count == 50_000_000)
    }
}
