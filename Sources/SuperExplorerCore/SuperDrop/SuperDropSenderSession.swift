import CryptoKit
import Foundation
import Network
import UniformTypeIdentifiers

/// The sending end of one connection (rule book §9): connects, proves nothing but checks the other end's ID, offers the files and folders
/// (the offer, then the list) and — only after Accept — sends the files in list order, each in pieces, hashed as they are read. **Everything runs on `queue`**; `cancel()` may be called from any thread.
public final class SuperDropSenderSession: @unchecked Sendable {  // confined to `queue`
    public enum Phase: Sendable, Equatable {
        /// Connecting and saying hello.
        case connecting
        /// The offer is with the other computer, nobody has answered yet.
        case waiting
        case sending
    }

    public let queue: DispatchQueue
    private let line: SuperDropLine
    private let refusal: SuperDropRefusal
    private let manifest: SuperDropManifest
    private var listParts: [SuperDropMessage]
    private var fileEntries: [Int]
    private var nextFile = 0
    private var machine: SuperDropSendMachine
    private let pieceBytes: Int
    private let throttleMilliseconds: Int
    private let helloSeconds: Double
    private let answerSeconds: Double
    private let idleSeconds: Double
    private var handle: FileHandle?
    private var hasher = SHA256()
    /// Tests only (`@testable`): say a wrong SHA-256 in every `fileend`, as a sender with a damaged disk or a hostile one would.
    var lieAboutDigest = false
    /// Bytes of the current file handed to the network.
    private var fileSent: Int64 = 0
    /// The big attributes (NB5b) that follow the current file's own bytes in the same stream: which one, its bytes and where in them.
    private var bigIndex = 0
    private var bigData: Data?
    private var bigPosition = 0
    /// Bytes of all files handed to the network.
    private var sent: Int64 = 0
    private var helloTimer: DispatchWorkItem?
    private var answerTimer: DispatchWorkItem?
    private var idleTimer: DispatchWorkItem?
    private var ended = false
    public let offer: SuperDropOffer

    public var onPhase: (@Sendable (Phase) -> Void)?
    /// Bytes handed to the network and taken by it so far (all files).
    public var onBytes: (@Sendable (Int64) -> Void)?
    /// The file now going out (its path in the list) and how many files are finished.
    public var onFile: (@Sendable (String, Int) -> Void)?
    public var onEnd: (@Sendable (SuperDropOutcome) -> Void)?
    /// What the receiver said it changed in the names (its `saved`); read in `onEnd`, nil when it changed none.
    public private(set) var names: SuperDropNamesReport?

    /// - Parameters:
    ///   - peer: the ID the person chose on the map; the handshake fails when the other end shows another.
    ///   - answerSeconds: how long to wait for an answer (a little longer than the receiver's 2 minutes, which closes the line first).
    ///   - pieceBytes: size of a data frame (8 MiB at most, §9.1).
    ///   - throttleMilliseconds: a pause after every piece (tests only).
    public init(
        manifest: SuperDropManifest, offer: SuperDropOffer, peer: SuperDropID, endpoint: NWEndpoint, tls: SuperDropTLS, helloName: String, os: String,
        answerSeconds: Double = Double(SuperDropReceiving.answerSeconds) + 10, helloSeconds: Double = Double(SuperDropReceiving.helloSeconds),
        pieceBytes: Int = SuperDropFrame.maxPieceBytes, throttleMilliseconds: Int = 0, idleSeconds: Double = Double(SuperDropReceiving.idleSeconds)
    ) {
        queue = DispatchQueue(label: "app.superexplorer.superdrop.send")
        let refusal = SuperDropRefusal()
        self.refusal = refusal
        let connection = NWConnection(to: endpoint, using: tls.parameters(expecting: peer, onRefused: { refusal.set($0) }))
        line = SuperDropLine(connection: connection, queue: queue)
        self.manifest = manifest
        self.offer = offer
        listParts = manifest.parts(id: offer.id)
        fileEntries = manifest.entries.indices.filter { !manifest.entries[$0].isFolder && manifest.entries[$0].link == nil }
        machine = SuperDropSendMachine(offer: offer, helloName: helloName, os: os)
        self.pieceBytes = max(1, min(pieceBytes, SuperDropFrame.maxPieceBytes))
        self.throttleMilliseconds = throttleMilliseconds
        self.helloSeconds = helloSeconds
        self.answerSeconds = answerSeconds
        self.idleSeconds = idleSeconds
    }

