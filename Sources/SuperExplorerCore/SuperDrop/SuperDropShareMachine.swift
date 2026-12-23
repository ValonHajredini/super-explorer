import Foundation

// NB14 (rule book §21.6): one Wi-Fi share as a pure machine on top of the sealed channel — the offer, NB7's code and the two presses, and only then the
// password. Events in, actions out; the clock and the radio are the caller's.

/// How a share ended. `passwordSent` is the one number that may be shown or kept: whether the password left the sharer (never the password, never its length).
public struct SuperDropShareOutcome: Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        /// This side's person said no.
        case declinedByMe
        /// The other side's person said no.
        case declinedByThem
        /// The codes did not match, or the other side did not open its commitment.
        case pairingFailed
        case timedOut
        /// The channel ended before the password was written.
        case channelBroken
        /// The other side broke the rules of §21.
        case protocolError
        /// The password message was wrong (a name or kind that is not the offer, a password of a wrong shape).
        case badPassword
    }

    public enum Kind: Equatable, Sendable {
        /// The joiner joined (the sharer was told so).
        case joined
        /// The password never left the sharer.
        case notSent(Reason)
        /// The password arrived and joining did not work.
        case joinFailed(SuperDropWifiJoinFailure)
        /// Sharer only: the password was written and nothing more was heard (no answer, or the channel ended).
        case sentUnconfirmed
    }

    public let kind: Kind

    public init(_ kind: Kind) { self.kind = kind }

    public var passwordSent: Bool {
        switch kind {
        case .notSent: false
        case .joined, .joinFailed, .sentUnconfirmed: true
        }
    }

    public var succeeded: Bool { kind == .joined }
}

public struct SuperDropShareMachine: Sendable {
    public enum Role: Sendable, Equatable { case sharer, joiner }

    public enum Event: Sendable, Equatable {
        /// Sharer: the channel is up; offer and begin the code.
        case start
        case received(SuperDropSharePlain)
        /// Sharer: "They match" / "They don't match". Joiner: "Join" / "Not Now".
        case press(Bool)
        /// Joiner: the join this side asked for has ended (`nil` = joined).
        case joinResult(SuperDropWifiJoinFailure?)
        case timeout
        case closed
    }

    public enum Action: Sendable, Equatable {
        case send(SuperDropSharePlain)
        /// Joiner: what is being offered (shown with the code).
        case showOffer(SuperDropWifiOffer)
        case showCode(String)
        /// Joiner: join with this; whoever runs it wipes `payload.secret` afterwards (the machine does too, at the end).
        case join(SuperDropWifiPayload)
        case finish(SuperDropShareOutcome)
    }

    public enum Phase: Sendable, Equatable {
        case idle
        /// The offer is out or in, the code is being compared.
        case pairing
        /// Joiner: both pressed; the password is awaited.
        case awaitSecret
        /// Sharer: the password is written; its acknowledgement is awaited.
        case awaitAck
        /// Sharer: acknowledged; the result of the join is awaited. Joiner: joining.
        case awaitJoin
        case finished
    }

    public let role: Role
    public private(set) var phase = Phase.idle
    public private(set) var outcome: SuperDropShareOutcome?
    public private(set) var offer: SuperDropWifiOffer?
    public var code: String? { pairing.code }
    public var pairingResult: SuperDropPairingResult? { pairing.result }
    public private(set) var passwordWritten = false
    private var pairing: SuperDropPairingMachine
    private let secret: SuperDropWifiSecret?
    private var received: SuperDropWifiSecret?

    /// The sharer: `offer` and `secret` (what the person typed) are fixed; the sharer opens the pairing (it is NB7's initiator).
    public init(sharing offer: SuperDropWifiOffer, secret: SuperDropWifiSecret, me: SuperDropID, peer: SuperDropID, nonce: [UInt8] = SuperDropPairCode.randomNonce()) {
        role = .sharer
        self.offer = offer
        self.secret = secret
        pairing = SuperDropPairingMachine(role: .initiator, me: me, peer: peer, nonce: nonce)
    }

    /// The joiner: it learns the offer from the sharer (it is NB7's responder).
    public init(joiningAs me: SuperDropID, peer: SuperDropID, nonce: [UInt8] = SuperDropPairCode.randomNonce()) {
        role = .joiner
        secret = nil
        pairing = SuperDropPairingMachine(role: .responder, me: me, peer: peer, nonce: nonce)
    }

    public var isFinished: Bool { phase == .finished }

