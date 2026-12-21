import Foundation
import Network

/// NB7 (rule book §14.6): a line that exists only to pair — "Trust…" on a computer's menu, with no file. It connects (the one check of §8.3),
/// says hello, starts the pairing with `alone`, and ends when the pairing does. **Everything runs on `queue`.**
public final class SuperDropPairingSession: @unchecked Sendable {  // confined to `queue`
    public let queue: DispatchQueue
    private let line: SuperDropLine
    private let refusal: SuperDropRefusal
    private let me: SuperDropID
    private let peer: SuperDropID
    private let helloName: String
    private let os: String
    private let helloSeconds: Double
    private let pairingSeconds: Double
    private var engine: SuperDropPairingEngine?
    private var helloTimer: DispatchWorkItem?
    private var ended = false

    /// The code is known.
    public var onCode: (@Sendable (String) -> Void)?
    /// The pairing ended with a result (once; not called when the line ended before there was one).
    public var onResult: (@Sendable (SuperDropPairingResult) -> Void)?
    /// The line is over: `.pairingOnly` after a result, `.busy` when the other computer would not (blocked or too many), `.failed(…)` otherwise.
    public var onEnd: (@Sendable (SuperDropOutcome) -> Void)?

    public init(
        me: SuperDropID, peer: SuperDropID, endpoint: NWEndpoint, tls: SuperDropTLS, helloName: String, os: String,
        helloSeconds: Double = Double(SuperDropReceiving.helloSeconds), pairingSeconds: Double = Double(SuperDropPairCode.timeoutSeconds)
    ) {
        queue = DispatchQueue(label: "app.superexplorer.superdrop.pair")
        let refusal = SuperDropRefusal()
        self.refusal = refusal
        let connection = NWConnection(to: endpoint, using: tls.parameters(expecting: peer, onRefused: { refusal.set($0) }))
        line = SuperDropLine(connection: connection, queue: queue)
        self.me = me
        self.peer = peer
        self.helloName = helloName
        self.os = os
        self.helloSeconds = helloSeconds
        self.pairingSeconds = pairingSeconds
    }

    /// NB16: the key the line showed (the computer the person picked), told before the pairing begins so a trust made from it keeps the key.
    public var onPeerKey: (@Sendable (SuperDropID, [UInt8]) -> Void)?

    public func start() {
        queue.async { [self] in
            line.onReady = { [self] _ in
                if let key = line.peerKey { onPeerKey?(peer, key) }
                line.send(.control(SuperDropMessages.encode(.hello(versions: SuperDropVersions.supported, name: helloName, os: os), pair: true)))
            }
            line.onFrame = { [self] frame in received(frame) }
            line.onBadFrame = { [self] in finish(.failed(.protocolViolation)) }
            line.onEnd = { [self] _ in finish(refusal.isWrongComputer ? .failed(.wrongComputer) : .failed(.connectionLost)) }
            let timer = DispatchWorkItem { [weak self] in self?.finish(.failed(.timedOut)) }
            helloTimer = timer
            queue.asyncAfter(deadline: .now() + helloSeconds, execute: timer)
            line.start()
        }
    }

    /// This side's person pressed "They match" / "They don't match".
    public func press(_ ok: Bool) { queue.async { [self] in engine?.press(ok) } }
    public func cancel() { queue.async { [self] in finish(.cancelledByUser) } }
    public var code: String? { queue.sync { engine?.code } }

    private func received(_ frame: SuperDropFrame) {
        guard case .control(let json) = frame else { return finish(.failed(.protocolViolation)) }
        guard case .success(let message) = SuperDropMessages.decode(json) else { return finish(.failed(.protocolViolation)) }
        switch message {
        case .ping: return
        case .pairWant: return  // the other computer would like a pairing: this line is one already (§14.4)
        case .hello(let versions, _, _):
            guard SuperDropVersions.choose(peer: versions) != nil else { return finish(.failed(.version)) }
            guard SuperDropMessages.helloAdvertisesPairing(json) else { return finish(.failed(.peerError("pair"))) }
            helloTimer?.cancel()
            let engine = SuperDropPairingEngine(role: .initiator, me: me, peer: peer, queue: queue, timeoutSeconds: pairingSeconds) { [weak self] message in
                guard let self, !ended else { return }
                line.send(.control(SuperDropMessages.encode(message)))
            }
            engine.onCode = { [weak self] code in self?.onCode?(code) }
            engine.onResult = { [weak self] result in
                guard let self else { return }
                onResult?(result)
                switch result {
                case .failed: finish(.failed(.protocolViolation))
                case .timedOut: finish(.failed(.timedOut))
                default: finish(.pairingOnly)
                }
            }
            self.engine = engine
            engine.start(alone: true)
        case .error(let code, _, _):
            finish(code == "busy" ? .busy : .failed(.peerError(code)))
        case .pairNonce, .pairOpen, .pairMatch, .pair:
            guard let engine else { return finish(.failed(.protocolViolation)) }
            engine.received(message)
        default:
            finish(.failed(.protocolViolation))
        }
    }

    private func finish(_ outcome: SuperDropOutcome) {
        guard !ended else { return }
        ended = true
        helloTimer?.cancel()
        engine?.cancel()
        line.finish()
        let callback = onEnd
        onEnd = nil
        onCode = nil
        onResult = nil
        callback?(outcome)
    }
}
