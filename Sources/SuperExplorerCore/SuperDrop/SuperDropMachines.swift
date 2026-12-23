import Foundation
import Synchronization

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
    /// NB7 (§14.7), sender: the receiving computer is not taking more questions from this one right now — try again in `waitSeconds`.
    case limited(waitSeconds: Int)
    /// NB7: a line that only paired (§14.6) — its pairing ended, whatever the result; nothing was offered.
    case pairingOnly
    /// Nobody answered the question (sender: the line closed or 2 minutes passed with no answer; receiver: the 2 minutes ran out).
    case noAnswer
    /// The sender closed the line while the question was open.
    case senderGaveUp
    case cancelledByUser
    case cancelledByPeer
    case failed(SuperDropFailure)
    /// NB6 (rule book §13.3): the line broke after the transfer was accepted — nothing is lost, it waits for the other computer. Not an ending: the session keeps what it holds.
    case paused
    /// NB6, sender: the receiver answered `error unknown` to a resume — it has no such transfer for this computer any more (§13.4).
    case peerForgot
    /// NB6, receiver: a `resume` for a transfer this computer does not hold for that computer (answered `unknown`, `later` or `saved`), or one that a newer line took over — no transfer of ours changed.
    case notOurs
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
    /// Receiver: file entry `index` of the list begins — open it (size from the list). `at`: the byte of the file's own bytes it continues at (NB6, §13.4);
    /// 0 = from the first byte (a file that exists is made empty again).
    case openFile(index: Int, at: Int64 = 0)
    /// Receiver: file entry `index` will not be taken (§13.6): remove what is held of it.
    case removeFile(index: Int)
    /// Receiver (NB8, §15.5): the file being written on line `lane` was given to another line: close and forget it there; the next `openFile` starts it over.
    case dropOpenFile(lane: Int)
    /// Sender (resume): look at the files from list index `next` on (their size, date, identity) and answer `changesChecked`.
    case checkChanges(next: Int, at: Int64)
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
    /// The numbers this app speaks: `[1]` today (rule book §9.2). An e2e launch may set another list (`SE_SUPERDROP_PROTOCOLS`) to prove "needs an update" (NB12).
    public static var supported: [Int] { state.withLock { $0.supported } }
    /// The newest and the oldest number spoken: what the TXT record's `v` and `vmin` say (§2.1).
    public static var newest: Int { supported.max() ?? 1 }
    public static var oldest: Int { supported.min() ?? 1 }
    /// This app's own version, as the hello says it (`av`): `nil` = none is said. Set once at launch from the bundle (§19.4).
    public static var appVersion: String? { state.withLock { $0.appVersion } }
    public static func choose(peer: [Int], mine: [Int]? = nil) -> Int? { Set(peer).intersection(mine ?? supported).max() }

    /// Set the numbers this app speaks (a list with a number that is not 1…65535, or an empty one, is ignored) and the version it says.
    public static func configure(supported list: [Int]? = nil, appVersion: String?? = nil) {
        state.withLock {
            if let list, !list.isEmpty, list.allSatisfy({ (1...65535).contains($0) }) { $0.supported = Array(Set(list)).sorted() }
            if let appVersion { $0.appVersion = appVersion.flatMap { SuperDropAppVersion.valid($0) } }
        }
    }

    private struct State { var supported = [1]; var appVersion: String? }
    private static let state = Mutex(State())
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
        /// NB7 (§14.7): a stranger asked too often — decline with `busy` and the seconds it must wait.
        case limited(waitSeconds: Int)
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
    /// The file being written on each line (NB8: lane 0 is the line the transfer began on; a transfer that never gets another line only ever has lane 0).
    private var lanes: [Int: (file: Int, bytes: Int64)] = [:]
    /// Files whose `fileend` was taken and whose bytes and SHA-256 are being checked (off the line's queue, NB8): in the order they were handed out, per line.
    private var pending: [Int: [Int]] = [:]
    private var pendingCount: Int { pending.values.reduce(0) { $0 + $1.count } }
    /// The list index of the file being written on the first line.
    public var currentFile: Int? { lanes[0]?.file }
    public var currentBytes: Int64 { lanes[0]?.bytes ?? 0 }
    /// The files being written now, every line: list index and bytes of the stream so far (the session's record, §15.6).
    public var openFiles: [(file: Int, bytes: Int64)] { lanes.values.map { ($0.file, $0.bytes) } }
    /// Is any file being written on any line (the session's question before it records where the transfer is).
    public var hasOpenFile: Bool { !lanes.isEmpty }
    /// NB8: another line joined, so files may arrive in any order and on any line (§15.4). Set by the session; never goes back.
    public private(set) var multiLane = false
    /// Files that were begun in this run (a file begun twice is a violation once files may come in any order).
    private var started: Set<Int> = []
    /// Files whose bytes and SHA-256 were checked in this run.
    public private(set) var checked: Set<Int> = []
    /// Lines whose open file was given to another line while they still lived (§15.5): what they still send for it is ignored until their next `file`.
    private var stale: Set<Int> = []
    /// `done` came while other lines still had files to finish: the transfer is verified when the last one is checked (§15.4).
    private var doneSeen = false
    public private(set) var peerVersion: Int?
    public private(set) var outcome: SuperDropOutcome?
    /// NB8 (§15.2): the token this receiver handed out in `accept` / `go`, which an extra line must show (set by the session; nil = no extra lines).
    public var lineToken: String?
    private let hello: SuperDropMessage
    private let freeBytes: Int64?
    private let maxFileSize: Int64?
    private let rules: SuperDropNameRules
    private let destinationLength: Int
    private var acceptedByPerson = false
    /// Where in `list.entries` the search for the next file entry goes on.
    private var cursor = 0
    /// The other computer's hello carried `resume:1` (§13.2): a broken line pauses the transfer instead of ending it. Set by the session.
    public var peerResumes = false
    /// This machine continues a transfer (`restore`); a rule broken after that pauses it instead of removing what is held (§13.4 rule 2).
    public private(set) var isRestored = false
    /// The first file the sender may send after a resume, and the byte it may continue at (§13.4: `at` of the first `file` is 0 or this).
    private var resumeIndex = -1
    private var resumeAt: Int64 = 0
    /// After `restore`: the one message that may still change the list (`change`) has not come yet.
    private var changeAllowed = false
    /// List indices of files the receiver will not take (§13.6).
    public private(set) var skipped: Set<Int> = []
    /// The stream bytes the whole transfer will hold: the list's total, changed by `change` and `skip`.
    public private(set) var expectedBytes: Int64 = 0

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

    /// A broken line is a pause: the transfer was accepted, both computers speak §13, and the line is not in the middle of landing the items.
    public var pausesOnLoss: Bool { peerResumes && phase == .receiving }

    /// What the list changed in the names (nil: nothing, or no list yet) — what `saved` tells the sender.
    public var namesReport: SuperDropNamesReport? {
        guard let list, list.changedCount > 0 else { return nil }
        return SuperDropNamesReport(count: list.changedCount, changes: list.changes)
    }

    /// The person said yes and it is waiting for the rest of the list.
    public var isAcceptPending: Bool { acceptedByPerson && phase == .asking }

    /// Another line joined the transfer (§15): from now on a file may begin on any line, in any order.
    public mutating func laneJoined() { multiLane = true }

    /// A line other than the first ended with a file open (§15.5): the file is not counted; the sender gives it to another line and it starts over.
    public mutating func abandon(lane: Int) {
        guard let state = lanes[lane] else { return }
        started.remove(state.file)
        bytesReceived -= state.bytes
        lanes[lane] = nil
    }

    /// What this line still sends is for a file that went to another line (§15.5): the session drops it.
    public func isStale(lane: Int) -> Bool { stale.contains(lane) }
    /// How many files are being checked off the queue (the session's record waits for them: §15.6).
    public var pendingChecks: Int { pendingCount }

    /// The file being written on `lane`, if any.
    public func openFile(onLane lane: Int) -> Int? { lanes[lane]?.file }

    /// `lane`: the line the event came on (0 = the first).
    public mutating func handle(_ event: Event, lane: Int = 0) -> [SuperDropAction] {
        guard phase != .finished else { return [] }
        switch event {
        case .start:
            return [.send(hello)]
        case .malformed:
            return end(.failed(.protocolViolation))
        case .helloTimeout:
            return phase == .awaitHello || phase == .awaitOffer ? end(.failed(.timedOut)) : []
        case .connectionClosed:
            if phase == .asking { return end(.senderGaveUp) }
            return pausesOnLoss ? end(.paused) : end(.failed(.connectionLost))
        case .answerTimeout:
            return phase == .asking ? end(.noAnswer) : []
        case .idleTimeout:
            // also while the person has said yes and the rest of the list is still to come: that wait must not be endless either
            if phase == .receiving, pausesOnLoss { return end(.paused) }
            return phase == .receiving || isAcceptPending ? [.send(.error(code: "internal", id: offer?.id))] + end(.failed(.timedOut)) : []
        case .received(let message):
            return received(message, lane: lane)
        case .dataReceived(let offset, let count):
            // `Int64(exactly:)`: an offset of 2^63 or more is just "out of order", never a trap
            guard phase == .receiving, let list, let state = lanes[lane], let start = Int64(exactly: offset), start == state.bytes,
                state.bytes + Int64(count) <= list.entries[state.file].streamSize
            else {
                return end(.failed(.protocolViolation))  // bytes before accept, outside a file, out of order or past the file's end
            }
            lanes[lane]?.bytes += Int64(count)
            bytesReceived += Int64(count)
            return []
        case .userAccepted:
            guard phase == .asking, !acceptedByPerson, let offer else { return [] }
            acceptedByPerson = true
            guard list?.isComplete == true else { return [] }  // the accept goes out with the last part
            return beginReceiving(offer)
        case .diskFailed:
            return [.send(.error(code: "disk", id: offer?.id, index: lanes[lane]?.file ?? currentFile))] + end(.failed(.disk))
        case .busy:
            guard phase == .asking, let offer else { return [] }
            return [.send(.decline(id: offer.id, reason: .busy))] + end(.busy)
        case .limited(let wait):
            // NB7 (§14.7): a stranger asked too often — the same answer as busy, plus how long to wait
            guard phase == .asking, let offer else { return [] }
            return [.send(.decline(id: offer.id, reason: .busy, wait: wait))] + end(.busy)
        case .userDeclined:
            guard phase == .asking, let offer else { return [] }
            return [.send(.decline(id: offer.id, reason: nil))] + end(.declined)
        case .userCancelled:
            guard let offer, phase == .asking || phase == .receiving || phase == .verifying else { return end(.cancelledByUser) }
            return [.send(.cancel(id: offer.id, reason: .person))] + end(.cancelledByUser)
        case .fileChecked(let good):
            guard phase == .receiving, let file = pending[lane]?.first, let offer else { return [] }
            pending[lane]?.removeFirst()
            guard good else { return [.send(.error(code: "checksum", id: offer.id, index: file))] + end(.failed(.checksum)) }
            filesDone += 1
            checked.insert(file)
            if doneSeen, isComplete { return beginVerifying() }
            return []
        case .verified(let good):
            guard phase == .verifying, let offer else { return [] }
            if good { return [.send(.saved(id: offer.id, names: namesReport))] + end(.done) }
            return [.send(.error(code: "disk", id: offer.id))] + end(.failed(.disk))
        }
    }

    private mutating func beginReceiving(_ offer: SuperDropOffer) -> [SuperDropAction] {
        phase = .receiving
        expectedBytes = list?.totalSize ?? 0
        return [.send(.accept(id: offer.id, tok: lineToken)), .beginWriting(offer)]
    }

    /// Every file of the list is whole and checked and no line has a file open.
    private var isComplete: Bool {
        guard let list else { return false }
        return lanes.isEmpty && pendingCount == 0 && filesDone + skipped.count == list.fileCount && bytesReceived == expectedBytes
    }

    /// Every file has been received to its end (some may still be being checked).
    private var isAllReceived: Bool {
        guard let list else { return false }
        return lanes.isEmpty && filesDone + pendingCount + skipped.count == list.fileCount && bytesReceived == expectedBytes
    }

    private mutating func beginVerifying() -> [SuperDropAction] {
        phase = .verifying
        return [.verify]
    }

    private mutating func received(_ message: SuperDropMessage, lane: Int = 0) -> [SuperDropAction] {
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
        case (.receiving, .file(let id, let index, let at)) where id == offer?.id:
            guard lanes[lane] == nil, let list else { return violation() }
            stale.remove(lane)
            changeAllowed = false
            var taken: [SuperDropAction] = []
            if multiLane {
                // §15.4: on several lines the files go out in the sender's own order, so any file that was not begun and is not skipped may be next
                guard index >= resumePosition, index < list.entries.count, list.entries[index].isFile, !skipped.contains(index) else { return violation() }
                if started.contains(index), checked.contains(index) || pending.values.contains(where: { $0.contains(index) }) {
                    // §15.5: the sender gives a file again that a lost line may or may not have finished: it is whole here already, so what this line sends for it is ignored
                    guard at == 0 else { return violation() }
                    stale.insert(lane)
                    return []
                }
                if started.contains(index) {
                    // §15.5: the sender gives a file that was open on a line it lost to this line, and the receiver has not noticed that line is gone yet: the file starts over here
                    guard at == 0, let other = lanes.first(where: { $0.value.file == index && $0.key != lane }) else { return violation() }
                    abandon(lane: other.key)
                    stale.insert(other.key)
                    taken = [.dropOpenFile(lane: other.key)]
                }
            } else {
                while cursor < list.entries.count, !list.entries[cursor].isFile || skipped.contains(cursor) { cursor += 1 }  // the next file entry
                guard cursor < list.entries.count, cursor == index else { return violation() }
            }
            // `at` is 0, or — for the first file after a resume only — exactly the byte the receiver said it holds (§13.4 rule 2)
            guard at == 0 || (index == resumeIndex && at == resumeAt) else { return violation() }
            if index == resumeIndex, at == 0, resumeAt > 0 { bytesReceived -= resumeAt }  // the file starts over: what it held is not counted any more
            if index == resumeIndex { resumeIndex = -1 }
            cursor = max(cursor, index + 1)
            started.insert(index)
            lanes[lane] = (index, at)
            return taken + [.openFile(index: index, at: at)]
        case (.receiving, .change(let id, let files)) where id == offer?.id:
            guard changeAllowed, var list else { return violation() }
            changeAllowed = false
            var skip: [SuperDropSkip] = []
            var growth: Int64 = 0
            var seen = Set<Int>()
            for change in files {
                // only files that are not whole yet, listed once, in order — a sender that says otherwise is lying
                guard list.entries.indices.contains(change.index), list.entries[change.index].isFile, change.index >= resumePosition,
                    !skipped.contains(change.index), seen.insert(change.index).inserted
                else { return violation() }
                let entry = list.entries[change.index]
                let newStream = change.size + (entry.mac?.bigBytes ?? 0)
                let delta = newStream - entry.streamSize
                if let maxFileSize, change.size > maxFileSize {
                    skip.append(SuperDropSkip(index: change.index, reason: .size, max: maxFileSize))
                } else if delta > 0, !SuperDropReceiving.hasRoom(size: growth + delta, available: freeBytes) {
                    skip.append(SuperDropSkip(index: change.index, reason: .space))
                } else {
                    growth += max(0, delta)
                    list.changeSize(ofEntry: change.index, to: change.size)
                    expectedBytes += delta
                    if change.index == resumeIndex, resumeAt > 0 {  // a file that changed starts over (the sender says `at` 0)
                        bytesReceived -= resumeAt
                        resumeAt = 0
                    }
                    continue
                }
                // the receiver will not take it: it is neither written nor counted
                skipped.insert(change.index)
                expectedBytes -= entry.streamSize
                if change.index == resumeIndex, resumeAt > 0 { bytesReceived -= resumeAt }
            }
            self.list = list
            var actions: [SuperDropAction] = skip.map { .removeFile(index: $0.index) }
            actions.append(.send(.go(id: id, skip: skip, tok: lineToken)))
            return actions
        case (.receiving, .fileEnd(let id, let index, let sha256)) where id == offer?.id:
            if stale.contains(lane), lanes[lane] == nil { return [] }  // the end of a file that was given to another line
            guard let list, let state = lanes[lane], state.file == index else { return end(.failed(.protocolViolation)) }
            let file = state.file
            guard state.bytes == list.entries[file].streamSize else {
                return [.send(.error(code: "size", id: id, index: index))] + end(.failed(.checksum))
            }
            lanes[lane] = nil
            pending[lane, default: []].append(file)
            return [.checkFile(index: index, sha256: sha256)]
        case (.receiving, .done(let id)) where id == offer?.id:
            if isComplete { return beginVerifying() }
            // the files are checked off the line's queue, and on several lines the others' last files may still be on their way (§15.4): verify when the last one is checked
            if doneSeen { return [] }  // a `done` said again on another line (§15.5)
            guard multiLane || isAllReceived else { return violation() }
            doneSeen = true
            return []
        case (_, .ping):
            return []
        case (_, .error(let code, _, _)):
            return end(.failed(.peerError(code)))
        default:
            return violation()
        }
    }

    private mutating func end(_ outcome: SuperDropOutcome) -> [SuperDropAction] {
        phase = .finished
        self.outcome = outcome
        return [.finish(outcome)]
    }

    /// A rule of the rule book was broken. After a resume the data is trusted more than the line: the transfer is paused, not removed (§13.4 rule 2).
    private mutating func violation() -> [SuperDropAction] {
        if isRestored, let offer { return [.send(.error(code: "protocol", id: offer.id))] + end(.paused) }
        return end(.failed(.protocolViolation))
    }

    /// The list position of the first file the sender may send after a resume.
    private var resumePosition = 0

    /// Continue a transfer that was accepted before (NB6, §13.4): the machine is made in the state it was in when the line broke and answers `have`.
    /// `list` is complete and checked (it was, when it was saved); `next` is the list index of the first file entry that is not whole and checked, `at` how many of its own bytes are held.
    public mutating func restore(offer: SuperDropOffer, list: SuperDropList, next: Int, at: Int64, filesDone: Int, bytes: Int64, skipped: Set<Int>, expected: Int64) -> [SuperDropAction] {
        self.offer = offer
        self.list = list
        phase = .receiving
        acceptedByPerson = true
        isRestored = true
        peerResumes = true
        cursor = next
        resumePosition = next
        resumeIndex = next < list.entries.count ? next : -1
        resumeAt = at
        self.filesDone = filesDone
        bytesReceived = bytes
        self.skipped = skipped
        expectedBytes = expected
        lanes = [:]
        pending = [:]
        stale = []
        started = []
        checked = []
        doneSeen = false
        changeAllowed = true
        return [.send(.have(id: offer.id, next: next, at: at))]
    }
}

