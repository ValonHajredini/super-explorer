import Foundation
import Network
import Synchronization

/// Why a handshake was refused, written by the TLS verify block (any thread) and read by whoever sees the connection fail.
public final class SuperDropRefusal: Sendable {
    private let reason = Mutex<String?>(nil)
    public init() {}
    public func set(_ text: String) { reason.withLock { if $0 == nil { $0 = text } } }
    public var text: String? { reason.withLock { $0 } }
    /// The key the other end showed was not the one that was picked.
    public var isWrongComputer: Bool { text?.hasPrefix("wrong computer") ?? false }
}

/// One established line (rule book §8, §9.1): an `NWConnection` with TLS, cut into frames. **Everything happens on `queue`** — the
/// callbacks are called there and `send` / `close` are meant to be called there — so a session built on it needs no lock of its own.
public final class SuperDropLine: @unchecked Sendable {  // confined to `queue`: see above
    public enum Ending: Sendable, Equatable {
        /// The other end closed the line.
        case peerClosed
        /// The line broke, never came up or was refused (the text is the system's).
        case failed(String)
        /// We closed it.
        case cancelled
    }

    public let queue: DispatchQueue
    private let connection: NWConnection
    private var reader = SuperDropFrameReader()
    private var finished = false
    private var readPaused = false
    private var waitingToRead = false
    private(set) public var peer: SuperDropID?
    /// NB16: the key the other end's certificate showed (X9.63), for a trusted computer's entry.
    private(set) public var peerKey: [UInt8]?
    /// NB6 keep-alive (§13.2): a `ping` goes out every `pingSeconds` and a line that has said nothing for `deadSeconds` is broken.
    private var keepAlive: DispatchSourceTimer?
    private var lastHeard = DispatchTime.now()
    private var lastPinged = DispatchTime.now()
    private var keepAlivePing: Double?
    /// How many times the keep-alive ended a line that had gone silent (tests read it).
    private(set) public var silentEndings = 0

    /// The handshake is done; `peer` is the ID the other end's certificate showed.
    public var onReady: ((SuperDropID?) -> Void)?
    public var onFrame: ((SuperDropFrame) -> Void)?
    /// A frame that breaks §9.1 (a length over the limit, an unknown type): close with no answer.
    public var onBadFrame: (() -> Void)?
    public var onEnd: ((Ending) -> Void)?

    public init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    public func start() {
        connection.stateUpdateHandler = { [weak self] state in self?.stateChanged(state) }
        connection.start(queue: queue)
    }

    /// Where the other end is (for the log).
    public var endpoint: String { "\(connection.endpoint)" }

    public func send(_ frame: SuperDropFrame, completion: (@Sendable (Bool) -> Void)? = nil) {
        guard !finished else { return completion?(false) ?? () }
        connection.send(
            content: frame.encoded(), completion: .contentProcessed { error in completion?(error == nil) })
    }

    /// Bytes that are already frames (`SuperDropFrame.encodedBatch`): one send, one completion (NB8).
    public func send(raw: Data, completion: (@Sendable (Bool) -> Void)? = nil) {
        guard !finished else { return completion?(false) ?? () }
        connection.send(content: raw, completion: .contentProcessed { error in completion?(error == nil) })
    }

    /// Stop asking the network for more until `resumeReading` (NB8: a receiver whose disk is behind lets TCP's window close instead of holding the bytes in memory). On the queue.
    public func pauseReading() { readPaused = true }

    /// Ask for bytes again. On the queue.
    public func resumeReading() {
        guard readPaused else { return }
        readPaused = false
        if waitingToRead, !finished {
            waitingToRead = false
            receiveNext()
        }
    }

