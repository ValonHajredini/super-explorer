import CryptoKit
import Foundation
import Synchronization

/// One line of a transfer on the receiving side (NB8, §15): its own file being written and hashed. **Confined to its line's queue.**
final class SuperDropReceiverLane: @unchecked Sendable {
    let index: Int
    let line: SuperDropLine
    var hasher = SHA256()
    /// The file being received: its position in its stream (the file's own bytes, then each big attribute's), and the big attribute being filled (NB5b).
    var streamPosition: Int64 = 0
    var entry: SuperDropList.Entry?
    var bigIndex = 0
    var bigBuffer = Data()
    var bigValues: [String: Data] = [:]
    init(index: Int, line: SuperDropLine) {
        self.index = index
        self.line = line
    }
}

/// The receiving end of one connection (rule book §9, §10): drives `SuperDropReceiveMachine` over a `SuperDropLine`, writes the tree to a
/// hidden working place, checks every file and gives each top-level item its name in the destination folder (all or nothing). **The conversation runs on the first line's queue**; the person's
/// answers (`accept`, `decline`, `cancel`) are queued onto it from any thread. The app only listens (the hooks) and shows. NB8 (§15): further lines of the same transfer
/// (`join`) each write and hash their own files on their own queue; they share the machine (behind a lock), the writer and the record, and hand everything that is
/// the conversation's (answers, the end, the landing) to the first queue.
public final class SuperDropReceiverSession: @unchecked Sendable, SuperDropLaneHost {
    /// What the question shows.
    public struct Question: Sendable, Equatable {
        public var offer: SuperDropOffer
        /// The sender, from its certificate: the only ID this session trusts.
        public var peer: SuperDropID
        /// What the sender calls itself (its `hello`), cleaned.
        public var peerName: String
        public var peerOS: SuperDropOS
        /// False: there is no room for the transfer; the question is only shown, Accept is off, and the sender has been told.
        public var hasRoom: Bool
        /// Not nil: the question is shown only because a file is bigger than the volume can hold (the number is the most a file may be there); Accept is off.
        public var tooLargeLimit: Int64?
        /// NB7: the sender says it speaks the pairing section (hello `pair:1`): a code will come.
        public var peerPairs: Bool

        public init(offer: SuperDropOffer, peer: SuperDropID, peerName: String, peerOS: SuperDropOS, hasRoom: Bool, tooLargeLimit: Int64? = nil, peerPairs: Bool = false) {
            self.peerPairs = peerPairs
            self.offer = offer
            self.peer = peer
            self.peerName = peerName
            self.peerOS = peerOS
            self.hasRoom = hasRoom
            self.tooLargeLimit = tooLargeLimit
        }
    }

    /// `.busy`: another question from the same computer is open. NB7 (§14.10): `.blocked` — the person blocked this computer, answered like `busy` and never shown;
    /// `.limited` — a stranger asked too often, answered like `busy` plus how long to wait.
    public enum Verdict: Sendable, Equatable { case show, busy, blocked, limited(waitSeconds: Int) }

    private let line: SuperDropLine
    private let destination: URL
    private let ops: FileOperations
    private let helloName: String
    private let os: String
    private let freeBytes: @Sendable () -> Int64?
    private let maxFileSize: @Sendable () -> Int64?
    private let rules: SuperDropNameRules
    private let answerSeconds: Double
    private let helloSeconds: Double
    private let idleSeconds: Double
    /// The conversation. Every line's queue feeds it, so it is behind a lock held only for the machine's own (cheap) step; the disk and hashing run outside it.
    private let core: Mutex<SuperDropReceiveMachine>
    private var machine: SuperDropReceiveMachine { core.withLock { $0 } }
    private func step(_ event: SuperDropReceiveMachine.Event, lane: Int = 0) -> [SuperDropAction] { core.withLock { $0.handle(event, lane: lane) } }
    /// The lines of the transfer (NB8): lane 0 is the line this session was made for.
    private let lanes = Mutex<[Int: SuperDropReceiverLane]>([:])
    private let primary: SuperDropReceiverLane
    private var peer: SuperDropID?
    private var peerName = ""
    private var peerOS = SuperDropOS.other("")
    private var holder: SuperDropHolder?
    private var writer: SuperDropTreeWriter?
    private var saved: [URL] = []
    private var helloTimer: DispatchWorkItem?
    private var answerTimer: DispatchWorkItem?
    private var idleTimer: DispatchWorkItem?
    private let recordingBox = Mutex(false)
    private let endedBox = Mutex(false)
    private var ended: Bool {
        get { endedBox.withLock { $0 } }
        set { endedBox.withLock { $0 = newValue } }
    }
    /// The last moment anything came on any line (NB8: the wait of §9.3 rule 8 is for the whole transfer, not for one line).
    private let activity = Mutex(DispatchTime.now())
    private var namesTold = false
    // NB6: resume (rule book §13)
    /// The offer and list parts as the sender wrote them (kept to write `list.json` when the person says yes).
    private var offerText: String?
    private var partTexts: [String] = []
    /// Set once the record of this transfer is on disk (a break then pauses it); a transfer without a record ends as before.
    private var recording: Bool {
        get { recordingBox.withLock { $0 } }
        set { recordingBox.withLock { $0 = newValue } }
    }
    /// The files a line gave up before their end (it was lost): they start over on another line over the half-written file (§15.5).
    private let restarted = Mutex(Set<Int>())
    /// The file each line has open (list index), so a lost line's file is known.
    private let openIndex = Mutex([Int: Int]())
    private var isRestored = false
    private var superseded = false
    private var speaksResume = false
    private var floorIndex = 0
    /// Files whose bytes and SHA-256 were checked (list index): the record's `next` is the first file not in it (NB8: on several lines files finish out of order).
    private let finishedFiles = Mutex(Set<Int>())
    private var sizeChanges: [Int: Int64] = [:]
    private let recordClock = Mutex((last: DispatchTime.now(), bytes: Int64(0)))
    private let recordGate = NSLock()
    // NB8: extra lines (rule book §15)
    /// The other computer's hello said `lines:N` (N ≥ 2) and this one has a book: an extra line may join with `lineToken`.
    private var speaksLines = false
    private var lineToken: String?
    /// How many lines this computer takes for one transfer (tests: 1 plays an old computer).
    public var maxLines = SuperDropLaneRegistry.maxLines
    /// This session's line became a lane of another session (`join`): it writes and ends nothing of its own.
    private var handedOff = false

