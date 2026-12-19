import Foundation

/// How a transfer ended, for either side (NB2). The UI words, the test state and the log all come from this.
public enum SuperDropOutcome: Equatable, Sendable {
    /// Sender: the other computer has it and says so. Receiver: it is saved.
    case done
    /// The person on the receiving computer pressed Decline.
    case declined
    /// The receiving computer has no room.
    case noSpace
    /// The receiving computer had too many questions or connections open.
    case busy
    /// Nobody answered the question (sender: the line closed or 2 minutes passed with no answer; receiver: the 2 minutes ran out).
    case noAnswer
    /// The sender closed the line while the question was open.
    case senderGaveUp
    case cancelledByUser
    case cancelledByPeer
    case failed(SuperDropFailure)
}

public enum SuperDropFailure: Equatable, Sendable {
    /// The two apps share no protocol version.
    case version
    /// The bytes that arrived are not the file that was offered (size or SHA-256).
    case checksum
    /// The other side broke the rules of the rule book (a message out of turn, bytes before accept…).
    case protocolViolation
    /// The other side said it failed (`error` with a code).
    case peerError(String)
    case connectionLost
    case timedOut
    /// This computer could not read or write the file.
    case disk
    /// The key the other side showed is not the ID that was picked.
    case wrongComputer
}

/// What a machine asks the app to do.
public enum SuperDropAction: Equatable, Sendable {
    case send(SuperDropMessage)
    /// Receiver: show the question (`hasRoom` false: Accept is off).
    case ask(SuperDropOffer, hasRoom: Bool)
    /// Receiver: open the working file; pieces follow.
    case beginWriting(SuperDropOffer)
    /// Receiver: size is complete — check the SHA-256 and the size and answer `verified`.
    case verify
    /// Sender: send the pieces now, then `allSent`.
    case beginSending
    /// The transfer is over: close the line, remove what is half-written, tell the person.
    case finish(SuperDropOutcome)
}

/// The version both sides speak: the highest number in both lists, or `nil`.
public enum SuperDropVersions {
    public static let supported = [1]
    public static func choose(peer: [Int], mine: [Int] = supported) -> Int? { Set(peer).intersection(mine).max() }
}

// MARK: the receiving side

/// The conversation of the computer that is sent a file (rule book §9.4), as a pure machine: events in, actions out.
/// **No byte of the file is accepted before the person said yes** (`.receiving` is entered only by `userAccepted`).
public struct SuperDropReceiveMachine: Sendable {
    public enum Phase: Equatable, Sendable { case awaitHello, awaitOffer, asking, receiving, verifying, finished }

    public enum Event: Equatable, Sendable {
        case start
        case received(SuperDropMessage)
        /// A data frame arrived (offset and the number of bytes).
        case dataReceived(offset: UInt64, count: Int)
        /// A frame or message that is not one (§9.1, §9.2): bad length, unknown type, bad JSON, a missing field, an unknown `t`.
        case malformed
        case userAccepted, userDeclined, userCancelled
        /// The app has a question from this sender open already: answer `decline` with the reason `busy` (§9.5).
        case busy
        case answerTimeout, helloTimeout
        /// Nothing came for `SuperDropReceiving.idleSeconds` while the file was being received.
        case idleTimeout
        case verified(Bool)
        /// This computer could not write the file (disk full, folder gone…): tell the sender and end.
        case diskFailed
        case connectionClosed
    }

    public private(set) var phase = Phase.awaitHello
    public private(set) var offer: SuperDropOffer?
    public private(set) var bytesReceived: Int64 = 0
    public private(set) var peerVersion: Int?
    public private(set) var outcome: SuperDropOutcome?
    private let hello: SuperDropMessage
    private let freeBytes: Int64?

    public init(helloName: String, os: String, freeBytes: Int64?) {
        hello = .hello(versions: SuperDropVersions.supported, name: helloName, os: os)
        self.freeBytes = freeBytes
    }