    public mutating func handle(_ event: Event) -> [Action] {
        guard phase != .finished else { return [] }
        switch event {
        case .start:
            guard role == .sharer, phase == .idle, let offer else { return [] }
            phase = .pairing
            return [.send(.offer(offer))] + map(pairing.handle(.start(alone: false)))
        case .press(let ok):
            guard phase == .pairing else { return [] }
            return map(pairing.handle(.press(ok)))
        case .received(let message):
            return receive(message)
        case .joinResult(let failure):
            guard role == .joiner, phase == .awaitJoin else { return [] }
            return [.send(.joined(failure))] + end(failure.map { .joinFailed($0) } ?? .joined)
        case .timeout:
            return ended(by: .timedOut)
        case .closed:
            return ended(by: .channelBroken)
        }
    }

    // MARK: the pairing's actions

    private mutating func map(_ actions: [SuperDropPairingMachine.Action]) -> [Action] {
        var out: [Action] = []
        for action in actions {
            switch action {
            case .send(let message): out.append(.send(.pair(message)))
            case .showCode(let text):
                if role == .joiner, let offer { out.append(.showOffer(offer)) }
                out.append(.showCode(text))
            case .finish(let result):
                switch result {
                case .trusted:
                    switch role {
                    case .sharer:
                        // **Both people pressed: only now does the password leave** (§21.6).
                        if let offer, let secret {
                            phase = .awaitAck
                            passwordWritten = true
                            out.append(.send(.secret(SuperDropWifiPayload(offer: offer, secret: secret))))
                        }
                    case .joiner:
                        phase = .awaitSecret
                    }
                case .rejected(let byMe): out += end(.notSent(byMe ? .declinedByMe : .declinedByThem))
                case .failed: out += end(.notSent(.pairingFailed))
                case .timedOut: out += end(.notSent(.timedOut))
                case .lineEnded: out += end(.notSent(.channelBroken))
                }
            }
        }
        return out
    }

    // MARK: messages

    private mutating func receive(_ message: SuperDropSharePlain) -> [Action] {
        switch (role, phase, message) {
        case (.joiner, .idle, .offer(let offered)):
            guard SuperDropShareRules.ssidProblem(offered.ssid) == nil else { return end(.notSent(.protocolError)) }
            offer = offered
            phase = .pairing
            return []
        case (_, .pairing, .pair(let pair)):
            if role == .joiner && offer == nil { return end(.notSent(.protocolError)) }
            return map(pairing.handle(.received(pair)))
        case (.joiner, .awaitSecret, .secret(let payload)):
            received = payload.secret
            guard let offer, payload.offer == offer else { return end(.notSent(.badPassword)) }
            let bytes = payload.secret.withBytes { $0 }
            switch offer.security {
            case .personal: if SuperDropShareRules.passwordProblem(bytes) != nil { return end(.notSent(.badPassword)) }
            case .open: if !bytes.isEmpty { return end(.notSent(.badPassword)) }
            }
            phase = .awaitJoin
            return [.send(.ack), .join(payload)]
        case (.sharer, .awaitAck, .ack):
            secret?.wipe()
            phase = .awaitJoin
            return []
        case (.sharer, .awaitAck, .joined(let failure)), (.sharer, .awaitJoin, .joined(let failure)):
            return end(failure.map { .joinFailed($0) } ?? .joined)
        case (_, _, .secret(let payload)):
            payload.secret.wipe()  // a password nobody was waiting for
            return end(.notSent(.protocolError))
        default:
            return end(.notSent(.protocolError))
        }
    }

    // MARK: ends

    private mutating func ended(by reason: SuperDropShareOutcome.Reason) -> [Action] {
        switch phase {
        case .idle, .pairing, .awaitSecret:
            return end(.notSent(reason))
        case .awaitAck, .awaitJoin:
            switch role {
            case .sharer: return end(.sentUnconfirmed)
            case .joiner: return end(.joinFailed(.failed))
            }
        case .finished:
            return []
        }
    }

    private mutating func end(_ kind: SuperDropShareOutcome.Kind) -> [Action] {
        guard phase != .finished else { return [] }
        var kind = kind
        // a password that was written has left, whatever else went wrong afterwards
        if passwordWritten, case .notSent = kind { kind = .sentUnconfirmed }
        phase = .finished
        secret?.wipe()
        received?.wipe()
        let result = SuperDropShareOutcome(kind)
        outcome = result
        return [.finish(result)]
    }
}