    /// Where held transfers are kept and looked up. `nil`: this session does not speak resume (a transfer that breaks is removed, as in NB4).
    public var book: SuperDropReceiveBook?
    /// Seconds between pings and of silence that ends a line (§13.2); tests shorten them.
    public var pingSeconds = SuperDropResume.pingSeconds
    public var deadSeconds = SuperDropResume.deadSeconds
    /// A `resume` was accepted: the held transfer and where it goes on.
    public var onResumed: (@Sendable (SuperDropHeld, SuperDropReconciled) -> Void)?

    /// Asked when a question is ready: `.busy` when another question from the same computer is open.
    public var onQuestion: (@Sendable (Question) -> Verdict)?
    // NB7: pairing (rule book §14)
    /// This computer's own ID; set it to speak the pairing section (the hello then says `pair:1`). The login helper leaves it nil: it never pairs.
    public var me: SuperDropID?
    /// NB13 (§20.3.5, §20.4.1): the Bluetooth members this computer's hello carries for the computer that called (`nil` = none), and what the other's hello told.
    public var signalHello: (@Sendable (SuperDropID) -> SuperDropHelloSignal?)?
    public var onPeerSignal: (@Sendable (SuperDropID, SuperDropHelloSignal) -> Void)?
    /// NB13 (§20.4): a signal line (hello `sig:1`) from this computer — may it? `.show` lets it (rate and count limits are the app's); anything else is answered `error busy`.
    /// `nil` = this program takes no signal lines (the login helper): the line is answered `error unknown`.
    public var onSignalLine: (@Sendable (SuperDropID) -> Verdict)?
    /// NB13: a `near` came on a signal line; the answer is this computer's own `near` (or `nil`: it trusts nobody here, or has nothing to say).
    public var onNear: (@Sendable (SuperDropID, UInt64, [SuperDropNearEntry]) -> SuperDropMessage?)?
    private var signalLine = false
    /// A line that only wants to pair (`pair` with `alone`): may it? `.show` lets it, anything else is answered `error busy` and the line is closed. Never shown to the person.
    public var onPairingRequest: (@Sendable (SuperDropID, String) -> Verdict)?
    /// NB12 (rule book §19.4): asked as soon as the certificate says who is calling, **before this computer says its own hello** — so a computer that must not be seen by the caller
    /// (hidden on this network, blocked) tells it nothing, not even its name, however the caller got its address. `.show` goes on; anything else answers `error busy` (with the seconds
    /// to wait for `.limited`) and closes. nil = nobody is turned away here (the login helper).
    /// NB12: what the other computer's hello said about its versions (the protocol numbers it speaks and its app version): for "needs an update" when no number is in common.
    public private(set) var peerVersions: [Int]?
    public private(set) var peerAppVersion: String?
    public var admitCaller: (@Sendable (SuperDropID) -> Verdict)?
    /// NB9 (§16.4): may this computer continue a paused transfer now? `false` = answered "later": the transfer waits (this Mac is not showing itself to it at the moment).
    public var mayResume: (@Sendable (SuperDropID) -> Bool)?
    /// Does this computer want the other one to start a pairing (it does not trust it yet)? Asked at the other's hello; `true` sends `pairwant`.
    public var wantsPairing: (@Sendable (SuperDropID) -> Bool)?
    /// The pairing's code is known (on the line's queue).
    public var onPairCode: (@Sendable (String) -> Void)?
    /// The pairing ended (once). `alone`: this line existed only for it.
    public var onPairResult: (@Sendable (SuperDropPairingResult, _ alone: Bool) -> Void)?
    /// The other computer started a pairing (before its code is known): `alone`.
    public var onPairStarted: (@Sendable (_ alone: Bool, _ peerName: String, _ peerOS: SuperDropOS) -> Void)?
    /// Tests: seconds a pairing may take.
    public var pairingSeconds = Double(SuperDropPairCode.timeoutSeconds)
    private var pairing: SuperDropPairingEngine?
    private var speaksPairing = false
    private var pairAlone = false
    private var pairRefused = false
    /// The question was put to the app (its verdict is in); a `pair` that came earlier waits for it (§14.10: no code before the computer is let in).
    private var pairAsked = false
    /// The transfer is over but the line stays until the pairing under way has its result (§14.5: files and trust are independent).
    private var lingering = false
    private var pendingPair: SuperDropMessage?
    /// Bytes of all files received so far.
    public var onBytes: (@Sendable (Int64) -> Void)?
    /// The file now being received (its path in the list) and how many files are finished.
    public var onFile: (@Sendable (String, Int) -> Void)?
    /// The whole list is in and some of its names are not what the sender wrote (§11): what will be changed, before anything is written.
    public var onNames: (@Sendable (SuperDropNamesReport) -> Void)?
    /// The person said yes (the list may still be arriving; the files follow).
    public var onAccepted: (@Sendable () -> Void)?
    /// The line is closed: how it ended and, for `.done`, where each top-level item landed (in the list's order).
    public var onEnd: (@Sendable (SuperDropOutcome, [URL]) -> Void)?
    public private(set) var offer: SuperDropOffer?
    /// What was changed in the names when the transfer was saved (set before `onEnd` is called on a saved transfer).
    public private(set) var names: SuperDropNamesReport?
    /// The ID the other end's certificate showed (read on the line's queue).
    public var peerID: SuperDropID? { peer }
    /// NB16: the key the TLS handshake proved (X9.63), for a trusted computer's entry.
    public var peerKey: [UInt8]? { line.peerKey }
    /// NB16: told once the line is up with the key the other end showed.
    public var onPeerKey: (@Sendable (SuperDropID, [UInt8]) -> Void)?

    public init(
        line: SuperDropLine, helloName: String, os: String, destination: URL, ops: FileOperations,
        freeBytes: @escaping @Sendable () -> Int64? = { nil }, maxFileSize: @escaping @Sendable () -> Int64? = { nil },
        rules: SuperDropNameRules = .mac, answerSeconds: Double = Double(SuperDropReceiving.answerSeconds),
        helloSeconds: Double = Double(SuperDropReceiving.helloSeconds), idleSeconds: Double = Double(SuperDropReceiving.idleSeconds)
    ) {
        self.line = line
        self.destination = destination
        self.ops = ops
        self.helloName = helloName
        self.os = os
        self.freeBytes = freeBytes
        self.maxFileSize = maxFileSize
        self.rules = rules
        self.answerSeconds = answerSeconds
        self.helloSeconds = helloSeconds
        self.idleSeconds = idleSeconds
        core = Mutex(SuperDropReceiveMachine(helloName: helloName, os: os, freeBytes: nil))
        primary = SuperDropReceiverLane(index: 0, line: line)
        lanes.withLock { $0[0] = primary }
    }