    public mutating func handle(_ event: Event) -> [SuperDropAction] {
        guard phase != .finished else { return [] }
        switch event {
        case .start:
            return [.send(hello)]
        case .malformed:
            return end(.failed(.protocolViolation))
        case .helloTimeout:
            return phase == .awaitHello || phase == .awaitOffer ? end(.failed(.timedOut)) : []
        case .connectionClosed:
            switch phase {
            case .asking: return end(.senderGaveUp)
            case .awaitHello, .awaitOffer: return end(.failed(.connectionLost))
            default: return end(.failed(.connectionLost))
            }
        case .answerTimeout:
            return phase == .asking ? end(.noAnswer) : []
        case .idleTimeout:
            return phase == .receiving ? [.send(.error(code: "internal", id: offer?.id))] + end(.failed(.timedOut)) : []
        case .received(let message):
            return received(message)
        case .dataReceived(let offset, let count):
            // `Int64(exactly:)`: an offset of 2^63 or more is just "out of order", never a trap
            guard phase == .receiving, let offer, let start = Int64(exactly: offset), start == bytesReceived,
                bytesReceived + Int64(count) <= offer.size
            else {
                return end(.failed(.protocolViolation))  // bytes before accept, out of order or past the end
            }
            bytesReceived += Int64(count)
            return []
        case .userAccepted:
            guard phase == .asking, let offer else { return [] }
            phase = .receiving
            return [.send(.accept(id: offer.id)), .beginWriting(offer)]
        case .diskFailed:
            return [.send(.error(code: "disk", id: offer?.id))] + end(.failed(.disk))
        case .busy:
            guard phase == .asking, let offer else { return [] }
            return [.send(.decline(id: offer.id, reason: .busy))] + end(.busy)
        case .userDeclined:
            guard phase == .asking, let offer else { return [] }
            return [.send(.decline(id: offer.id, reason: nil))] + end(.declined)
        case .userCancelled:
            guard let offer, phase == .asking || phase == .receiving || phase == .verifying else { return end(.cancelledByUser) }
            return [.send(.cancel(id: offer.id))] + end(.cancelledByUser)
        case .verified(let good):
            guard phase == .verifying, let offer else { return [] }
            if good { return [.send(.saved(id: offer.id))] + end(.done) }
            return [.send(.error(code: "checksum", id: offer.id))] + end(.failed(.checksum))
        }
    }

    private mutating func received(_ message: SuperDropMessage) -> [SuperDropAction] {
        switch (phase, message) {
        case (.awaitHello, .hello(let versions, _, _)):
            guard let version = SuperDropVersions.choose(peer: versions) else {
                return [.send(.error(code: "version", id: nil))] + end(.failed(.version))
            }
            peerVersion = version
            phase = .awaitOffer
            return []
        case (.awaitOffer, .offer(let offer)):
            self.offer = offer
            guard SuperDropReceiving.hasRoom(size: offer.size, available: freeBytes) else {
                return [.ask(offer, hasRoom: false), .send(.decline(id: offer.id, reason: .space))] + end(.noSpace)
            }
            phase = .asking
            return [.ask(offer, hasRoom: true)]
        case (.asking, .cancel(let id)) where id == offer?.id, (.receiving, .cancel(let id)) where id == offer?.id:
            return end(.cancelledByPeer)
        case (.receiving, .done(let id)) where id == offer?.id:
            guard bytesReceived == offer?.size else { return [.send(.error(code: "size", id: id))] + end(.failed(.checksum)) }
            phase = .verifying
            return [.verify]
        case (_, .error(let code, _)):
            return end(.failed(.peerError(code)))
        default:
            return end(.failed(.protocolViolation))
        }
    }

    private mutating func end(_ outcome: SuperDropOutcome) -> [SuperDropAction] {
        phase = .finished
        self.outcome = outcome
        return [.finish(outcome)]
    }
}

// MARK: the sending side

/// The conversation of the computer that sends a file (rule book §9.4). The offer is ready (the file is hashed) when the machine is made.
public struct SuperDropSendMachine: Sendable {
    public enum Phase: Equatable, Sendable { case awaitHello, awaitAnswer, sending, awaitSaved, finished }