    /// Everything sent so far goes out, then the line is closed (TLS close and TCP FIN): the last message is never lost to a quick close.
    public func finish() {
        guard !finished else { return }
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
            guard let self else { return }
            queue.async { self.close() }
        })
        // a peer that never reads must not keep the line (and a port) for ever
        queue.asyncAfter(deadline: .now() + 3) { [weak self] in self?.close() }
    }

    public func close() {
        guard !finished else { return }
        connection.cancel()
    }

    /// Both computers speak §13: from now on this line sends a `ping` every `pingSeconds` of silence of its own and ends — as a broken line, not as a close — when the
    /// other end has sent nothing for `deadSeconds`. Call on the queue, once.
    public func startKeepAlive(pingSeconds: Double, deadSeconds: Double) {
        guard keepAlive == nil, !finished else { return }
        keepAlivePing = pingSeconds
        lastHeard = .now()
        lastPinged = .now()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let tick = max(0.05, min(1, pingSeconds / 2))
        timer.schedule(deadline: .now() + tick, repeating: tick)
        timer.setEventHandler { [weak self] in
            guard let self, !finished else { return }
            let now = DispatchTime.now()
            if Double(now.uptimeNanoseconds &- lastHeard.uptimeNanoseconds) / 1e9 >= deadSeconds {
                silentEndings += 1
                end(.failed("no frame for \(Int(deadSeconds)) seconds"))
                connection.cancel()
                return
            }
            if Double(now.uptimeNanoseconds &- lastPinged.uptimeNanoseconds) / 1e9 >= pingSeconds {
                lastPinged = now
                send(.control(SuperDropMessages.encode(.ping)))
            }
        }
        keepAlive = timer
        timer.resume()
    }

    /// A long job on this queue (hashing the part of a big file that is already there, §13.5) holds up the keep-alive's own timer and the reading of the
    /// other side's frames: call this between its pieces so the line is not taken for dead meanwhile, and the other side hears a ping when one is due.
    /// Call on the queue.
    public func busy() {
        guard keepAlive != nil, !finished else { return }
        let now = DispatchTime.now()
        lastHeard = now
        if Double(now.uptimeNanoseconds &- lastPinged.uptimeNanoseconds) / 1e9 >= (keepAlivePing ?? .infinity) {
            lastPinged = now
            send(.control(SuperDropMessages.encode(.ping)))
        }
    }

    /// Break the line as a cable pulled out would (a test's seam; the callbacks run as for a line that failed).
    public func cut() {
        guard !finished else { return }
        end(.failed("cut"))
        connection.cancel()
    }

    private func stateChanged(_ state: NWConnection.State) {
        switch state {
        case .ready:
            peer = SuperDropTLS.peerID(of: connection)
            peerKey = SuperDropTLS.peerKey(of: connection)
            onReady?(peer)
            if !finished { receiveNext() }
        case .waiting(let error), .failed(let error):
            // a line that cannot come up is a failure for us: the person wants an answer, not a connection that keeps trying
            end(.failed("\(error)"))
            connection.cancel()
        case .cancelled:
            end(.cancelled)
        default:
            break
        }
    }

    private func receiveNext() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !finished else { return }
            if let data, !data.isEmpty {
                reader.append(data)
                drain()
                if finished { return }
            }
            if let error {
                end(.failed("\(error)"))
                connection.cancel()
            } else if isComplete {
                end(.peerClosed)
                connection.cancel()
            } else if readPaused {
                waitingToRead = true
            } else {
                receiveNext()
            }
        }
    }

    private func drain() {
        lastHeard = .now()
        while !finished, let next = reader.next() {
            switch next {
            case .success(let frame): onFrame?(frame)
            case .failure:
                onBadFrame?()
                return
            }
        }
    }

    private func end(_ how: Ending) {
        guard !finished else { return }
        finished = true
        keepAlive?.cancel()
        keepAlive = nil
        onEnd?(how)
        // the callbacks point at the session that owns this line: let them go so the two are released together
        onReady = nil
        onFrame = nil
        onBadFrame = nil
        onEnd = nil
    }
}