    /// Begin: the line comes up (the sender's certificate is checked there) and the hello is said.
    public func start() {
        // a line that never finishes its handshake or never says hello is let go too
        helloTimer = after(helloSeconds) { [weak self] in self?.run(.helloTimeout) }
        line.onReady = { [self] peer in ready(peer) }
        line.onFrame = { [self] frame in received(frame) }
        line.onBadFrame = { [self] in run(step(.malformed)) }
        line.onEnd = { [self] _ in
            if lingering {
                pairing?.cancel()
                endLinger()
                return
            }
            laneEnded(0)
        }
        line.start()
    }

    // MARK: what the person does (any thread)

    public func accept() { line.queue.async { [self] in acceptNow() } }
    public func decline() { line.queue.async { [self] in run(step(.userDeclined)) } }
    public func cancel() { line.queue.async { [self] in run(step(.userCancelled)) } }
    /// This side's person pressed "They match" (`true`) or "They don't match" (`false`) (§14.5).
    public func pairingPress(_ ok: Bool) { line.queue.async { [self] in pairing?.press(ok) } }
    /// "Not now": end the pairing with nothing stored and nothing said to the other side but the line's end (the transfer, if any, goes on).
    public func cancelPairing() { line.queue.async { [self] in pairing?.cancel() } }
    /// The code the pairing shows, once known.
    public var pairingCode: String? { line.queue.sync { pairing?.code } }
    /// Put the transfer away: the line is closed and the transfer waits for the sender (quit, §13.9). The end reaches `onEnd` as `.paused` once the record is written.
    public func pause() {
        line.queue.async { [self] in line.close() }
        for lane in laneList where lane.index != 0 { lane.line.queue.async { lane.line.close() } }
    }
    /// Break every line as a cable pulled out would (tests only: the e2e seam `superdrop.test.cut-line`).
    public func cutLine() {
        line.queue.async { [self] in line.cut() }
        for lane in laneList where lane.index != 0 { lane.line.queue.async { lane.line.cut() } }
    }
    /// Break one line (tests only): the transfer goes on over the others (§15.5).
    public func cutLane(_ index: Int) {
        guard let lane = lanes.withLock({ $0[index] }) else { return }
        lane.line.queue.async { lane.line.cut() }
    }
    /// How many lines the transfer has now (NB8; tests, state).
    public var laneCount: Int { lanes.withLock { $0.count } }
    /// The most lines (the first included) the transfer had at one moment (tests, state).
    public var peakLaneCount: Int { peakLines.withLock { $0 } }
    private let peakLines = Mutex(1)
    private var laneList: [SuperDropReceiverLane] { lanes.withLock { Array($0.values) } }
    /// What a newer line runs to make this session let go (on this line's queue, waiting for it: after it returns this session writes nothing more).
    private func letGoClosure() -> @Sendable () -> Void {
        let queue = line.queue
        return { [weak self] in
            queue.sync { self?.supersede() }
        }
    }

    /// A newer line took this transfer over (§13.7): let go of everything, write nothing.
    fileprivate func supersede() {
        guard !ended else { return }
        superseded = true
        finish(.paused)
    }
    public var transferID: String? { offer?.id }

    // MARK: on the queue

    private func ready(_ certificatePeer: SuperDropID?) {
        // the ID is the certificate's and nothing else (§8.3): no certificate, no conversation
        guard let certificatePeer else {
            line.close()
            return
        }
        peer = certificatePeer
        if let key = line.peerKey { onPeerKey?(certificatePeer, key) }
        if let verdict = admitCaller?(certificatePeer), verdict != .show {
            var wait: Int?
            if case .limited(let seconds) = verdict { wait = seconds }
            line.send(.control(SuperDropMessages.encodeBusy(wait: wait)))
            finish(.busy)
            return
        }
        // the free space is looked at when the offer comes (the machine is made with it then)
        let made = SuperDropReceiveMachine(
            helloName: helloName, os: os, freeBytes: freeBytes(), maxFileSize: maxFileSize(), rules: rules,
            destinationLength: rules.length(destination.path))
        core.withLock { $0 = made }
        run(step(.start))
    }

    private func received(_ frame: SuperDropFrame) {
        if lingering {
            // only the pairing is still alive on this line
            if case .control(let json) = frame, case .success(let message) = SuperDropMessages.decode(json) {
                switch message {
                case .pairNonce, .pairOpen, .pairMatch: pairing?.received(message)
                case .ping: break
                default: pairing?.cancel()
                }
            } else {
                pairing?.cancel()
            }
            return
        }
        guard !ended else { return }
        switch frame {
        case .control(let json):
            switch SuperDropMessages.decode(json) {
            case .failure:
                armIfAccepted()
                run(step(.malformed))
            case .success(let message):
                if case .ping = message { return }  // a ping proves the line lives, not that the transfer moves (§13.2)
                if signalLine { return handleSignalLine(message) }
                if handlePairing(message, json: json) { return }
                armIfAccepted()
                if case .hello = message, SuperDropMessages.helloSignal(json).signalLine { return beginSignalLine(json: json) }
                if case .hello(let versions, let name, let os) = message {
                    let told = SuperDropMessages.helloSignal(json)
                    if let peer, !told.isEmpty { onPeerSignal?(peer, told) }
                    peerVersions = versions
                    peerAppVersion = SuperDropMessages.helloAppVersion(json)
                    peerName = SuperDropName.clean(name)
                    peerOS = SuperDropOS(token: os)
                    speaksResume = book != nil && SuperDropMessages.helloAdvertisesResume(json)
                    core.withLock { $0.peerResumes = speaksResume }
                    speaksPairing = me != nil && SuperDropMessages.helloAdvertisesPairing(json)
                    // NB8 §15.1: both computers say `lines`: the receiver hands out the token an extra line proves itself with
                    speaksLines = speaksResume && maxLines > 1 && SuperDropMessages.helloLines(json) > 1
                    if speaksLines {
                        let token = SuperDropOffer.makeID()
                        lineToken = token
                        core.withLock { $0.lineToken = token }
                    }
                }
                if case .resume(let id) = message, speaksResume, core.withLock({ $0.phase == .awaitOffer }) { return handleResume(id) }
                if case .join(let id, let token) = message, core.withLock({ $0.phase == .awaitOffer }) { return handleJoin(id: id, token: token) }
                if case .offer(let offer) = message {
                    self.offer = offer
                    offerText = String(decoding: json, as: UTF8.self)
                }
                if case .list = message, speaksResume { partTexts.append(String(decoding: json, as: UTF8.self)) }
                run(step(.received(message)))
                if case .hello = message, speaksResume, !ended { line.startKeepAlive(pingSeconds: pingSeconds, deadSeconds: deadSeconds) }
                if case .hello = message, speaksPairing, !ended, let peer, wantsPairing?(peer) == true {
                    line.send(.control(SuperDropMessages.encode(.pairWant)))  // §14.4: this side does not trust the sender yet — it may start
                }
                if case .change(_, let files) = message, isRestored, !ended { noteChanges(files) }
                if !namesTold, !ended, let report = core.withLock({ $0.list?.isComplete == true ? $0.namesReport : nil }) {
                    namesTold = true
                    onNames?(report)
                }
            }
        case .data(let offset, let bytes):
            receivedData(primary, offset: offset, bytes: bytes)
        }
    }