// MARK: the sending side

/// The conversation of the computer that sends (rule book §9.3). The offer and the list are ready (the walk is done) when the machine is
/// made; the session sends the parts of the list right after the offer and the files after `accept`.
public struct SuperDropSendMachine: Sendable {
    public enum Phase: Equatable, Sendable { case awaitHello, awaitAnswer, awaitHave, awaitGo, sending, awaitSaved, finished }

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
        /// Resume: the files from `next` on were looked at again (§13.6). `changes`: those whose size is not what the list says, in list order.
        case changesChecked([SuperDropSizeChange])
    }

    /// What a resume needs to know of the list to check the receiver's `have` (§13.4 rule 2): for every list entry, is it a file and how big.
    public struct Shape: Equatable, Sendable {
        public var isFile: [Bool]
        public var size: [Int64]
        public init(isFile: [Bool], size: [Int64]) {
            self.isFile = isFile
            self.size = size
        }
    }

    public private(set) var phase = Phase.awaitHello
    public let offer: SuperDropOffer
    public private(set) var outcome: SuperDropOutcome?
    public private(set) var peerVersion: Int?
    /// What the receiver said it changed in the names (from its `saved`; nil = nothing, or it did not say).
    public private(set) var peerNames: SuperDropNamesReport?
    /// NB8: the token of an extra line, from the receiver's `accept` / `go` (nil when it did not give one).
    public private(set) var lineToken: String?
    private let hello: SuperDropMessage
    /// The other computer's hello carried `resume:1` (§13.2). Set by the session.
    public var peerResumes = false
    /// NB12 (§19.4): the `wait` the other computer's `error busy` carried (set by the session before the message is handled).
    public var busyWait: Int?
    /// Resume (§13.4): the conversation starts with `resume` instead of `offer`; `shape` checks the receiver's answer.
    private let shape: Shape?
    /// After `have`: the list index of the first file still to send and the offset in it; `go.skip` (files the receiver will not take).
    public private(set) var next = 0
    public private(set) var at: Int64 = 0
    public private(set) var skipped: [SuperDropSkip] = []

    /// A line that breaks while the answer is awaited cannot tell whether the person said yes: with the transfer written down (§13.3) it pauses
    /// and asks to resume like any other break. Set by the session once the record is on disk.
    public var holdsRecord = false
    /// A resume of a transfer that was never seen accepted (§13.3): the receiver's `unknown` then means "no answer", not "it forgot".
    private let unanswered: Bool

    public init(offer: SuperDropOffer, helloName: String, os: String, resuming shape: Shape? = nil, unanswered: Bool = false) {
        self.offer = offer
        self.shape = shape
        self.unanswered = unanswered && shape != nil
        hello = .hello(versions: SuperDropVersions.supported, name: helloName, os: os)
    }

    /// Is this a continuation of an accepted transfer?
    public var isResuming: Bool { shape != nil }
    /// Both computers speak §13 and the transfer is accepted: a broken line is a pause.
    private var pausesOnLoss: Bool { peerResumes && (phase == .sending || phase == .awaitSaved || phase == .awaitHave || phase == .awaitGo) }

    public mutating func handle(_ event: Event) -> [SuperDropAction] {
        guard phase != .finished else { return [] }
        switch event {
        case .start:
            return [.send(hello)]
        case .wrongComputer:
            // a resume attempt that reached another computer is an attempt that failed, not the end of the transfer (§13.7)
            return shape != nil ? end(.paused) : end(.failed(.wrongComputer))
        case .diskFailed:
            return phase == .sending || phase == .awaitHave || phase == .awaitGo ? [.send(.cancel(id: offer.id, reason: .disk))] + end(.failed(.disk)) : end(.failed(.disk))
        case .malformed:
            return end(.failed(.protocolViolation))
        case .helloTimeout:
            guard phase == .awaitHello else { return [] }
            return shape != nil ? end(.paused) : end(.failed(.timedOut))
        case .answerTimeout:
            return phase == .awaitAnswer ? end(.noAnswer) : []
        case .idleTimeout:
            if pausesOnLoss { return end(.paused) }
            return phase == .sending || phase == .awaitSaved ? [.send(.cancel(id: offer.id))] + end(.failed(.timedOut)) : []
        case .connectionClosed:
            // the receiver closes the line when its question runs out (§9.3 rule 9): to the sender that is "no answer"
            // unless the transfer is written down: then the answer may have been said, and `resume` finds out (§13.3)
            if phase == .awaitAnswer { return holdsRecord ? end(.paused) : end(.noAnswer) }
            // a resume attempt that never got through (the computer is not there yet) is just another pause (§13.7)
            if shape != nil, phase == .awaitHello || phase == .awaitHave || phase == .awaitGo { return end(.paused) }
            return pausesOnLoss ? end(.paused) : end(.failed(.connectionLost))
        case .changesChecked(let changes):
            guard phase == .awaitHave, let shape else { return [] }
            _ = shape
            if changes.isEmpty {
                phase = .sending
                return [.beginSending]
            }
            phase = .awaitGo
            return [.send(.change(id: offer.id, files: changes))]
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
            if shape != nil {
                // a continuation: the other computer must speak §13 (else it cannot hold the transfer: it never held one for us)
                guard peerResumes else { return end(.peerForgot) }
                phase = .awaitHave
                return [.send(.resume(id: offer.id))]
            }
            phase = .awaitAnswer
            return [.send(.offer(offer)), .sendList]
        case (.awaitHave, .have(let id, let next, let at)) where id == offer.id:
            // the receiver's word is checked, never trusted (§13.4 rule 2): a `have` that makes no sense pauses the transfer, it does not resend everything
            guard let shape, next >= 0, next <= shape.isFile.count, at >= 0 else { return end(.paused) }
            if next == shape.isFile.count {
                guard at == 0 else { return end(.paused) }
            } else {
                guard shape.isFile[next], at <= shape.size[next] else { return end(.paused) }
            }
            self.next = next
            self.at = at
            return [.checkChanges(next: next, at: at)]
        case (.awaitHave, .saved(let id, let names)) where id == offer.id:
            peerNames = names
            return end(.done)
        case (.awaitGo, .go(let id, let skip, let tok)) where id == offer.id:
            lineToken = tok
            skipped = skip
            phase = .sending
            return [.beginSending]
        case (.awaitAnswer, .accept(let id, let tok)) where id == offer.id:
            lineToken = tok
            phase = .sending
            return [.beginSending]
        case (.awaitAnswer, .decline(let id, let reason, let max, let wait)) where id == offer.id:
            switch reason {
            case .space: return end(.noSpace)
            case .busy: return end(wait.map { .limited(waitSeconds: $0) } ?? .busy)
            case .size: return end(.tooLarge(max: max))
            case nil: return end(.declined)
            }
        case (.awaitAnswer, .cancel(let id, _)) where id == offer.id, (.sending, .cancel(let id, _)) where id == offer.id,
            (.awaitSaved, .cancel(let id, _)) where id == offer.id, (.awaitHave, .cancel(let id, _)) where id == offer.id,
            (.awaitGo, .cancel(let id, _)) where id == offer.id:
            return end(.cancelledByPeer)
        case (.awaitSaved, .saved(let id, let names)) where id == offer.id:
            peerNames = names
            return end(.done)
        case (_, .ping):
            return []
        case (_, .error(let code, _, _)):
            switch code {
            case "unknown":
                // for a transfer that was never seen accepted, "I do not hold it" is what an unanswered or declined question looks like (§13.3)
                if shape != nil { return unanswered ? end(.noAnswer) : end(.peerForgot) }
                return end(.failed(.peerError(code)))
            case "later": return shape != nil ? end(.paused) : end(.failed(.peerError(code)))
            case "space": return end(.noSpace)
            case "busy": return end(busyWait.map { .limited(waitSeconds: $0) } ?? .busy)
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
