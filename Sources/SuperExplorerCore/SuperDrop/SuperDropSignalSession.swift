import Foundation
import Network

/// NB13 (rule book §20.4): a signal line, initiator side. It connects (the one check of §8.3), says a hello with `sig:1` (and the Bluetooth members §20.4.1
/// allows for this computer), reads the other's hello (its tokens, its S if it trusts this computer), swaps one `near` each when both trust each other, and ends:
/// when the answers are in, or after `signalSeconds`. It never offers anything and never shows anything. **Everything runs on `queue`.**
public final class SuperDropSignalSession: @unchecked Sendable {  // confined to `queue`
    public let queue: DispatchQueue
    private let line: SuperDropLine
    private let refusal: SuperDropRefusal
    private let peer: SuperDropID
    private let helloName: String
    private let os: String
    private let signal: SuperDropHelloSignal
    private let near: SuperDropMessage?
    private let seconds: Double
    private var timer: DispatchWorkItem?
    private var ended = false
    private var heardHello = false

    /// What the other computer's hello told (on the line's queue).
    public var onPeerSignal: (@Sendable (SuperDropHelloSignal) -> Void)?
    /// The other computer's `near` arrived.
    public var onNear: (@Sendable (UInt64, [SuperDropNearEntry]) -> Void)?
    /// The line is over: `.pairingOnly` when the exchange was done (or the time was up after the hello), `.busy` when the other computer would not, `.failed(…)` otherwise.
    public var onEnd: (@Sendable (SuperDropOutcome) -> Void)?

    /// - Parameters:
    ///   - signal: this hello's Bluetooth members (`signalLine` is set here).
    ///   - near: the `near` to send once the other's hello is in; `nil` = this computer says none (the other is not trusted); with one, the line waits for the other's.
    public init(
        peer: SuperDropID, endpoint: NWEndpoint, tls: SuperDropTLS, helloName: String, os: String, signal: SuperDropHelloSignal, near: SuperDropMessage?,
        seconds: Double = SuperDropReceiverSession.signalSeconds
    ) {
        queue = DispatchQueue(label: "app.superexplorer.superdrop.signal")
        let refusal = SuperDropRefusal()
        self.refusal = refusal
        let connection = NWConnection(to: endpoint, using: tls.parameters(expecting: peer, onRefused: { refusal.set($0) }))
        line = SuperDropLine(connection: connection, queue: queue)
        self.peer = peer
        self.helloName = helloName
        self.os = os
        var signal = signal
        signal.signalLine = true
        self.signal = signal
        self.near = near
        self.seconds = seconds
    }

    public func start() {
        queue.async { [self] in
            line.onReady = { [self] _ in
                line.send(.control(SuperDropMessages.encode(.hello(versions: SuperDropVersions.supported, name: helloName, os: os), signal: signal)))
            }
            line.onFrame = { [self] frame in received(frame) }
            line.onBadFrame = { [self] in finish(.failed(.protocolViolation)) }
            line.onEnd = { [self] _ in finish(heardHello ? .pairingOnly : (refusal.isWrongComputer ? .failed(.wrongComputer) : .failed(.connectionLost))) }
            let timer = DispatchWorkItem { [weak self] in
                guard let self else { return }
                finish(heardHello ? .pairingOnly : .failed(.timedOut))
            }
            self.timer = timer
            queue.asyncAfter(deadline: .now() + seconds, execute: timer)
            line.start()
        }
    }

    public func cancel() { queue.async { [self] in finish(.cancelledByUser) } }

    private func received(_ frame: SuperDropFrame) {
        guard case .control(let json) = frame else { return finish(.failed(.protocolViolation)) }
        guard case .success(let message) = SuperDropMessages.decode(json) else { return finish(.failed(.protocolViolation)) }
        switch message {
        case .ping: return
        case .hello(let versions, _, _):
            guard SuperDropVersions.choose(peer: versions) != nil else { return finish(.failed(.version)) }
            heardHello = true
            onPeerSignal?(SuperDropMessages.helloSignal(json))
            if let near { line.send(.control(SuperDropMessages.encode(near))) } else { finish(.pairingOnly) }
        case .near(let epoch, let entries):
            guard heardHello else { return finish(.failed(.protocolViolation)) }
            onNear?(epoch, entries)
            finish(.pairingOnly)
        case .error(let code, _, _):
            finish(code == "busy" ? .busy : .failed(.peerError(code)))
        default:
            finish(.failed(.protocolViolation))
        }
    }

    private func finish(_ outcome: SuperDropOutcome) {
        guard !ended else { return }
        ended = true
        timer?.cancel()
        line.finish()
        let callback = onEnd
        onEnd = nil
        onPeerSignal = nil
        onNear = nil
        callback?(outcome)
    }
}