    /// Any frame of any line: the wait of §9.3 rule 8 starts again.
    private func touch() { activity.withLock { $0 = .now() } }
    /// One data frame of line `lane` (any queue): the machine checks it, the bytes go to the file open on that line, hashed in the same pass (§15.4).
    private func receivedData(_ lane: SuperDropReceiverLane, offset: UInt64, bytes: Data) {
        guard !ended else { return }
        touch()
        // what a line still sends for a file that is whole already or went to another line (§15.5) is read and let go
        if core.withLock({ $0.isStale(lane: lane.index) && $0.openFile(onLane: lane.index) == nil }) { return }
        let actions = step(.dataReceived(offset: offset, count: bytes.count), lane: lane.index)
        guard actions.isEmpty else { return run(actions, from: lane) }  // bytes before the person said yes, out of order, past the end
        do {
            try splitStream(bytes, lane: lane)
        } catch {
            return run(step(.diskFailed, lane: lane.index), from: lane)
        }
        onBytes?(core.withLock { $0.bytesReceived })
        noteData(bytes.count)
    }

    /// A frame of an extra line (its own queue): files, their ends, `done`, `cancel` and data; everything else is a violation (§15.3).
    private func receivedExtra(_ frame: SuperDropFrame, lane: SuperDropReceiverLane) {
        guard !ended else { return }
        switch frame {
        case .control(let json):
            guard case .success(let message) = SuperDropMessages.decode(json) else { return run(step(.malformed, lane: lane.index), from: lane) }
            if case .ping = message { return }
            touch()
            run(step(.received(message), lane: lane.index), from: lane)
        case .data(let offset, let bytes):
            receivedData(lane, offset: offset, bytes: bytes)
        }
    }

    // MARK: more lines (NB8, rule book §15)

    /// `join {id, tok}` was the first message after the hello of a new line (§15.3): it belongs to a transfer already running here, or it is refused like an unknown one.
    private func handleJoin(id: String, token: String) {
        helloTimer?.cancel()
        guard let book, let peer, speaksLines else {
            line.send(.control(SuperDropMessages.encode(.error(code: "unknown", id: id, index: nil), resume: true)))
            return finish(.notOurs)
        }
        switch book.lines.join(id: id, token: token, peer: peer) {
        case .refused:
            line.send(.control(SuperDropMessages.encode(.error(code: "unknown", id: id, index: nil), resume: true)))
            finish(.notOurs)
        case .joined(let host, let lane):
            handedOff = true
            finish(.notOurs)  // the question, the gate and the app's model are let go; the line itself is not closed
            host.attachLane(lane, line: line)
        }
    }

    /// An extra line passed the join check (on that line's queue): it takes frames for this transfer from now on.
    public func attachLane(_ index: Int, line extra: SuperDropLine) {
        let lane = SuperDropReceiverLane(index: index, line: extra)
        let accepted = lanes.withLock { table -> Bool in
            guard !ended else { return false }
            table[index] = lane
            return true
        }
        guard accepted else {
            extra.close()
            return
        }
        core.withLock { $0.laneJoined() }
        let now = lanes.withLock { $0.count }
        peakLines.withLock { $0 = max($0, now) }
        extra.onFrame = { [self] frame in receivedExtra(frame, lane: lane) }
        extra.onBadFrame = { [self] in run(step(.malformed, lane: index), from: lane) }
        extra.onEnd = { [self] _ in laneEnded(index) }
        if let id = offer?.id { extra.send(.control(SuperDropMessages.encode(.joined(id: id)))) }
        extra.startKeepAlive(pingSeconds: pingSeconds, deadSeconds: deadSeconds)
    }

    /// A line ended (on its own queue): the file it was writing goes back to the sender's work (§15.5); the transfer goes on over the other lines, or — with none left — as a transfer whose line broke (§13).
    private func laneEnded(_ index: Int) {
        let (removed, left) = lanes.withLock { table -> (SuperDropReceiverLane?, Int) in
            let gone = table.removeValue(forKey: index)
            return (gone, table.count)
        }
        if let removed {
            // with another line alive the file goes back to the sender's work and starts over; with none the transfer pauses as it is, for NB6 to continue (§13)
            if left > 0, let file = openIndex.withLock({ $0.removeValue(forKey: index) }) {
                restarted.withLock { _ = $0.insert(file) }
                core.withLock { $0.abandon(lane: index) }
                writer?.finishFile(slot: index)
                removed.entry = nil
            }
            if index != 0, let id = offer?.id, let book { book.lines.leave(id: id, lane: index, host: self) }
        }
        line.queue.async { [self] in
            guard !ended else { return }
            if lanes.withLock({ $0.isEmpty }) { run(step(.connectionClosed)) }
        }
    }

    /// The line that carries the conversation: the first one that is still alive.
    private var controlLine: SuperDropLine { lanes.withLock { $0.min { $0.key < $1.key }?.value.line } ?? line }

