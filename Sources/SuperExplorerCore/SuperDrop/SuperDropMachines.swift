import Foundation

/// How a transfer ended, for either side (NB2). The UI words, the test state and the log all come from this.
public enum SuperDropOutcome: Equatable, Sendable {
    /// Sender: the other computer has it and says so. Receiver: it is saved.
    case done
    /// The person on the receiving computer pressed Decline.
    case declined
    /// The receiving computer has no room.
    case noSpace
    /// A file of the transfer is bigger than the receiving volume can hold (`max`: how big a file may be there, if it said).
    case tooLarge(max: Int64?)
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
    /// The bytes that arrived are not what was offered (a file's size or SHA-256).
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
    /// Receiver: show the question (`hasRoom` false: Accept is off). `limit`: the question is shown because a file is over what the volume can hold (§10.3).
    case ask(SuperDropOffer, hasRoom: Bool, limit: Int64? = nil)
    /// Receiver: the person said yes and the list is complete and good — make the working tree (the app opens its working place).
    case beginWriting(SuperDropOffer)
    /// Receiver: file entry `index` of the list begins — open it (size from the list).
    case openFile(index: Int)
    /// Receiver: file `index` is complete — its bytes and size are as the list said; compare its SHA-256 with `sha256` and answer `fileChecked`.
    case checkFile(index: Int, sha256: String)
    /// Receiver: every file is whole and checked — land the top-level items and answer `verified`.
    case verify
    /// Sender: send the list now (`part`s of it, after the offer).
    case sendList
    /// Sender: the receiver accepted — send the files now, then `allSent`.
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

/// The conversation of the computer that is sent files and folders (rule book §9.3), as a pure machine: events in, actions out.
/// **No byte of any file is accepted before the person said yes** (`.receiving` is entered only after `userAccepted` AND the last list part).
public struct SuperDropReceiveMachine: Sendable {
    public enum Phase: Equatable, Sendable { case awaitHello, awaitOffer, asking, receiving, verifying, finished }

    public enum Event: Equatable, Sendable {
        case start
        case received(SuperDropMessage)
        /// A data frame arrived (offset within the current file and the number of bytes).
        case dataReceived(offset: UInt64, count: Int)
        /// A frame or message that is not one (§9.1, §9.2): bad length, unknown type, bad JSON, a missing field, an unknown `t`.
        case malformed
        case userAccepted, userDeclined, userCancelled
        /// The app has a question from this sender open already: answer `decline` with the reason `busy` (§9.3 rule 8).
        case busy
        case answerTimeout, helloTimeout
        /// Nothing came for `SuperDropReceiving.idleSeconds` while the files were being received.
        case idleTimeout
        /// The app compared a file's SHA-256 (`checkFile`).
        case fileChecked(Bool)
        /// The landing of the items (`verify`) worked or not.
        case verified(Bool)
        /// This computer could not write (disk full, folder gone…): tell the sender and end.
        case diskFailed
        case connectionClosed
    }

    public private(set) var phase = Phase.awaitHello
    public private(set) var offer: SuperDropOffer?
    /// The list as far as it has arrived (checked entry by entry).
    public private(set) var list: SuperDropList?
    /// Bytes of finished files plus the bytes of the file being written.
    public private(set) var bytesReceived: Int64 = 0
    public private(set) var filesDone = 0
    /// The list index of the file being written.
    public private(set) var currentFile: Int?
    public private(set) var currentBytes: Int64 = 0
    public private(set) var peerVersion: Int?
    public private(set) var outcome: SuperDropOutcome?
    private let hello: SuperDropMessage
    private let freeBytes: Int64?
    private let maxFileSize: Int64?
    private let rules: SuperDropNameRules
    private let destinationLength: Int
    private var acceptedByPerson = false
    /// Where in `list.entries` the search for the next file entry goes on.
    private var cursor = 0

    /// `maxFileSize`: the biggest file the volume it writes to can hold (`nil` = not known: the write itself will say). `rules`, `destinationLength`: the name rules
    /// of the system it runs on and the length of the destination folder's path, in that system's units (§11).
    public init(
        helloName: String, os: String, freeBytes: Int64?, maxFileSize: Int64? = nil, rules: SuperDropNameRules = .mac, destinationLength: Int = 0
    ) {
        hello = .hello(versions: SuperDropVersions.supported, name: helloName, os: os)
        self.freeBytes = freeBytes
        self.maxFileSize = maxFileSize
        self.rules = rules
        self.destinationLength = destinationLength
    }