    public enum Event: Equatable, Sendable {
        case start
        case received(SuperDropMessage)
        case malformed
        /// Every piece has gone out.
        case allSent
        case userCancelled
        case answerTimeout
        case helloTimeout
        /// The other computer has taken nothing for `SuperDropReceiving.idleSeconds` while the pieces went out or the `saved` was awaited.
        case idleTimeout
        case connectionClosed
        /// The key the line showed is not the ID the person picked (the TLS check said no).
        case wrongComputer
        /// The file could not be read to the end (gone, shorter than offered).
        case diskFailed
    }

    public private(set) var phase = Phase.awaitHello
    public let offer: SuperDropOffer
    public private(set) var outcome: SuperDropOutcome?
    public private(set) var peerVersion: Int?
    private let hello: SuperDropMessage

    public init(offer: SuperDropOffer, helloName: String, os: String) {
        self.offer = offer
        hello = .hello(versions: SuperDropVersions.supported, name: helloName, os: os)
    }

    public mutating func handle(_ event: Event) -> [SuperDropAction] {
        guard phase != .finished else { return [] }
        switch event {
        case .start:
            return [.send(hello)]
        case .wrongComputer:
            return end(.failed(.wrongComputer))
        case .diskFailed:
            return phase == .sending ? [.send(.cancel(id: offer.id))] + end(.failed(.disk)) : end(.failed(.disk))
        case .malformed:
            return end(.failed(.protocolViolation))
        case .helloTimeout:
            return phase == .awaitHello ? end(.failed(.timedOut)) : []
        case .answerTimeout:
            return phase == .awaitAnswer ? end(.noAnswer) : []
        case .idleTimeout:
            return phase == .sending || phase == .awaitSaved ? [.send(.cancel(id: offer.id))] + end(.failed(.timedOut)) : []
        case .connectionClosed:
            // the receiver closes the line when its question runs out (§9.6): to the sender that is "no answer"
            return phase == .awaitAnswer ? end(.noAnswer) : end(.failed(.connectionLost))
        case .userCancelled:
            switch phase {
            case .awaitHello: return end(.cancelledByUser)
            default: return [.send(.cancel(id: offer.id))] + end(.cancelledByUser)
            }
        case .allSent:
            guard phase == .sending else { return [] }
            phase = .awaitSaved
            return [.send(.done(id: offer.id))]
        case .received(let message):
            return received(message)
        }
    }

    private mutating func received(_ message: SuperDropMessage) -> [SuperDropAction] {
        switch (phase, message) {
        case (.awaitHello, .hello(let versions, _, _)):
            guard let version = SuperDropVersions.choose(peer: versions) else {
                return [.send(.error(code: "version", id: nil))] + end(.failed(.version))
            }
            peerVersion = version
            phase = .awaitAnswer
            return [.send(.offer(offer))]
        case (.awaitAnswer, .accept(let id)) where id == offer.id:
            phase = .sending
            return [.beginSending]
        case (.awaitAnswer, .decline(let id, let reason)) where id == offer.id:
            switch reason {
            case .space: return end(.noSpace)
            case .busy: return end(.busy)
            case nil: return end(.declined)
            }
        case (.awaitAnswer, .cancel(let id)) where id == offer.id, (.sending, .cancel(let id)) where id == offer.id,
            (.awaitSaved, .cancel(let id)) where id == offer.id:
            return end(.cancelledByPeer)
        case (.awaitSaved, .saved(let id)) where id == offer.id:
            return end(.done)
        case (_, .error(let code, _)):
            switch code {
            case "space": return end(.noSpace)
            case "busy": return end(.busy)
            case "version": return end(.failed(.version))
            default: return end(.failed(.peerError(code)))
            }
        default:
            return end(.failed(.protocolViolation))
        }
    }

    private mutating func end(_ outcome: SuperDropOutcome) -> [SuperDropAction] {
        phase = .finished
        self.outcome = outcome
        return [.finish(outcome)]
    }
}