    /// NB13 (§20.4): the other computer's hello said `sig:1` — this line carries only tokens and `near`, no offer. It lives at most `signalSeconds`.
    private func beginSignalLine(json: Data) {
        helloTimer?.cancel()
        guard let peer, let onSignalLine else {
            line.send(.control(SuperDropMessages.encode(.error(code: "unknown", id: nil, index: nil))))
            return finish(.failed(.protocolViolation))
        }
        guard onSignalLine(peer) == .show else {
            line.send(.control(SuperDropMessages.encode(.error(code: "busy", id: nil, index: nil))))
            return finish(.busy)
        }
        signalLine = true
        onPeerSignal?(peer, SuperDropMessages.helloSignal(json))
        _ = after(Self.signalSeconds) { [weak self] in self?.finish(.pairingOnly) }
    }

    private func handleSignalLine(_ message: SuperDropMessage) {
        switch message {
        case .near(let epoch, let entries):
            if let peer, let reply = onNear?(peer, epoch, entries) { line.send(.control(SuperDropMessages.encode(reply))) }
            finish(.pairingOnly)
        case .ping: break
        default: finish(.failed(.protocolViolation))  // a signal line carries nothing else
        }
    }

    /// How long a signal line may live (§20.4).
    public static let signalSeconds = 5.0

    /// The pairing messages (§14.3), taken before the machine sees them: it would end the line on a message it does not know. `true` when `message` was one.
    private func handlePairing(_ message: SuperDropMessage, json: Data) -> Bool {
        switch message {
        case .pair(_, let alone):
            guard speaksPairing, let me, let peer, pairing == nil else {
                run(step(.malformed))  // a computer that did not say `pair:1`, or a second pairing on the line
                return true
            }
            if alone {
                // a line made only to pair: no offer will come, so the hello timer is let go and the pairing's own limit takes its place (§14.6)
                helloTimer?.cancel()
                let verdict = onPairingRequest?(peer, peerName) ?? .show
                guard verdict == .show else {
                    line.send(.control(SuperDropMessages.encode(.error(code: "busy", id: nil, index: nil))))
                    finish(.busy)
                    return true
                }
            } else if pairRefused {
                return true  // the question was refused: no code for this computer (§14.10)
            } else if !pairAsked {
                pendingPair = message  // the offer is still being read: answered once the computer is let in
                return true
            }
            pairAlone = alone
            let engine = SuperDropPairingEngine(role: .responder, me: me, peer: peer, queue: line.queue, timeoutSeconds: pairingSeconds) { [weak self] message in
                guard let self, !ended || lingering else { return }
                line.send(.control(SuperDropMessages.encode(message)))
            }
            engine.onCode = { [weak self] code in self?.onPairCode?(code) }
            engine.onResult = { [weak self] result in self?.pairingEnded(result) }
            pairing = engine
            onPairStarted?(alone, peerName, peerOS)
            engine.received(message)
            return true
        case .pairNonce, .pairOpen, .pairMatch:
            guard let pairing else {
                run(step(.malformed))  // a pairing message with no pairing under way
                return true
            }
            pairing.received(message)
            return true
        case .pairWant:
            run(step(.malformed))  // only a receiver says it
            return true
        default:
            return false
        }
    }

    private func pairingEnded(_ result: SuperDropPairingResult) {
        onPairResult?(result, pairAlone)
        if lingering {
            endLinger()
            return
        }
        if result == .failed {
            finish(.failed(.protocolViolation))
        } else if pairAlone {
            finish(result == .timedOut ? .failed(.timedOut) : .pairingOnly)
        }
    }

    private func armIfAccepted() {
        let waiting = core.withLock { $0.phase == .receiving || $0.isAcceptPending }
        if waiting { armIdleTimer() }
    }

    private func acceptNow() {
        guard core.withLock({ $0.phase == .asking && !$0.isAcceptPending }) else { return }
        answerTimer?.cancel()
        run(step(.userAccepted))
        armIdleTimer()
        onAccepted?()
    }

    /// Feed the machine one event (for the timers, which hold the session weakly).
    private func run(_ event: SuperDropReceiveMachine.Event) { run(step(event)) }

    /// `origin`: the line the event came on when it is not the first one. What belongs to the conversation (answers, questions, the end, the landing) goes on to the first
    /// line's queue; what belongs to the file of that line (open, check) is done where it is, on that line's queue.
    private func run(_ actions: [SuperDropAction], from origin: SuperDropReceiverLane? = nil) {
        for action in actions {
            if let origin, origin.index != 0 {
                switch action {
                case .openFile, .checkFile, .dropOpenFile, .removeFile: break
                default:
                    line.queue.async { [self] in run([action]) }
                    continue
                }
            }
            let lane = origin ?? primary
            switch action {
            case .send(let message):
                if !ended { sendControl(message) }
                if let tok = Self.token(of: message), let book, let id = offer?.id ?? Self.id(of: message), let peer {
                    book.lines.register(id: id, token: tok, peer: peer, host: self, cap: maxLines)
                }
            case .ask(let offer, let hasRoom, let limit):
                helloTimer?.cancel()
                guard let peer else { break }
                let question = Question(offer: offer, peer: peer, peerName: peerName, peerOS: peerOS, hasRoom: hasRoom, tooLargeLimit: limit, peerPairs: speaksPairing)
                let verdict = onQuestion?(question) ?? .show
                pairAsked = true
                if verdict != .show { pairRefused = true }
                switch verdict {
                case .busy, .blocked: run(step(.busy))
                case .limited(let wait): run(step(.limited(waitSeconds: wait)))
                case .show:
                    if hasRoom { answerTimer = after(answerSeconds) { [weak self] in self?.run(.answerTimeout) } }
                    if let waiting = pendingPair, !ended {
                        pendingPair = nil
                        _ = handlePairing(waiting, json: Data())
                    }
                }
            case .beginWriting:
                beginWriting()
            case .openFile(let index, let at):
                openFile(index, at: at, lane: lane)
            case .removeFile(let index):
                if let entry = core.withLock({ $0.list?.entries[index] }) { writer?.removeFile(entry.diskComponents) }
            case .checkChanges:
                break
            case .checkFile(let index, let sha256):
                checkFile(index, sha256: sha256, lane: lane)
            case .beginSending, .sendList:
                break
            case .dropOpenFile(let lane):
                dropOpenFile(onLane: lane)
            case .verify:
                verify()
            case .finish(let outcome):
                finish(outcome)
            }
        }
    }

