import CryptoKit
import Foundation
import Network
import UniformTypeIdentifiers

/// Looks at a file for an offer (rule book §9.3): its size and the SHA-256 of all of it, read once. **Blocking** — call it off the main
/// thread (the app shows "Preparing…" meanwhile).
public enum SuperDropOfferMaker {
    public enum Failure: Error, Equatable, Sendable { case unreadable, notAFile, cancelled, tooBig }

    public static func make(file url: URL, isCancelled: @Sendable () -> Bool = { false }) throws -> SuperDropOffer {
        var info = stat()
        guard stat(url.path, &info) == 0 else { throw Failure.unreadable }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw Failure.notAFile }
        guard info.st_size <= SuperDropOffer.maxSize else { throw Failure.tooBig }
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw Failure.unreadable }
        defer { try? handle.close() }
        var hasher = SHA256()
        var total: Int64 = 0
        while true {
            if isCancelled() { throw Failure.cancelled }
            let chunk: Data
            do { chunk = try handle.read(upToCount: 1 << 20) ?? Data() } catch { throw Failure.unreadable }  // nil at the end
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
            total += Int64(chunk.count)
        }
        let kind = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.identifier ?? url.pathExtension.lowercased()
        return SuperDropOffer(
            id: SuperDropOffer.makeID(), name: SuperDropName.clean(url.lastPathComponent), size: total,
            sha256: SuperDropHex.encode(Array(hasher.finalize())), kind: String(kind.prefix(SuperDropOffer.maxKindBytes)))
    }
}

/// The sending end of one connection (rule book §9): connects, proves nothing but checks the other end's ID, offers the file and — only
/// after Accept — sends it in pieces. **Everything runs on `queue`**; `cancel()` may be called from any thread.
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
    private let file: URL
    private var machine: SuperDropSendMachine
    private let pieceBytes: Int
    private let throttleMilliseconds: Int
    private let helloSeconds: Double
    private let answerSeconds: Double
    private let idleSeconds: Double
    private var handle: FileHandle?
    private var sent: Int64 = 0
    private var helloTimer: DispatchWorkItem?
    private var answerTimer: DispatchWorkItem?
    private var idleTimer: DispatchWorkItem?
    private var ended = false
    public let offer: SuperDropOffer

    public var onPhase: (@Sendable (Phase) -> Void)?
    /// Bytes handed to the network and taken by it so far.
    public var onBytes: (@Sendable (Int64) -> Void)?
    public var onEnd: (@Sendable (SuperDropOutcome) -> Void)?

    /// - Parameters:
    ///   - peer: the ID the person chose on the map; the handshake fails when the other end shows another.
    ///   - answerSeconds: how long to wait for an answer (a little longer than the receiver's 2 minutes, which closes the line first).
    ///   - pieceBytes: size of a data frame (8 MiB at most, §9.1).
    ///   - throttleMilliseconds: a pause after every piece (tests only).
    public init(
        file: URL, offer: SuperDropOffer, peer: SuperDropID, endpoint: NWEndpoint, tls: SuperDropTLS, helloName: String, os: String,
        answerSeconds: Double = Double(SuperDropReceiving.answerSeconds) + 10, helloSeconds: Double = Double(SuperDropReceiving.helloSeconds),
        pieceBytes: Int = SuperDropFrame.maxPieceBytes, throttleMilliseconds: Int = 0, idleSeconds: Double = Double(SuperDropReceiving.idleSeconds)
    ) {
        queue = DispatchQueue(label: "app.superexplorer.superdrop.send")
        let refusal = SuperDropRefusal()
        self.refusal = refusal
        let connection = NWConnection(to: endpoint, using: tls.parameters(expecting: peer, onRefused: { refusal.set($0) }))
        line = SuperDropLine(connection: connection, queue: queue)
        self.file = file
        self.offer = offer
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
            case .beginSending:
                answerTimer?.cancel()
                guard let opened = try? FileHandle(forReadingFrom: file) else { return run(machine.handle(.diskFailed)) }
                handle = opened
                onPhase?(.sending)
                armIdleTimer()
                sendNextPiece()
            case .ask, .beginWriting, .verify:
                break
            case .finish(let outcome):
                finish(outcome)
            }
        }
    }

    private func sendNextPiece() {
        guard !ended, machine.phase == .sending, let handle else { return }
        let chunk: Data
        do { chunk = try handle.read(upToCount: pieceBytes) ?? Data() } catch { return run(machine.handle(.diskFailed)) }
        if chunk.isEmpty {
            // everything is out: the file must be as long as it was offered
            armIdleTimer()  // now the wait is for `saved`
            return run(sent == offer.size ? machine.handle(.allSent) : machine.handle(.diskFailed))
        }
        guard sent + Int64(chunk.count) <= offer.size else { return run(machine.handle(.diskFailed)) }  // it grew since it was hashed
        let offset = UInt64(sent)
        line.send(.data(offset: offset, bytes: chunk)) { [self] ok in
            queue.async { [self] in
                guard ok else { return }  // the line is down: its end reports it
                sent += Int64(chunk.count)
                armIdleTimer()
                onBytes?(sent)
                if throttleMilliseconds > 0 {
                    queue.asyncAfter(deadline: .now() + .milliseconds(throttleMilliseconds)) { [self] in sendNextPiece() }
                } else {
                    sendNextPiece()
                }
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
        line.finish()
        onEnd?(outcome)
        onPhase = nil
        onBytes = nil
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
