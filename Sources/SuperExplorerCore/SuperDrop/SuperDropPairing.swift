import CryptoKit
import Foundation

/// NB7 (rule book §14): the code two people compare, and the commitment that makes it worth comparing.
public enum SuperDropPairCode {
    public static let codeDomain = Array("superdrop-pair-v1".utf8)
    public static let commitDomain = Array("superdrop-pair-commit-v1".utf8)
    public static let nonceBytes = 32
    /// How long a pairing may take from the first message (§14.6).
    public static let timeoutSeconds = 120

    /// SHA-256("superdrop-pair-commit-v1" ‖ ID_I ‖ ID_R ‖ nonce_I) (§14.3).
    public static func commitment(initiator: SuperDropID, responder: SuperDropID, nonce: [UInt8]) -> [UInt8] {
        Array(SHA256.hash(data: commitDomain + initiator.bytes + responder.bytes + nonce))
    }

    /// The six digits (§14.4): the first four bytes of SHA-256("superdrop-pair-v1" ‖ ID_I ‖ ID_R ‖ nonce_I ‖ nonce_R), big-endian, modulo 10^6.
    public static func code(initiator: SuperDropID, responder: SuperDropID, nonceInitiator: [UInt8], nonceResponder: [UInt8]) -> UInt32 {
        let digest = Array(SHA256.hash(data: codeDomain + initiator.bytes + responder.bytes + nonceInitiator + nonceResponder))
        let value = digest[0..<4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return value % 1_000_000
    }

    /// "482 913": six digits, zero-padded, a space between the two groups of three (§14.4).
    public static func display(_ code: UInt32) -> String {
        let digits = String(format: "%06d", code)
        return String(digits.prefix(3)) + " " + String(digits.suffix(3))
    }

    public static func randomNonce() -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0..<nonceBytes).map { _ in UInt8.random(in: 0...255, using: &generator) }
    }
}

/// What a pairing ended as.
public enum SuperDropPairingResult: Equatable, Sendable {
    /// Both people pressed "They match" (§14.5).
    case trusted
    /// Somebody pressed "They don't match" (`byMe`: this side's person did). Nothing is stored.
    case rejected(byMe: Bool)
    /// The other side broke the rules (a bad opening, a message out of turn, a repeat): the line is closed, nothing is stored.
    case failed
    /// Two minutes passed with no result: nothing is stored.
    case timedOut
    /// The line closed (or the conversation was put away) before a result: nothing is stored.
    case lineEnded
}

/// One pairing, as a pure machine (§14.3–§14.6): the messages in, the messages and shown things out. The initiator is the side that opened the line.
public struct SuperDropPairingMachine: Sendable {
    public enum Role: Sendable, Equatable { case initiator, responder }

    public enum Event: Sendable, Equatable {
        /// The initiator begins (`alone`: no offer will follow on this line).
        case start(alone: Bool)
        case received(SuperDropMessage)
        /// This side's person pressed "They match" (`true`) or "They don't match" (`false`).
        case press(Bool)
        case timeout
    }

    public enum Action: Sendable, Equatable {
        case send(SuperDropMessage)
        /// The code is known: show it (grouped as `SuperDropPairCode.display`).
        case showCode(String)
        case finish(SuperDropPairingResult)
    }

    public enum Phase: Sendable, Equatable {
        case idle
        /// Initiator: the commitment is out, the other nonce is awaited.
        case awaitNonce
        /// Responder: the nonce is out, the opening is awaited.
        case awaitOpen
        /// The code is shown; the presses are awaited.
        case comparing
        case finished
    }

    public let role: Role
    public let me: SuperDropID
    public let peer: SuperDropID
    public private(set) var phase = Phase.idle
    public private(set) var code: String?
    public private(set) var alone = false
    public private(set) var result: SuperDropPairingResult?
    public private(set) var myPress: Bool?
    public private(set) var peerPress: Bool?
    private let nonce: [UInt8]
    private var peerCommit: [UInt8]?
    private var peerNonce: [UInt8]?

    public init(role: Role, me: SuperDropID, peer: SuperDropID, nonce: [UInt8]) {
        self.role = role
        self.me = me
        self.peer = peer
        self.nonce = nonce
    }

    private var initiatorID: SuperDropID { role == .initiator ? me : peer }
    private var responderID: SuperDropID { role == .initiator ? peer : me }

    public mutating func handle(_ event: Event) -> [Action] {
        guard phase != .finished else { return [] }
        switch event {
        case .start(let alone):
            guard role == .initiator, phase == .idle else { return [] }
            self.alone = alone
            phase = .awaitNonce
            let commit = SuperDropPairCode.commitment(initiator: me, responder: peer, nonce: nonce)
            return [.send(.pair(commit: SuperDropHex.encode(commit), alone: alone))]
        case .timeout:
            return end(.timedOut)
        case .press(let ok):
            guard phase == .comparing, myPress == nil else { return [] }  // nothing to compare yet, or already answered
            myPress = ok
            var actions: [Action] = [.send(.pairMatch(ok: ok))]
            if !ok { return actions + end(.rejected(byMe: true)) }
            if peerPress == true { actions += end(.trusted) }
            return actions
        case .received(let message):
            return received(message)
        }
    }