    /// The file a lane was writing goes to another line (NB8): close it there, the next `openFile` starts it over.
    private func dropOpenFile(onLane lane: Int) {
        if let file = openIndex.withLock({ $0.removeValue(forKey: lane) }) { restarted.withLock { _ = $0.insert(file) } }
        writer?.finishFile(slot: lane)
    }

    /// The token a message hands out (`accept`, `go`).
    private static func token(of message: SuperDropMessage) -> String? {
        switch message {
        case .accept(_, let tok): tok
        case .go(_, _, let tok): tok
        default: nil
        }
    }
    private static func id(of message: SuperDropMessage) -> String? {
        switch message {
        case .accept(let id, _): id
        case .go(let id, _, _): id
        default: nil
        }
    }

    /// A message of the conversation goes out on the first line that is alive (its own queue).
    private func sendControl(_ message: SuperDropMessage) {
        var hello: SuperDropHelloSignal?
        if case .hello = message, let peer { hello = signalHello?(peer) }
        let data = SuperDropMessages.encode(message, resume: book != nil, pair: me != nil, lines: book != nil ? maxLines : 0, signal: hello)
        let target = controlLine
        if target === line {
            line.send(.control(data))
        } else {
            target.queue.async { target.send(.control(data)) }
        }
    }

    /// A transfer that was accepted must keep moving (rule book §9.3 rule 8): every frame starts the wait again.
    /// (NB8: one check for the whole transfer — every frame on any line only notes the time — instead of a new timer per frame.)
    private func armIdleTimer() {
        touch()
        guard idleTimer == nil else { return }
        scheduleIdleCheck(after: idleSeconds)
    }

    private func scheduleIdleCheck(after delay: Double) {
        idleTimer = after(delay) { [weak self] in
            guard let self, !ended else { return }
            idleTimer = nil
            let last = activity.withLock { $0 }
            let quiet = Double(DispatchTime.now().uptimeNanoseconds &- last.uptimeNanoseconds) / 1e9
            if quiet >= idleSeconds {
                run(.idleTimeout)
            } else {
                scheduleIdleCheck(after: idleSeconds - quiet + 0.01)
            }
        }
    }

    /// The person said yes and the whole list is good: make the working tree (every folder of the list; the files come as they are sent).
    private func beginWriting() {
        guard let list = core.withLock({ $0.list }) else { return run(step(.diskFailed)) }
        do {
            let holder = try ops.beginReceive(in: destination)
            self.holder = holder
            let writer = try SuperDropTreeWriter(root: holder.items)
            self.writer = writer
            for entry in list.entries where entry.isFolder { try writer.makeFolder(entry.diskComponents) }
            // links come after every folder they could be in (§12.3); a system that cannot make one writes a small file that keeps the target (§12.8)
            for entry in list.entries where entry.isLink {
                if rules.system == .windows {
                    try writer.makeLinkStandIn(entry.diskComponents, applying: application(for: entry, values: [:]))
                } else {
                    try writer.makeLink(entry.diskComponents, target: entry.link ?? "", applying: application(for: entry, values: [:]))
                }
            }
        } catch {
            return run(step(.diskFailed))
        }
        answerTimer?.cancel()
        armIdleTimer()
        startRecord()
    }

    /// The person said yes and the tree is made: write down what a restart needs (`list.json`, `resume.json`, §13.5) and hold the transfer in the book.
    private func startRecord() {
        guard speaksResume, let book, let holder, let offer, let peer, let list = core.withLock({ $0.list }), let offerText else { return }
        let saved = SuperDropSavedList(
            id: offer.id, peer: peer.string, peerName: peerName, peerOS: peerOS.token, destination: destination.path, offer: offerText, parts: partTexts,
            created: Date().timeIntervalSince1970)
        let progress = SuperDropProgress(id: offer.id, next: 0, at: 0, contact: Date().timeIntervalSince1970)
        guard SuperDropResumeFiles.writeList(saved, in: holder.folder), SuperDropResumeFiles.writeProgress(progress, in: holder.folder) else { return }
        writer?.durable = true
        recording = true
        floorIndex = 0
        recordClock.withLock { $0 = (.now(), 0) }
        book.add(SuperDropHeld(holder: holder, saved: saved, progress: progress, peer: peer, offer: offer, list: list, destination: destination))
        _ = book.takeOver(id: offer.id, close: letGoClosure())
        partTexts = []
    }

    /// Replace `resume.json` with where the transfer is on disk now (§13.5): the files being written are `fsync`ed first, so the record never says more than the disk has.
    /// NB8 (§15.6): on several lines files finish out of order, so `next` is the first file that is not whole and checked yet, and `at` is how much of it is held when a line
    /// has it open (else 0: whatever comes after it is written again). One writer of the record at a time; a second one that finds it busy leaves the work to the first.
    private func recordProgress(state: String = "paused") {
        guard recording, let holder, let id = offer?.id else { return }
        guard recordGate.try() else { return }
        defer { recordGate.unlock() }
        let (list, skipped, open, checkedNow) = core.withLock { ($0.list, $0.skipped, $0.openFiles, $0.checked) }
        guard let list else { return }
        writer?.sync()
        var next = floorIndex
        let whole = finishedFiles.withLock { $0 }
        while next < list.entries.count, !list.entries[next].isFile || skipped.contains(next) || whole.contains(next) || checkedNow.contains(next) { next += 1 }
        floorIndex = next
        var at: Int64 = 0
        if let file = open.first(where: { $0.file == next }), next < list.entries.count { at = min(file.bytes, list.entries[next].size) }
        let progress = SuperDropProgress(
            id: id, next: next, at: at, skipped: skipped.sorted(), sizes: sizeChanges.sorted { $0.key < $1.key }.map { [Int64($0.key), $0.value] },
            contact: Date().timeIntervalSince1970, state: state)
        _ = SuperDropResumeFiles.writeProgress(progress, in: holder.folder)
        book?.update(id: id) { $0 = progress }
        book?.setList(id: id, list)
        recordClock.withLock { $0 = (.now(), 0) }
    }

    private func noteData(_ count: Int) {
        guard recording else { return }
        let due = recordClock.withLock { clock -> Bool in
            clock.bytes += Int64(count)
            return clock.bytes >= SuperDropResume.recordBytes
                || Double(DispatchTime.now().uptimeNanoseconds &- clock.last.uptimeNanoseconds) / 1e9 >= SuperDropResume.recordSeconds
        }
        if due { recordProgress() }
    }