    public func start() {
        queue.async { [self] in
            line.onReady = { [self] _ in
                run(machine.handle(.start))
            }
            line.onFrame = { [self] frame in received(frame) }
            line.onBadFrame = { [self] in run(machine.handle(.malformed)) }
            line.onEnd = { [self] _ in
                // a handshake the check refused is the person's mistake to hear about ("not the computer you picked"), not "lost"
                run(machine.handle(refusal.isWrongComputer ? .wrongComputer : .connectionClosed))
            }
            onPhase?(.connecting)
            helloTimer = after(helloSeconds) { [weak self] in self?.run(.helloTimeout) }
            line.start()
        }
    }

    public func cancel() { queue.async { [self] in run(machine.handle(.userCancelled)) } }

    // MARK: on the queue

    private func received(_ frame: SuperDropFrame) {
        guard case .control(let json) = frame else { return run(machine.handle(.malformed)) }  // the other end sends no file
        switch SuperDropMessages.decode(json) {
        case .failure: run(machine.handle(.malformed))
        case .success(let message): run(machine.handle(.received(message)))
        }
    }

    private func run(_ event: SuperDropSendMachine.Event) { run(machine.handle(event)) }

    private func run(_ actions: [SuperDropAction]) {
        for action in actions {
            switch action {
            case .send(let message):
                if !ended { line.send(.control(SuperDropMessages.encode(message))) }
                if case .offer = message {
                    helloTimer?.cancel()
                    answerTimer = after(answerSeconds) { [weak self] in self?.run(.answerTimeout) }
                    onPhase?(.waiting)
                }
            case .sendList:
                // the whole list goes out right after the offer, before any answer (§9.3 rule 3); the receiver checks it as it comes
                for part in listParts { line.send(.control(SuperDropMessages.encode(part))) }
                listParts = []
            case .beginSending:
                answerTimer?.cancel()
                onPhase?(.sending)
                armIdleTimer()
                sendNextFile()
            case .ask, .beginWriting, .openFile, .checkFile, .verify:
                break
            case .finish(let outcome):
                finish(outcome)
            }
        }
    }

    /// Begin the next file of the list: `file`, its pieces, `fileend` — no answer is awaited in between (§9.3 rule 10).
    private func sendNextFile() {
        guard !ended, machine.phase == .sending else { return }
        if nextFile >= fileEntries.count {
            armIdleTimer()  // now the wait is for `saved`
            return run(machine.handle(.allSent))
        }
        let index = fileEntries[nextFile]
        let entry = manifest.entries[index]
        guard let opened = FileHandle(forReadingAtPath: manifest.sourcePath(ofEntry: index)) else { return run(machine.handle(.diskFailed)) }
        handle = opened
        hasher = SHA256()
        fileSent = 0
        bigIndex = 0
        bigData = nil
        bigPosition = 0
        onFile?(entry.path, nextFile)
        line.send(.control(SuperDropMessages.encode(.file(id: offer.id, index: index))))
        sendNextPiece(entry: entry, index: index)
    }