    /// What the list changed in the names (nil: nothing, or no list yet) — what `saved` tells the sender.
    public var namesReport: SuperDropNamesReport? {
        guard let list, list.changedCount > 0 else { return nil }
        return SuperDropNamesReport(count: list.changedCount, changes: list.changes)
    }

    /// The person said yes and it is waiting for the rest of the list.
    public var isAcceptPending: Bool { acceptedByPerson && phase == .asking }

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
            return phase == .asking ? end(.senderGaveUp) : end(.failed(.connectionLost))
        case .answerTimeout:
            return phase == .asking ? end(.noAnswer) : []
        case .idleTimeout:
            // also while the person has said yes and the rest of the list is still to come: that wait must not be endless either
            return phase == .receiving || isAcceptPending ? [.send(.error(code: "internal", id: offer?.id))] + end(.failed(.timedOut)) : []
        case .received(let message):
            return received(message)
        case .dataReceived(let offset, let count):
            // `Int64(exactly:)`: an offset of 2^63 or more is just "out of order", never a trap
            guard phase == .receiving, let list, let file = currentFile, let start = Int64(exactly: offset), start == currentBytes,
                currentBytes + Int64(count) <= list.entries[file].streamSize
            else {
                return end(.failed(.protocolViolation))  // bytes before accept, outside a file, out of order or past the file's end
            }
            currentBytes += Int64(count)
            bytesReceived += Int64(count)
            return []
        case .userAccepted:
            guard phase == .asking, !acceptedByPerson, let offer else { return [] }
            acceptedByPerson = true
            guard list?.isComplete == true else { return [] }  // the accept goes out with the last part
            return beginReceiving(offer)
        case .diskFailed:
            return [.send(.error(code: "disk", id: offer?.id, index: currentFile))] + end(.failed(.disk))
        case .busy:
            guard phase == .asking, let offer else { return [] }
            return [.send(.decline(id: offer.id, reason: .busy))] + end(.busy)
        case .userDeclined:
            guard phase == .asking, let offer else { return [] }
            return [.send(.decline(id: offer.id, reason: nil))] + end(.declined)
        case .userCancelled:
            guard let offer, phase == .asking || phase == .receiving || phase == .verifying else { return end(.cancelledByUser) }
            return [.send(.cancel(id: offer.id, reason: .person))] + end(.cancelledByUser)
        case .fileChecked(let good):
            guard phase == .receiving, let file = currentFile, let offer else { return [] }
            guard good else { return [.send(.error(code: "checksum", id: offer.id, index: file))] + end(.failed(.checksum)) }
            filesDone += 1
            currentFile = nil
            currentBytes = 0
            return []
        case .verified(let good):
            guard phase == .verifying, let offer else { return [] }
            if good { return [.send(.saved(id: offer.id, names: namesReport))] + end(.done) }
            return [.send(.error(code: "disk", id: offer.id))] + end(.failed(.disk))
        }
    }

    private mutating func beginReceiving(_ offer: SuperDropOffer) -> [SuperDropAction] {
        phase = .receiving
        return [.send(.accept(id: offer.id)), .beginWriting(offer)]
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
            // a file the volume can never hold is the more specific reason, so it is said before "not enough space"
            if let maxFileSize, offer.largest > maxFileSize {
                return [.ask(offer, hasRoom: false, limit: maxFileSize), .send(.decline(id: offer.id, reason: .size, max: maxFileSize))] + end(.tooLarge(max: maxFileSize))
            }
            guard SuperDropReceiving.hasRoom(size: offer.size, available: freeBytes) else {
                return [.ask(offer, hasRoom: false), .send(.decline(id: offer.id, reason: .space))] + end(.noSpace)
            }
            list = SuperDropList(offer: offer, rules: rules, destinationLength: destinationLength)
            phase = .asking
            return [.ask(offer, hasRoom: true)]
        case (.asking, .list(let id, let part, let entries, let last)) where id == offer?.id:
            guard var current = list, !current.isComplete else { return end(.failed(.protocolViolation)) }
            list = nil
            if current.add(part: part, entries: entries, last: last) != nil { return end(.failed(.protocolViolation)) }
            list = current
            // a sender may have said nothing (or less) about its biggest file: the list itself is the proof
            if last, let maxFileSize, current.largestFile > maxFileSize, let offer {
                return [.send(.decline(id: offer.id, reason: .size, max: maxFileSize))] + end(.tooLarge(max: maxFileSize))
            }
            if last, acceptedByPerson, let offer { return beginReceiving(offer) }
            return []
        case (.asking, .cancel(let id, _)) where id == offer?.id, (.receiving, .cancel(let id, _)) where id == offer?.id:
            return end(.cancelledByPeer)
        case (.verifying, .cancel(let id, _)) where id == offer?.id:
            return end(.cancelledByPeer)
        case (.receiving, .file(let id, let index)) where id == offer?.id:
            guard currentFile == nil, let list else { return end(.failed(.protocolViolation)) }
            while cursor < list.entries.count, !list.entries[cursor].isFile { cursor += 1 }  // the next file entry
            guard cursor < list.entries.count, cursor == index else { return end(.failed(.protocolViolation)) }
            cursor += 1
            currentFile = index
            currentBytes = 0
            return [.openFile(index: index)]
        case (.receiving, .fileEnd(let id, let index, let sha256)) where id == offer?.id:
            guard let list, let file = currentFile, file == index else { return end(.failed(.protocolViolation)) }
            guard currentBytes == list.entries[file].streamSize else {
                return [.send(.error(code: "size", id: id, index: index))] + end(.failed(.checksum))
            }
            return [.checkFile(index: index, sha256: sha256)]
        case (.receiving, .done(let id)) where id == offer?.id:
            guard currentFile == nil, let list, filesDone == list.fileCount, bytesReceived == list.totalSize else {
                return end(.failed(.protocolViolation))
            }
            phase = .verifying
            return [.verify]
        case (_, .error(let code, _, _)):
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

/// The conversation of the computer that sends (rule book §9.3). The offer and the list are ready (the walk is done) when the machine is
/// made; the session sends the parts of the list right after the offer and the files after `accept`.
public struct SuperDropSendMachine: Sendable {
    public enum Phase: Equatable, Sendable { case awaitHello, awaitAnswer, sending, awaitSaved, finished }

    public enum Event: Equatable, Sendable {
        case start
        case received(SuperDropMessage)
        case malformed
        /// Every file has gone out.
        case allSent
        case userCancelled
        case answerTimeout
        case helloTimeout
        /// The other computer has taken nothing for `SuperDropReceiving.idleSeconds` while the files went out or the `saved` was awaited.
        case idleTimeout
        case connectionClosed
        /// The key the line showed is not the ID the person picked (the TLS check said no).
        case wrongComputer
        /// A file could not be read to the end (gone, shorter or longer than listed).
        case diskFailed
    }

    public private(set) var phase = Phase.awaitHello
    public let offer: SuperDropOffer
    public private(set) var outcome: SuperDropOutcome?
    public private(set) var peerVersion: Int?
    /// What the receiver said it changed in the names (from its `saved`; nil = nothing, or it did not say).
    public private(set) var peerNames: SuperDropNamesReport?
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
            return phase == .sending ? [.send(.cancel(id: offer.id, reason: .disk))] + end(.failed(.disk)) : end(.failed(.disk))
        case .malformed:
            return end(.failed(.protocolViolation))
        case .helloTimeout:
            return phase == .awaitHello ? end(.failed(.timedOut)) : []
        case .answerTimeout:
            return phase == .awaitAnswer ? end(.noAnswer) : []
        case .idleTimeout:
            return phase == .sending || phase == .awaitSaved ? [.send(.cancel(id: offer.id))] + end(.failed(.timedOut)) : []
        case .connectionClosed:
            // the receiver closes the line when its question runs out (§9.3 rule 9): to the sender that is "no answer"
            return phase == .awaitAnswer ? end(.noAnswer) : end(.failed(.connectionLost))
        case .userCancelled:
            switch phase {
            case .awaitHello: return end(.cancelledByUser)
            default: return [.send(.cancel(id: offer.id, reason: .person))] + end(.cancelledByUser)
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
            return [.send(.offer(offer)), .sendList]
        case (.awaitAnswer, .accept(let id)) where id == offer.id:
            phase = .sending
            return [.beginSending]
        case (.awaitAnswer, .decline(let id, let reason, let max)) where id == offer.id:
            switch reason {
            case .space: return end(.noSpace)
            case .busy: return end(.busy)
            case .size: return end(.tooLarge(max: max))
            case nil: return end(.declined)
            }
        case (.awaitAnswer, .cancel(let id, _)) where id == offer.id, (.sending, .cancel(let id, _)) where id == offer.id,
            (.awaitSaved, .cancel(let id, _)) where id == offer.id:
            return end(.cancelledByPeer)
        case (.awaitSaved, .saved(let id, let names)) where id == offer.id:
            peerNames = names
            return end(.done)
        case (_, .error(let code, _, _)):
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