    /// The sender's `change` was taken (§13.6): remember the new sizes, and that skipped files stay skipped.
    private func noteChanges(_ files: [SuperDropSizeChange]) {
        let skippedNow = core.withLock { $0.skipped }
        for change in files where !skippedNow.contains(change.index) { sizeChanges[change.index] = change.size }
        recordProgress()
    }

    /// `resume {id}` came on this line as the first message after the hello (§13.4).
    private func handleResume(_ id: String) {
        guard let book, let peer else { return run(step(.malformed)) }
        helloTimer?.cancel()
        func refuse(_ code: String) {
            line.send(.control(SuperDropMessages.encode(.error(code: code, id: id, index: nil), resume: true)))
            finish(.notOurs)
        }
        if let mayResume, !mayResume(peer) { return refuse("later") }
        switch book.answer(id: id, peer: peer) {
        case .unknown: refuse("unknown")
        case .later: refuse("later")
        case .saved:
            line.send(.control(SuperDropMessages.encode(.saved(id: id, names: nil), resume: true)))
            finish(.notOurs)
        case .proceed(let held):
            guard FileSystem.exists(held.holder.items), let newWriter = try? SuperDropTreeWriter(root: held.holder.items) else {
                // the working place is gone: nothing can be continued (§13.5)
                book.remove(id: id)
                ops.endReceive(held.holder)
                return refuse("unknown")
            }
            continueHeld(held, writer: newWriter)
        }
    }

    private func continueHeld(_ held: SuperDropHeld, writer newWriter: SuperDropTreeWriter) {
        guard let book else { return }
        let id = held.saved.id
        // the newest valid resume wins (§13.7): whatever line carried this transfer before is let go, and writes nothing more
        let previous = book.takeOver(id: id, close: letGoClosure())
        previous?()
        let reconciled = SuperDropResumeFiles.reconcile(list: held.list, progress: held.progress, items: held.holder.items)
        holder = held.holder
        writer = newWriter
        newWriter.durable = true
        offer = held.offer
        peerName = held.saved.peerName
        peerOS = SuperDropOS(token: held.saved.peerOS)
        isRestored = true
        recording = true
        floorIndex = reconciled.next
        sizeChanges = Dictionary(uniqueKeysWithValues: held.progress.sizes.compactMap { $0.count == 2 ? (Int($0[0]), $0[1]) : nil })
        ops.ledger?.adopt(holder: held.holder.folder)
        finishedFiles.withLock { $0 = [] }
        restarted.withLock { $0 = [] }
        let restoreActions = core.withLock {
            $0.restore(
                offer: held.offer, list: held.list, next: reconciled.next, at: reconciled.at, filesDone: reconciled.filesDone,
                bytes: reconciled.bytes, skipped: Set(held.progress.skipped), expected: reconciled.expected)
        }
        run(restoreActions)
        armIdleTimer()
        book.update(id: id) { $0.next = reconciled.next; $0.at = reconciled.at; $0.contact = Date().timeIntervalSince1970 }
        recordProgress()
        onResumed?(held, reconciled)
        onBytes?(core.withLock { $0.bytesReceived })
    }

    private func openFile(_ index: Int, at: Int64, lane: SuperDropReceiverLane) {
        guard let entry = core.withLock({ $0.list?.entries[index] }) else { return run(step(.diskFailed, lane: lane.index), from: lane) }
        lane.hasher = SHA256()
        let slot = lane.index
        do {
            if isRestored || at > 0 || restarted.withLock({ $0.remove(index) != nil }) {
                try writer?.resumeFile(entry.diskComponents, keeping: at, slot: slot)
                // the SHA-256 is one hash over the whole file: what is already held is read back into it (§13.5)
                if at > 0 { try writer?.readBack(entry.diskComponents, count: at) { lane.hasher.update(data: $0); lane.line.busy() } }
            } else {
                try writer?.beginFile(entry.diskComponents, slot: slot)
            }
        } catch { return run(step(.diskFailed, lane: lane.index), from: lane) }
        openIndex.withLock { $0[slot] = index }
        lane.entry = entry
        lane.streamPosition = at
        lane.bigIndex = 0
        lane.bigBuffer = Data()
        lane.bigValues = [:]
        onFile?(entry.path, core.withLock { $0.filesDone })
    }

    private func checkFile(_ index: Int, sha256: String, lane: SuperDropReceiverLane) {
        if let entry = lane.entry {
            var values = lane.bigValues
            for attribute in entry.mac?.attributes ?? [] { values[attribute.name] = attribute.value }
            writer?.finishFile(applying: entry.mac == nil && rules.system == .mac ? nil : application(for: entry, values: values), slot: lane.index)
        } else {
            writer?.finishFile(slot: lane.index)
        }
        lane.entry = nil
        openIndex.withLock { $0[lane.index] = nil }
        let digest = SuperDropHex.encode(Array(lane.hasher.finalize()))
        let good = digest == sha256
        if good { finishedFiles.withLock { _ = $0.insert(index) } }
        let (actions, done, path) = core.withLock { machine -> ([SuperDropAction], Int, String) in
            let actions = machine.handle(.fileChecked(good), lane: lane.index)
            return (actions, machine.filesDone, machine.list?.entries[index].path ?? "")
        }
        if !actions.isEmpty { run(actions, from: lane) }
        let due = recordClock.withLock { Double(DispatchTime.now().uptimeNanoseconds &- $0.last.uptimeNanoseconds) / 1e9 >= 1 }
        if recording, !ended, due { recordProgress() }
        if !ended { onFile?(path, done) }
    }

    private func application(for entry: SuperDropList.Entry, values: [String: Data]) -> SuperDropMacApplication {
        SuperDropMacApplication(
            mac: entry.mac ?? SuperDropMacData(), values: values, link: entry.link, mode: rules.system == .windows ? .windows : .mac)
    }