    private func sendNextPiece(entry: SuperDropManifest.Entry, index: Int) {
        guard !ended, machine.phase == .sending, let handle else { return }
        let chunk: Data
        do { chunk = try handle.read(upToCount: pieceBytes) ?? Data() } catch { return run(machine.handle(.diskFailed)) }
        if chunk.isEmpty {
            // the file is out: it must be as long as the list said (it may have been changed since the walk)
            guard fileSent == entry.size else { return run(machine.handle(.diskFailed)) }
            try? handle.close()
            self.handle = nil
            return sendNextBigPiece(entry: entry, index: index)
        }
        guard fileSent + Int64(chunk.count) <= entry.size else { return run(machine.handle(.diskFailed)) }  // it grew since the walk
        hasher.update(data: chunk)
        let offset = UInt64(fileSent)
        line.send(.data(offset: offset, bytes: chunk)) { [self] ok in
            queue.async { [self] in
                guard ok else { return }  // the line is down: its end reports it
                fileSent += Int64(chunk.count)
                sent += Int64(chunk.count)
                armIdleTimer()
                onBytes?(sent)
                if throttleMilliseconds > 0 {
                    queue.asyncAfter(deadline: .now() + .milliseconds(throttleMilliseconds)) { [self] in sendNextPiece(entry: entry, index: index) }
                } else {
                    sendNextPiece(entry: entry, index: index)
                }
            }
        }
    }

    /// The bytes of the file's big attributes (resource fork, custom icon…), one after the other, as more of the same stream (rule book §12.5); then `fileend`.
    private func sendNextBigPiece(entry: SuperDropManifest.Entry, index: Int) {
        guard !ended, machine.phase == .sending else { return }
        let bigs = entry.mac?.big ?? []
        if bigData == nil {
            guard bigIndex < bigs.count else { return endFile(index: index) }
            let item = bigs[bigIndex]
            let held = entry.bigValues?[item.name]
            guard let data = held ?? SuperDropMacReader.readBig(path: manifest.sourcePath(ofEntry: index), name: item.name, expected: item.size), Int64(data.count) == item.size else {
                return run(machine.handle(.diskFailed))  // gone, or another size than the walk saw
            }
            bigData = data
            bigPosition = 0
        }
        guard let data = bigData else { return }
        if bigPosition >= data.count {
            bigData = nil
            bigIndex += 1
            return sendNextBigPiece(entry: entry, index: index)
        }
        let chunk = Data(data[bigPosition..<min(data.count, bigPosition + pieceBytes)])
        hasher.update(data: chunk)
        let offset = UInt64(fileSent)
        line.send(.data(offset: offset, bytes: chunk)) { [self] ok in
            queue.async { [self] in
                guard ok else { return }
                fileSent += Int64(chunk.count)
                sent += Int64(chunk.count)
                bigPosition += chunk.count
                armIdleTimer()
                onBytes?(sent)
                if throttleMilliseconds > 0 {
                    queue.asyncAfter(deadline: .now() + .milliseconds(throttleMilliseconds)) { [self] in sendNextBigPiece(entry: entry, index: index) }
                } else {
                    sendNextBigPiece(entry: entry, index: index)
                }
            }
        }
    }

    private func endFile(index: Int) {
        var digest = SuperDropHex.encode(Array(hasher.finalize()))
        if lieAboutDigest { digest = String(digest.first == "0" ? "1" : "0") + digest.dropFirst() }
        nextFile += 1
        line.send(.control(SuperDropMessages.encode(.fileEnd(id: offer.id, index: index, sha256: digest)))) { [self] ok in
            queue.async { [self] in
                guard ok else { return }
                sendNextFile()
            }
        }
    }

    /// An accepted transfer must keep moving (rule book §9.3 rule 8): each piece the network takes, and the `done`, start the wait again.
    private func armIdleTimer() {
        idleTimer?.cancel()
        idleTimer = after(idleSeconds) { [weak self] in self?.run(.idleTimeout) }
    }

    private func finish(_ outcome: SuperDropOutcome) {
        guard !ended else { return }
        ended = true
        helloTimer?.cancel()
        answerTimer?.cancel()
        idleTimer?.cancel()
        try? handle?.close()
        handle = nil
        if outcome == .done { names = machine.peerNames }
        line.finish()
        onEnd?(outcome)
        onPhase = nil
        onBytes = nil
        onFile = nil
        onEnd = nil
    }

    /// Bytes handed over so far (for a test; read on the queue).
    public var bytesSent: Int64 { queue.sync { sent } }

    private func after(_ seconds: Double, _ work: @escaping @Sendable () -> Void) -> DispatchWorkItem {
        let item = DispatchWorkItem(block: work)
        queue.asyncAfter(deadline: .now() + seconds, execute: item)
        return item
    }
}