    private mutating func received(_ message: SuperDropMessage) -> [Action] {
        switch (message, role, phase) {
        case (.pair(let commit, let alone), .responder, .idle):
            guard let bytes = SuperDropHex.decode(commit), bytes.count == 32 else { return end(.failed) }
            peerCommit = bytes
            self.alone = alone
            phase = .awaitOpen
            return [.send(.pairNonce(nonce: SuperDropHex.encode(nonce)))]
        case (.pairNonce(let text), .initiator, .awaitNonce):
            // a nonce that is this side's own, handed back, is a reflection and no answer
            guard let bytes = SuperDropHex.decode(text), bytes.count == SuperDropPairCode.nonceBytes, bytes != nonce else { return end(.failed) }
            peerNonce = bytes
            phase = .comparing
            return [.send(.pairOpen(nonce: SuperDropHex.encode(nonce))), .showCode(computeCode())]
        case (.pairOpen(let text), .responder, .awaitOpen):
            guard let bytes = SuperDropHex.decode(text), bytes.count == SuperDropPairCode.nonceBytes, let peerCommit,
                SuperDropPairCode.commitment(initiator: peer, responder: me, nonce: bytes) == peerCommit
            else { return end(.failed) }  // a commitment that does not open closes the line (§14.3)
            peerNonce = bytes
            phase = .comparing
            return [.showCode(computeCode())]
        case (.pairMatch(let ok), _, .comparing):
            guard peerPress == nil else { return end(.failed) }  // one answer from the other side, ever
            peerPress = ok
            if !ok { return end(.rejected(byMe: false)) }
            if myPress == true { return end(.trusted) }
            return []
        default:
            return end(.failed)  // a repeat, a message from the wrong side or out of turn
        }
    }

    private mutating func computeCode() -> String {
        let nonceI = role == .initiator ? nonce : (peerNonce ?? [])
        let nonceR = role == .initiator ? (peerNonce ?? []) : nonce
        let value = SuperDropPairCode.code(initiator: initiatorID, responder: responderID, nonceInitiator: nonceI, nonceResponder: nonceR)
        let text = SuperDropPairCode.display(value)
        code = text
        return text
    }

    private mutating func end(_ result: SuperDropPairingResult) -> [Action] {
        phase = .finished
        self.result = result
        return [.finish(result)]
    }
}

/// The machine on one line: sends its messages, shows the code and the result through callbacks, and ends the pairing after two minutes.
/// **Everything runs on `queue`** (the line's), like the sessions it belongs to.
public final class SuperDropPairingEngine: @unchecked Sendable {  // confined to `queue`
    private var machine: SuperDropPairingMachine
    private let queue: DispatchQueue
    private let send: (SuperDropMessage) -> Void
    private var timer: DispatchWorkItem?
    private let timeoutSeconds: Double
    /// The code, as soon as both nonces are known.
    public var onCode: ((String) -> Void)?
    /// How it ended; called once.
    public var onResult: ((SuperDropPairingResult) -> Void)?

    public init(
        role: SuperDropPairingMachine.Role, me: SuperDropID, peer: SuperDropID, queue: DispatchQueue,
        nonce: [UInt8] = SuperDropPairCode.randomNonce(), timeoutSeconds: Double = Double(SuperDropPairCode.timeoutSeconds),
        send: @escaping (SuperDropMessage) -> Void
    ) {
        machine = SuperDropPairingMachine(role: role, me: me, peer: peer, nonce: nonce)
        self.queue = queue
        self.send = send
        self.timeoutSeconds = timeoutSeconds
    }

    public var role: SuperDropPairingMachine.Role { machine.role }
    public var code: String? { machine.code }
    public var phase: SuperDropPairingMachine.Phase { machine.phase }
    public var result: SuperDropPairingResult? { machine.result }
    public var isAlone: Bool { machine.alone }
    public var myPress: Bool? { machine.myPress }
    public var peerPress: Bool? { machine.peerPress }
    public var hasStarted: Bool { machine.phase != .idle }

    public func start(alone: Bool) { run(machine.handle(.start(alone: alone))) }

    /// A pairing message from the other side; `false` when `message` is not one.
    @discardableResult
    public func received(_ message: SuperDropMessage) -> Bool {
        switch message {
        case .pair, .pairNonce, .pairOpen, .pairMatch:
            run(machine.handle(.received(message)))
            return true
        default: return false
        }
    }

    public func press(_ ok: Bool) { run(machine.handle(.press(ok))) }
    /// The line is going away: a pairing with no result yet ends as `.lineEnded` (once), and nothing is stored.
    public func cancel() {
        timer?.cancel()
        timer = nil
        guard machine.result == nil, let callback = onResult else { return }
        onResult = nil
        callback(.lineEnded)
    }
    /// A pairing that has begun and has no result yet.
    public var isRunning: Bool { machine.phase != .idle && machine.phase != .finished && machine.result == nil }

    private func run(_ actions: [SuperDropPairingMachine.Action]) {
        for action in actions {
            switch action {
            case .send(let message):
                send(message)
                arm()
            case .showCode(let text):
                onCode?(text)
            case .finish(let result):
                timer?.cancel()
                timer = nil
                let callback = onResult
                onResult = nil
                callback?(result)
            }
        }
    }

    private func arm() {
        guard timer == nil, machine.phase != .finished else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            run(machine.handle(.timeout))
        }
        timer = item
        queue.asyncAfter(deadline: .now() + timeoutSeconds, execute: item)
    }
}