    /// Hand the bytes of one data frame to the file or, past its own bytes, to the big attribute being filled (§12.5). Every size was checked by the machine.
    /// The bytes are hashed and written from the frame's own buffer (no copy).
    private func splitStream(_ bytes: Data, lane: SuperDropReceiverLane) throws {
        let slot = lane.index
        guard let entry = lane.entry else {
            lane.hasher.update(data: bytes)
            try writer?.write(bytes, slot: slot)
            return
        }
        lane.hasher.update(data: bytes)
        // the common case: the whole frame is the file's own bytes
        if lane.streamPosition + Int64(bytes.count) <= entry.size {
            try writer?.write(bytes, slot: slot)
            lane.streamPosition += Int64(bytes.count)
            return
        }
        var rest = bytes[...]
        while !rest.isEmpty {
            if lane.streamPosition < entry.size {
                let take = Int(min(Int64(rest.count), entry.size - lane.streamPosition))
                try writer?.write(Data(rest.prefix(take)), slot: slot)
                rest = rest.dropFirst(take)
                lane.streamPosition += Int64(take)
            } else {
                let bigs = entry.mac?.big ?? []
                guard lane.bigIndex < bigs.count else { throw SuperDropTreeWriter.Failure.cannotWrite }
                let item = bigs[lane.bigIndex]
                let take = Int(min(Int64(rest.count), item.size - Int64(lane.bigBuffer.count)))
                lane.bigBuffer.append(rest.prefix(take))
                rest = rest.dropFirst(take)
                lane.streamPosition += Int64(take)
                if Int64(lane.bigBuffer.count) == item.size {
                    lane.bigValues[item.name] = lane.bigBuffer
                    lane.bigBuffer = Data()
                    lane.bigIndex += 1
                }
            }
        }
    }

    /// Every file is whole and checked: give each top-level item its name, all or none.
    private func verify() {
        // folders last, children first: a folder's dates are right only once nothing more is made in it (§12.7)
        if let list = core.withLock({ $0.list }) {
            for entry in list.entries.reversed() where entry.isFolder {
                writer?.finishFolder(entry.diskComponents, applying: application(for: entry, values: Dictionary(uniqueKeysWithValues: (entry.mac?.attributes ?? []).map { ($0.name, $0.value) })))
            }
        }
        writer?.close()
        writer = nil
        guard let list = core.withLock({ $0.list }), let holder else { return run(step(.verified(false))) }
        let tops = list.entries.filter(\.isTopLevel).map { (name: $0.path, isFolder: $0.isFolder) }
        do {
            saved = try ops.landReceived(holder, tops: tops, in: destination)
        } catch {
            return run(step(.verified(false)))
        }
        lockReceived(list: list, landed: saved)
        run(step(.verified(true)))
    }

    /// *Locked* goes on last, once every item has its name (a locked item cannot be renamed or filled), children before the folder that holds them
    /// (rule book §12.7). Best effort: a volume with no such flag leaves the item as it is. Never follows a link (`lchflags`).
    private func lockReceived(list: SuperDropList, landed: [URL]) {
        let tops = list.entries.filter(\.isTopLevel)
        guard tops.count == landed.count else { return }
        var landedName: [String: String] = [:]
        for (top, url) in zip(tops, landed) { landedName[top.topLevelName] = url.path }
        for entry in list.entries.reversed() where entry.mac?.isLocked == true && !entry.isLink {
            let components = entry.diskComponents
            guard let base = landedName[entry.topLevelName] else { continue }
            let path = components.count > 1 ? base + "/" + components.dropFirst().joined(separator: "/") : base
            var info = stat()
            guard lstat(path, &info) == 0 else { continue }
            lchflags(path, info.st_flags | UInt32(UF_IMMUTABLE))
        }
    }

    /// The transfer ended in a way that leaves the line sound: a pairing on it is not cut off with it (§14.5).
    static func lingers(after outcome: SuperDropOutcome) -> Bool {
        switch outcome {
        // a question nobody answered is closed by its receiver (§9.3 rule 9): the sender hears "No answer" from that close, so nothing lingers
        case .done, .declined, .noSpace, .tooLarge: true
        default: false
        }
    }

    private func endLinger() {
        guard lingering else { return }
        lingering = false
        pairing = nil
        onPairCode = nil
        onPairResult = nil
        onPairStarted = nil
        line.finish()
    }

    private func finish(_ outcome: SuperDropOutcome) {
        guard !ended else { return }
        ended = true
        helloTimer?.cancel()
        answerTimer?.cancel()
        idleTimer?.cancel()
        // a transfer that was accepted and written down waits (§13.3): the record is made exact, the working place stays and so does its ledger entry
        var outcome = outcome
        var kept = false
        if outcome == .paused {
            if superseded {
                outcome = .notOurs
            } else if recording, holder != nil {
                recordProgress()
                kept = true
            } else {
                outcome = .failed(.connectionLost)
            }
        }
        // NB8: the lines of this transfer end with it, and nobody can join it any more
        if !handedOff {
            if let id = offer?.id { book?.lines.unregister(id: id, host: self) }
            let extras = lanes.withLock { table in
                let list = table.filter { $0.key != 0 }.map(\.value)
                for lane in list { table[lane.index] = nil }
                return list
            }
            for lane in extras {
                lane.line.onEnd = nil
                lane.line.queue.async { [lane, outcome] in
                    if case .done = outcome { lane.line.finish() } else { lane.line.close() }
                }
            }
        }
        writer?.close()
        writer = nil
        if outcome == .notOurs, superseded {
            // another line owns the working place now
        } else if !kept {
            // whatever is left of the hidden working place goes: nothing of a transfer that did not finish is kept (after landing it is an empty tree)
            if let holder {
                ops.endReceive(holder)
                if let id = offer?.id {
                    if outcome == .done, let peer { book?.markFinished(id: id, peer: peer) } else { book?.remove(id: id) }
                }
            }
        }
        holder = nil
        if outcome == .done { names = core.withLock { $0.namesReport } }
        let linger = !superseded && pairing?.isRunning == true && Self.lingers(after: outcome)
        if handedOff { /* the line lives on as a lane of the transfer it joined */ } else if superseded { line.close() } else if !linger { line.finish() }
        onEnd?(outcome, outcome == .done ? saved : [])
        // let go of everything the app hung on this session (they point back at it): it is released with its line
        if linger {
            lingering = true
        } else {
            pairing?.cancel()
            pairing = nil
            onPairCode = nil
            onPairResult = nil
            onPairStarted = nil
        }
        onQuestion = nil
        onPairingRequest = nil
        wantsPairing = nil
        mayResume = nil
        onBytes = nil
        onFile = nil
        onAccepted = nil
        onNames = nil
        onResumed = nil
        onEnd = nil
    }

    private func after(_ seconds: Double, _ work: @escaping @Sendable () -> Void) -> DispatchWorkItem {
        let item = DispatchWorkItem(block: work)
        line.queue.asyncAfter(deadline: .now() + seconds, execute: item)
        return item
    }
}
