import CryptoKit
import Foundation
import Network
import Synchronization
import UniformTypeIdentifiers

/// One line of a transfer, seen from the sending side (NB8, rule book §15). The first line (index 0) is the session's own and runs on the session's queue; every other one has a queue
/// of its own. What only the line's queue touches is plain; what the session reads from another queue is behind `state`.
final class SuperDropSenderLane: @unchecked Sendable {  // fields are confined to `queue`, or behind `state`
    struct State {
        var alive = true
        var joined = false
        var idle = false
        var retiring = false
        /// Every file this line was given, in order: when the line is lost they all go back to the work list, because nobody can tell which of them arrived (§15.5).
        var submitted: [(index: Int, mark: Int64)] = []
    }

    enum Stage { case body, big, end }
    struct OpenFile {
        var index: Int
        var entry: SuperDropManifest.Entry
        var handle: FileHandle?
        var hasher = SHA256()
        var sent: Int64 = 0
        var stage = Stage.body
        var bigIndex = 0
        var bigData: Data?
        var bigPosition = 0
    }

    let index: Int
    let line: SuperDropLine
    let queue: DispatchQueue
    let road: SuperDropRoadKind?
    let state = Mutex(State())
    // on `queue`
    var file: OpenFile?
    var deferred: Int?
    var batch = Data()
    var batchFiles = 0
    var outstanding = 0
    var pumping = false
    var batchBytes = 0
    var queuedBytes: Int64 = 0
    var completedBytes: Int64 = 0
    var throttling = false
    var scratch: UnsafeMutableRawPointer?
    var scratchCapacity = 0

    init(index: Int, line: SuperDropLine, queue: DispatchQueue, road: SuperDropRoadKind?) {
        self.index = index
        self.line = line
        self.queue = queue
        self.road = road
    }

    deinit { scratch?.deallocate() }

    /// On `queue`: the line is over; nothing of the file it was on is kept.
    func releaseFile() {
        try? file?.handle?.close()
        file = nil
        batch = Data()
        batchFiles = 0
        batchBytes = 0
    }

    var isAlive: Bool { state.withLock { $0.alive } }
    var isIdle: Bool { state.withLock { $0.idle } }
    var isRetiring: Bool { state.withLock { $0.retiring } }

    func ensureScratch(_ capacity: Int) -> UnsafeMutableRawPointer {
        if let scratch, scratchCapacity >= capacity { return scratch }
        scratch?.deallocate()
        let made = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
        scratch = made
        scratchCapacity = capacity
        return made
    }
}

/// The sending end of one connection (rule book §9): connects, proves nothing but checks the other end's ID, offers the files and folders
/// (the offer, then the list) and — only after Accept — sends the files, each in pieces, hashed as they are read. The session and its first line run on `queue`;
/// with several lines (§15) every other line has a queue of its own and takes whole files from one work list. `cancel()` may be called from any thread.
public final class SuperDropSenderSession: @unchecked Sendable {  // the session is confined to `queue`; see `SuperDropSenderLane` for the lines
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
    private var manifest: SuperDropManifest
    private var listParts: [SuperDropMessage]
    private var machine: SuperDropSendMachine
    private let pieceBytes: Int
    private let throttleMilliseconds: Int
    private let helloSeconds: Double
    private let answerSeconds: Double
    private let idleSeconds: Double
    /// Tests only (`@testable`): say a wrong SHA-256 in every `fileend`, as a sender with a damaged disk or a hostile one would.
    var lieAboutDigest = false
    private var helloTimer: DispatchWorkItem?
    private var answerTimer: DispatchWorkItem?
    private var ended = false
    public let offer: SuperDropOffer
    // NB6: resume (rule book §13)
    private let resuming: Bool
    private let expectedPeer: SuperDropID
    private let recordedName: String
    private let speaksResume: Bool
    /// List indices the receiver will not take (§13.6).
    private var skippedSet: Set<Int>
    /// Where the first file continues (0 = from its first byte) and the first list index that still goes out (resume only).
    private let firstAtBox = Mutex<Int64>(0)
    private var firstAt: Int64 {
        get { firstAtBox.withLock { $0 } }
        set { firstAtBox.withLock { $0 = newValue } }
    }
    private var firstIndex = -1
    /// What the sender keeps to continue after this app was quit, and where (nil: nothing is written down).
    public private(set) var record: SuperDropOutgoingRecord?
    private let outgoing: SuperDropOutgoingFiles?
    /// Seconds between pings and of silence that ends a line (§13.2); tests shorten them.
    public var pingSeconds = SuperDropResume.pingSeconds
    public var deadSeconds = SuperDropResume.deadSeconds

    public var onPhase: (@Sendable (Phase) -> Void)?
    /// Bytes handed to the network and taken by it so far (all files, all lines); called on `queue`.
    public var onBytes: (@Sendable (Int64) -> Void)?
    /// The file now going out (its path in the list) and how many files are finished.
    public var onFile: (@Sendable (String, Int) -> Void)?
    public var onEnd: (@Sendable (SuperDropOutcome) -> Void)?
    /// NB16: the line is up and the other end showed this key (X9.63); the computer is the one the person picked, because the check passed.
    public var onPeerKey: (@Sendable (SuperDropID, [UInt8]) -> Void)?
    /// NB16: the key the TLS handshake proved for the computer this session talks to (X9.63).
    public var peerKey: [UInt8]? { line.peerKey }
    /// The lines carrying the transfer changed (§15): how many are open, and the road of the best of them (`nil`: it cannot be told). On `queue`.
    public var onLines: (@Sendable (Int, SuperDropRoadKind?) -> Void)?
    // NB7: pairing (rule book §14)
    /// This computer's own ID; set it to speak the pairing section (the hello then says `pair:1`).
    public var me: SuperDropID?
    /// NB13 (§20.3.5, §20.4.1): the Bluetooth members this computer's hello carries for the computer it is calling (`nil` = none), and what the other's hello told.
    public var signalHello: (@Sendable (SuperDropID) -> SuperDropHelloSignal?)?
    public var onPeerSignal: (@Sendable (SuperDropID, SuperDropHelloSignal) -> Void)?
    /// This computer already trusts the other one: it does not start a pairing by itself (only when asked with `pairwant`) and confirms the code on its own.
    public var trustsPeer = false
    /// The code is known (on the queue).
    public var onPairCode: (@Sendable (String) -> Void)?
    /// The pairing ended (once).
    public var onPairResult: (@Sendable (SuperDropPairingResult) -> Void)?
    /// Tests: seconds a pairing may take.
    public var pairingSeconds = Double(SuperDropPairCode.timeoutSeconds)
    private var pairing: SuperDropPairingEngine?
    private var speaksPairing = false
    /// What the receiver said it changed in the names (its `saved`); read in `onEnd`, nil when it changed none.
    public private(set) var names: SuperDropNamesReport?

    // NB8: roads and lines (rule book §15)
    /// The most lines this computer opens for one transfer (1…4); 1 = never says `lines` in its hello.
    public var maxLines = SuperDropLaneRegistry.maxLines
    /// Tests and the e2e seam: do not speak `lines` at all, as a computer from before NB8.
    public var speaksLines = true
    /// Seconds a new line may take to come up before it is dropped without a word (§15.1).
    public var laneConnectSeconds = 2.0
    /// Tests and the e2e seam only: a pause after every piece on a line, by the kind of road it runs on (a slow Wi-Fi next to a quick cable); a road not named here uses `throttleMilliseconds`.
    public var roadThrottleMilliseconds: [SuperDropRoadKind: Int] = [:]
    private func throttle(of lane: SuperDropSenderLane) -> Int { lane.road.flatMap { roadThrottleMilliseconds[$0] } ?? throttleMilliseconds }
    private let tls: SuperDropTLS
    private let primaryEndpoint: NWEndpoint
    private let helloName: String
    private let helloOS: String
    private var roads: [SuperDropRoadEndpoint] = []
    private var peerLines = 1
    /// NB12: what the other computer's hello said about its versions (for "needs an update", rule book §19.6).
    public private(set) var peerVersions: [Int]?
    public private(set) var peerAppVersion: String?
    private var primaryLane: SuperDropSenderLane!
    /// The lines that carry the transfer (joined and alive), the first included; on `queue`.
    private var lanes: [SuperDropSenderLane] = []
    private var connecting: [SuperDropSenderLane] = []
    private var controlLane: SuperDropSenderLane!
    private var primaryAlive = true
    private var nextLaneIndex = 1
    private var workList: SuperDropWorkList?
    private var governor = SuperDropLineGovernor()
    /// The numbers the line-count rule starts from (tests and the e2e seam shorten them); `maxLines` and the peer's capability still cap it.
    public var lineRule = SuperDropLineGovernor()
    private var governorTimer: DispatchSourceTimer?
    private var totalBytes: Int64 = 0
    private var lastLinesReport: (Int, SuperDropRoadKind?)?
    /// The most lines that carried the transfer at one moment (tests, state).
    public private(set) var peakLines = 1
    /// Lines opened for the transfer after the first, whether they stayed or not (tests, state).
    public private(set) var linesOpened = 0
    private struct Flags {
        var sending = false
        var ended = false
    }
    private let flags = Mutex(Flags())
    private struct Counters {
        var sent: Int64 = 0
        var finished = 0
        var reportPending = false
        var begun = 0
    }
    private let counters = Mutex(Counters())
    private let activity = Mutex(DispatchTime.now())
    private var idleCheckScheduled = false
    private var doneSent = false
    private let firstTaken = Mutex(false)
    /// A file this small goes out whole in one batch with others (§15.7); anything bigger, with big attributes or after a resume goes in pieces.
    static let smallFileLimit = 1 << 20
    private let outstandingLimit = 4 << 20
    private let batchLimit = 512 << 10
    private let batchFilesLimit = 64

    /// - Parameters:
    ///   - peer: the ID the person chose on the map; the handshake fails when the other end shows another.
    ///   - answerSeconds: how long to wait for an answer (a little longer than the receiver's 2 minutes, which closes the line first).
    ///   - pieceBytes: size of a data frame (8 MiB at most, §9.1).
    ///   - throttleMilliseconds: a pause after every piece (tests only).
    ///   - interface: the interface the first line is held to (`requiredInterface`), `roadKind` its kind (§15.1).
    public init(
        manifest: SuperDropManifest, offer: SuperDropOffer, peer: SuperDropID, endpoint: NWEndpoint, tls: SuperDropTLS, helloName: String, os: String,
        answerSeconds: Double = Double(SuperDropReceiving.answerSeconds) + 10, helloSeconds: Double = Double(SuperDropReceiving.helloSeconds),
        pieceBytes: Int = SuperDropFrame.maxPieceBytes, throttleMilliseconds: Int = 0, idleSeconds: Double = Double(SuperDropReceiving.idleSeconds),
        resuming record: SuperDropOutgoingRecord? = nil, outgoing: SuperDropOutgoingFiles? = nil, speaksResume: Bool = true, peerName: String = "",
        interface: NWInterface? = nil, roadKind: SuperDropRoadKind? = nil
    ) {
        queue = DispatchQueue(label: "app.superexplorer.superdrop.send")
        let refusal = SuperDropRefusal()
        self.refusal = refusal
        let parameters = tls.parameters(expecting: peer, onRefused: { refusal.set($0) })
        if let interface { parameters.requiredInterface = interface }
        let connection = NWConnection(to: endpoint, using: parameters)
        line = SuperDropLine(connection: connection, queue: queue)
        self.tls = tls
        primaryEndpoint = endpoint
        self.helloName = helloName
        helloOS = os
        self.manifest = manifest
        self.offer = offer
        listParts = manifest.parts(id: offer.id)
        resuming = record != nil
        expectedPeer = peer
        recordedName = peerName
        self.speaksResume = speaksResume
        self.outgoing = outgoing
        self.record = record
        skippedSet = Set(record?.skipped ?? [])
        let shape = record == nil ? nil : SuperDropSendMachine.Shape(isFile: manifest.entries.map { !$0.isFolder && $0.link == nil }, size: manifest.entries.map(\.size))
        machine = SuperDropSendMachine(offer: offer, helloName: helloName, os: os, resuming: shape, unanswered: record?.unanswered == true)
        self.pieceBytes = max(1, min(pieceBytes, SuperDropFrame.maxPieceBytes))
        self.throttleMilliseconds = throttleMilliseconds
        self.helloSeconds = helloSeconds
        self.answerSeconds = answerSeconds
        self.idleSeconds = idleSeconds
        let first = SuperDropSenderLane(index: 0, line: line, queue: queue, road: roadKind)
        first.state.withLock {
            $0.joined = true
            $0.idle = true
        }
        primaryLane = first
        controlLane = first
        lanes = [first]
    }

    public func start() {
        queue.async { [self] in
            line.onReady = { [self] _ in
                if let key = line.peerKey { onPeerKey?(expectedPeer, key) }
                run(machine.handle(.start))
            }
            line.onFrame = { [self] frame in received(frame) }
            line.onBadFrame = { [self] in run(machine.handle(.malformed)) }
            line.onEnd = { [self] _ in
                if lingering {
                    pairing?.cancel()
                    endLinger()
                    return
                }
                primaryEnded()
            }
            onPhase?(.connecting)
            helloTimer = after(helloSeconds) { [weak self] in self?.run(.helloTimeout) }
            line.start()
        }
    }

    public func cancel() { queue.async { [self] in run(machine.handle(.userCancelled)) } }
    /// This side's person pressed "They match" (`true`) or "They don't match" (`false`) (§14.5).
    public func pairingPress(_ ok: Bool) { queue.async { [self] in pairing?.press(ok) } }
    /// End the pairing with nothing stored (a block, "Not now"); the transfer goes on.
    public func cancelPairing() { queue.async { [self] in pairing?.cancel() } }
    /// The code the pairing shows, once known.
    public var pairingCode: String? { queue.sync { pairing?.code } }
    /// Put the transfer away: every line is closed and the transfer waits (quit, §13.9). The end reaches `onEnd` as `.paused` when the other computer speaks §13.
    public func pause() {
        queue.async { [self] in
            for lane in lanes where lane !== primaryLane { lane.queue.async { lane.line.close() } }
            line.close()
        }
    }
    /// Break the lines as a cable pulled out would (tests only: the e2e seam `superdrop.test.cut-line`).
    public func cutLine() {
        queue.async { [self] in
            for lane in lanes where lane !== primaryLane { lane.queue.async { lane.line.cut() } }
            line.cut()
        }
    }
    /// Break one line (tests only): `index` 0 is the first line.
    public func cutLane(_ index: Int) {
        queue.async { [self] in
            guard let lane = lanes.first(where: { $0.index == index }) else { return }
            if lane === primaryLane { line.cut() } else { lane.queue.async { lane.line.cut() } }
        }
    }
    /// The record as it is now (after the session ended).
    public func currentRecord() -> SuperDropOutgoingRecord? { queue.sync { record } }

    /// How many lines carry the transfer now and the kinds of their roads, in line order (tests, state).
    public func lineSnapshot() -> [SuperDropRoadKind?] { queue.sync { lanes.map(\.road) } }

    // MARK: on the queue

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
        guard case .control(let json) = frame else { return run(machine.handle(.malformed)) }  // the other end sends no file
        switch SuperDropMessages.decode(json) {
        case .failure: run(machine.handle(.malformed))
        case .success(let message):
            if case .ping = message {  // the line lives; nothing moved (§13.2)
                record?.contact = Date().timeIntervalSince1970
                return
            }
            if case .hello(let versions, _, _) = message {
                peerVersions = versions
                peerAppVersion = SuperDropMessages.helloAppVersion(json)
            }
            if case .hello = message {
                machine.peerResumes = speaksResume && SuperDropMessages.helloAdvertisesResume(json)
                speaksPairing = me != nil && SuperDropMessages.helloAdvertisesPairing(json)
                peerLines = machine.peerResumes && speaksLines && maxLines > 1 ? SuperDropMessages.helloLines(json) : 1
                let told = SuperDropMessages.helloSignal(json)
                if !told.isEmpty { onPeerSignal?(expectedPeer, told) }
            }
            if case .error(let code, _, _) = message, code == "busy" { machine.busyWait = SuperDropMessages.errorWait(json) }
            if handlePairing(message) { return }
            var isLater = false
            if case .error(let code, _, _) = message, code == "later" { isLater = true }  // "come back later" is no proof the transfer is held (§13.8)
            if machine.peerResumes, !isLater { record?.contact = Date().timeIntervalSince1970 }
            run(machine.handle(.received(message)))
            if case .hello = message, machine.peerResumes, !ended { line.startKeepAlive(pingSeconds: pingSeconds, deadSeconds: deadSeconds) }
            // the offer is out; a computer that is not trusted yet starts the pairing right behind it (§14.4)
            if case .hello = message, speaksPairing, !trustsPeer, !ended { startPairing() }
        }
    }

    private func startPairing() {
        guard let me, pairing == nil, !ended else { return }
        let engine = SuperDropPairingEngine(role: .initiator, me: me, peer: expectedPeer, queue: queue, timeoutSeconds: pairingSeconds) { [weak self] message in
            guard let self, !ended || lingering else { return }
            line.send(.control(SuperDropMessages.encode(message)))
        }
        engine.onCode = { [weak self] code in
            guard let self else { return }
            onPairCode?(code)
            if trustsPeer { engine.press(true) }  // it was trusted before: the other side only needs this computer's yes (§14.5)
        }
        engine.onResult = { [weak self] result in
            guard let self else { return }
            onPairResult?(result)
            if lingering {
                endLinger()
            } else if result == .failed {
                run(machine.handle(.malformed))
            }
        }
        pairing = engine
        engine.start(alone: false)
    }

    /// The pairing messages (§14.3) are taken before the machine sees them (it would end the line on a message it does not know).
    private func handlePairing(_ message: SuperDropMessage) -> Bool {
        switch message {
        case .pairWant:
            guard speaksPairing else { run(machine.handle(.malformed)); return true }
            if pairing == nil { startPairing() }
            return true
        case .pairNonce, .pairOpen, .pairMatch, .pair:
            guard let pairing else { run(machine.handle(.malformed)); return true }
            pairing.received(message)
            return true
        default:
            return false
        }
    }

    private func run(_ event: SuperDropSendMachine.Event) { run(machine.handle(event)) }

    /// A control message goes out on the line that carries the conversation: the first, or — when that one was lost and others live — the first of those (§15.5).
    private func sendControl(_ data: Data) {
        guard !ended else { return }
        let lane = controlLane!
        if lane.queue === queue {
            lane.line.send(.control(data))
        } else {
            lane.queue.async { lane.line.send(.control(data)) }
        }
    }

    private func helloSignal(for message: SuperDropMessage) -> SuperDropHelloSignal? {
        guard case .hello = message else { return nil }
        return signalHello?(expectedPeer)
    }

    private var wantsLines: Int { speaksResume && speaksLines && maxLines > 1 ? maxLines : 0 }

    private func run(_ actions: [SuperDropAction]) {
        for action in actions {
            switch action {
            case .send(let message):
                sendControl(SuperDropMessages.encode(message, resume: speaksResume, pair: me != nil, lines: wantsLines, signal: helloSignal(for: message)))
                if case .resume = message {
                    helloTimer?.cancel()
                    helloTimer = after(helloSeconds) { [weak self] in self?.run(.helloTimeout) }  // `have` must come soon
                    onPhase?(.waiting)
                }
                if case .offer = message {
                    // written down before the answer: a break from here on may or may not have come after "yes" (§13.3)
                    if record == nil, speaksResume, machine.peerResumes, let outgoing {
                        let made = SuperDropOutgoingRecord.make(manifest: manifest, offer: offer, peer: expectedPeer, peerName: recordedName, unanswered: true)
                        record = made
                        outgoing.write(made)
                        machine.holdsRecord = true
                    }
                    helloTimer?.cancel()
                    answerTimer = after(answerSeconds) { [weak self] in self?.run(.answerTimeout) }
                    onPhase?(.waiting)
                }
            case .sendList:
                // the whole list goes out right after the offer, before any answer (§9.3 rule 3); the receiver checks it as it comes
                for part in listParts { sendControl(SuperDropMessages.encode(part)) }
                listParts = []
            case .beginSending:
                answerTimer?.cancel()
                helloTimer?.cancel()
                beginSending()
            case .checkChanges(let next, let at):
                checkChanges(next: next, at: at)
            case .ask, .beginWriting, .openFile, .removeFile, .checkFile, .verify, .dropOpenFile:
                break
            case .finish(let outcome):
                finish(outcome)
            }
        }
    }

    /// The receiver said yes (or, after a resume, `go`): the files go out. A first time the transfer is written down (§13.9).
    private func beginSending() {
        var sentAtStart: Int64 = 0
        var from = 0
        if resuming {
            for skip in machine.skipped { skippedSet.insert(skip.index) }
            record?.skipped = skippedSet.sorted()
            from = max(0, machine.next)
            firstIndex = from
            // what the receiver holds counts as sent: the files before `next` and the first file's `at`
            sentAtStart = SuperDropResume.bytesAfterHave(
                sizes: manifest.entries.indices.map { index in
                    let entry = manifest.entries[index]
                    return entry.isFolder || entry.link != nil || skippedSet.contains(index) ? 0 : entry.size + (entry.mac?.bigBytes ?? 0)
                }, next: from, at: firstAt)
            record?.unanswered = nil
            counters.withLock { $0.sent = sentAtStart }
            saveRecord()
        } else if record?.unanswered == true {
            record?.unanswered = nil  // the receiver said yes
            saveRecord()
        }
        let work = SuperDropWorkList(isFile: manifest.entries.map { !$0.isFolder && $0.link == nil }, first: from)
        for index in skippedSet { work.skip(index) }
        workList = work
        totalBytes = sentAtStart
        for index in manifest.entries.indices where index >= from && !manifest.entries[index].isFolder && manifest.entries[index].link == nil && !skippedSet.contains(index) {
            totalBytes += manifest.entries[index].size + (manifest.entries[index].mac?.bigBytes ?? 0)
        }
        flags.withLock { $0.sending = true }
        reportLines()
        onPhase?(.sending)
        onBytes?(sentAtStart)
        armIdleTimer()
        primaryLane.state.withLock { $0.idle = false }
        pump(primaryLane)
        if peerLines > 1, machine.lineToken != nil {
            governor = SuperDropLineGovernor(
                maxLines: min(maxLines, peerLines), startAfter: lineRule.startAfter, interval: lineRule.interval, minGain: lineRule.minGain, minRemaining: lineRule.minRemaining)
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 0.25, repeating: 0.25)
            timer.setEventHandler { [weak self] in self?.governorTick() }
            governorTimer = timer
            timer.resume()
            evaluateRoads()
        }
    }

    /// Resume (§13.6): look at every file from list index `next` on and say which are not what the list said.
    private func checkChanges(next: Int, at: Int64) {
        var changes: [SuperDropSizeChange] = []
        var firstChanged = false
        for index in next..<manifest.entries.count {
            let entry = manifest.entries[index]
            guard !entry.isFolder, entry.link == nil, !skippedSet.contains(index) else { continue }
            guard let now = SuperDropStamp.read(manifest.sourcePath(ofEntry: index)) else { return run(machine.handle(.diskFailed)) }  // gone: `cancel disk`
            let listed = SuperDropStamp(size: entry.size, mtimeNs: entry.mtimeNs, device: entry.device, inode: entry.inode)
            guard SuperDropChangeRule.changed(listed: listed, now: now) else { continue }
            if index == next { firstChanged = true }
            if now.size != entry.size {
                changes.append(SuperDropSizeChange(index: index, size: now.size))
                record?.sizes.removeAll { $0.first == Int64(index) }
                record?.sizes.append([Int64(index), now.size])
            }
            manifest.entries[index].size = now.size
            manifest.entries[index].mtimeNs = now.mtimeNs
            manifest.entries[index].device = now.device
            manifest.entries[index].inode = now.inode
            record?.items[index].mtimeNs = now.mtimeNs
            record?.items[index].device = now.device
            record?.items[index].inode = now.inode
        }
        firstAt = firstChanged ? 0 : at
        run(machine.handle(.changesChecked(changes)))
    }

    private func saveRecord() {
        record?.bytes = counters.withLock { $0.sent }
        guard let record, let outgoing else { return }
        outgoing.write(record)
    }

    // MARK: roads and lines (§15)

    /// The roads this computer was found on, best first (called by the app; any thread). A better road than the lines run on opens a line there (§15.3).
    public func setRoads(_ new: [SuperDropRoadEndpoint]) {
        queue.async { [self] in
            roads = new.enumerated().sorted { ($0.element.kind, $0.offset) < ($1.element.kind, $1.offset) }.map(\.element)
            evaluateRoads()
        }
    }

    /// A road went away (a cable was pulled): its lines are closed so that their files go to the others at once (§15.5), without waiting for the silence to be noticed.
    public func roadGone(_ kind: SuperDropRoadKind) {
        queue.async { [self] in
            roads.removeAll { $0.kind == kind }
            let others = lanes.contains { $0.road != kind && $0.isAlive }
            guard others else { return }
            for lane in lanes where lane.road == kind {
                if lane === primaryLane { line.cut() } else { lane.queue.async { lane.line.cut() } }
            }
        }
    }

    private var canTakeLines: Bool { flags.withLock { $0.sending && !$0.ended } && peerLines > 1 && machine.lineToken != nil && !ended }

    private func bestRoadToUse() -> SuperDropRoadEndpoint {
        roads.first ?? SuperDropRoadEndpoint(kind: primaryLane.road ?? .other, interface: nil, endpoint: primaryEndpoint)
    }

    /// A better road than the one in use: open a line on it (§15.3). A line count rule never needs this: it adds on the best road known.
    private func evaluateRoads() {
        guard canTakeLines, let best = roads.first else { return }
        let inUse = lanes.filter { !$0.isRetiring }.compactMap(\.road)
        guard let worst = inUse.max(), best.kind < worst else { return }
        guard !connecting.contains(where: { $0.road == best.kind }) else { return }
        guard lanes.count + connecting.count < min(maxLines, peerLines) else {
            // all the lines are taken, on worse roads: the last of them stands down after its file and its place goes to the better road (§15.3)
            if let victim = lanes.last(where: { $0 !== primaryLane && !$0.isRetiring && ($0.road ?? .other) > best.kind }) { retire(victim) }
            return
        }
        openLane(on: best)
    }

    private func governorTick() {
        guard canTakeLines else { return }
        let now = Double(DispatchTime.now().uptimeNanoseconds) / 1e9
        let (sent, _) = counters.withLock { ($0.sent, $0.finished) }
        let active = lanes.filter { !$0.isRetiring }.count
        let decision = governor.tick(now: now, lines: active + connecting.count, bytes: sent, unstartedFiles: workList?.unstarted ?? 0, remainingBytes: max(0, totalBytes - sent))
        switch decision {
        case .hold: break
        case .add:
            guard lanes.count + connecting.count < min(maxLines, peerLines) else { return }
            openLane(on: bestRoadToUse())
        case .dropLast:
            if let last = lanes.last(where: { $0 !== primaryLane && !$0.isRetiring }) { retire(last) }
        }
    }

    /// Open one more line (§15.3): connect, say hello, `join` with the token, wait for `joined`; anything wrong and it is dropped without a word.
    private func openLane(on road: SuperDropRoadEndpoint) {
        guard canTakeLines, let token = machine.lineToken else { return }
        let refusal = SuperDropRefusal()
        let parameters = tls.parameters(expecting: expectedPeer, onRefused: { refusal.set($0) })
        if let interface = road.interface { parameters.requiredInterface = interface }
        let laneQueue = DispatchQueue(label: "app.superexplorer.superdrop.send.line")
        let line = SuperDropLine(connection: NWConnection(to: road.endpoint, using: parameters), queue: laneQueue)
        let lane = SuperDropSenderLane(index: nextLaneIndex, line: line, queue: laneQueue, road: road.kind)
        nextLaneIndex += 1
        linesOpened += 1
        connecting.append(lane)
        let id = offer.id
        let name = helloName
        let os = helloOS
        let wanted = wantsLines
        line.onReady = { _ in
            line.send(.control(SuperDropMessages.encode(.hello(versions: SuperDropVersions.supported, name: name, os: os), resume: true, lines: wanted)))
        }
        line.onFrame = { [weak self, weak lane] frame in
            guard let self, let lane else { return }
            laneFrame(lane, frame, token: token)
        }
        line.onBadFrame = { [weak self, weak lane] in
            guard let self, let lane else { return }
            queue.async { [self] in laneEnded(lane) }
        }
        line.onEnd = { [weak self, weak lane] _ in
            guard let self, let lane else { return }
            queue.async { [self] in laneEnded(lane) }
        }
        laneQueue.asyncAfter(deadline: .now() + laneConnectSeconds) { [weak lane] in
            guard let lane, !lane.state.withLock({ $0.joined }) else { return }
            lane.line.close()  // a road that does not connect in time is left alone (§15.1)
        }
        _ = id
        laneQueue.async { line.start() }
    }

    /// A frame on an extra line, on that line's queue.
    private func laneFrame(_ lane: SuperDropSenderLane, _ frame: SuperDropFrame, token: String) {
        guard case .control(let json) = frame, case .success(let message) = SuperDropMessages.decode(json) else {
            lane.line.close()
            return
        }
        if case .ping = message { return }
        let joined = lane.state.withLock { $0.joined }
        if !joined {
            switch message {
            case .hello:
                lane.line.send(.control(SuperDropMessages.encode(.join(id: offer.id, tok: token))))
            case .joined(let id) where id == offer.id:
                lane.state.withLock { $0.joined = true }
                lane.line.startKeepAlive(pingSeconds: pingSeconds, deadSeconds: deadSeconds)
                queue.async { [self] in laneJoined(lane) }
            default:
                lane.line.close()  // `error unknown`, or anything else: no line on this road
            }
            return
        }
        // the conversation goes on over any line: `saved`, `cancel`, `error` are the machine's
        queue.async { [self] in received(frame) }
    }

    private func laneJoined(_ lane: SuperDropSenderLane) {
        connecting.removeAll { $0 === lane }
        guard canTakeLines, lane.isAlive else {
            lane.queue.async { lane.line.close() }
            return
        }
        lane.state.withLock { $0.idle = false }
        lanes.append(lane)
        let now = Double(DispatchTime.now().uptimeNanoseconds) / 1e9
        governor.lineAdded(now: now, bytes: counters.withLock { $0.sent })
        // a line on a better road than the others: the others finish the file they have and stand down (§15.3)
        if let kind = lane.road {
            for other in lanes where other !== lane && (other.road ?? .other) > kind { retire(other, closing: other !== primaryLane) }
        }
        reportLines()
        lane.queue.async { [self] in pump(lane) }
    }

    /// A line stands down after its file (§15.3, §15.4). The first line stays open as the conversation's own when nothing else carries it.
    private func retire(_ lane: SuperDropSenderLane, closing: Bool = true) {
        lane.state.withLock { $0.retiring = true }
        reportLines()
        lane.queue.async { [self] in pump(lane) }
        _ = closing
    }

    /// A line that was open ended (on `queue`): the files it was given go back to the work list unless the end was an ordered one (§15.5).
    private func laneEnded(_ lane: SuperDropSenderLane) {
        let wasAlive = lane.state.withLock { s -> Bool in
            let was = s.alive
            s.alive = false
            return was
        }
        connecting.removeAll { $0 === lane }
        guard wasAlive else { return }
        let stood = lanes.contains { $0 === lane }
        lanes.removeAll { $0 === lane }
        lane.queue.async { lane.releaseFile() }
        guard stood, !ended else { return }
        let ordered = lane.state.withLock { $0.retiring && $0.idle }
        if !ordered { giveBack(lane) }
        if lane === primaryLane { primaryAlive = false }
        if lane === controlLane, let next = lanes.first(where: { $0.isAlive }) { controlLane = next }
        if lanes.allSatisfy({ !$0.isAlive }) || lanes.isEmpty {
            if connecting.isEmpty || !primaryAlive {
                run(machine.handle(refusal.isWrongComputer && lane === primaryLane ? .wrongComputer : .connectionClosed))
            }
            return
        }
        // lines that stood down for the one that just ended carry on: the transfer never waits for a line that is gone (§15.5)
        if !lanes.contains(where: { $0.isAlive && !$0.state.withLock { $0.retiring } }) {
            for other in lanes where other.isAlive { other.state.withLock { $0.retiring = false } }
        }
        reportLines()
        wakeIdle()
        evaluateRoads()  // a place may have come free for a better road (§15.6)
    }

    /// The first line ended (on `queue`): with other lines alive the transfer goes on over them (§15.5); with none it is a transfer whose line broke (§13).
    private func primaryEnded() {
        laneEnded(primaryLane)
    }

    private func giveBack(_ lane: SuperDropSenderLane) {
        guard let workList else { return }
        let files = lane.state.withLock { s -> [Int] in
            let all = s.submitted.map(\.index)
            s.submitted = []
            return all
        }
        for index in files { workList.giveBack(index) }
    }

    /// A free line looks at the work list again (a file came back, or a line was added).
    private func wakeIdle() {
        for lane in lanes where lane.isIdle && lane.isAlive {
            lane.state.withLock { $0.idle = false }
            lane.queue.async { [self] in pump(lane) }
        }
    }

    private func reportLines() {
        let live = lanes.filter { $0.isAlive }
        let best = live.compactMap(\.road).min()
        let now = (live.count, best)
        peakLines = max(peakLines, live.count)
        if let last = lastLinesReport, last.0 == now.0, last.1 == now.1 { return }
        lastLinesReport = now
        onLines?(now.0, now.1)
    }

    // MARK: sending (on the lane's own queue, §15.6, §15.7)

    private func fail(_ lane: SuperDropSenderLane) {
        if lane.queue === queue {
            run(machine.handle(.diskFailed))
        } else {
            queue.async { [self] in run(machine.handle(.diskFailed)) }
        }
    }

    private func noteBytes() {
        let need = counters.withLock { state -> Bool in
            if state.reportPending { return false }
            state.reportPending = true
            return true
        }
        guard need else { return }
        queue.async { [self] in
            let value = counters.withLock { state -> Int64 in
                state.reportPending = false
                return state.sent
            }
            onBytes?(value)
        }
    }

    /// Bytes the network took on `lane`: counted, shown, and the transfer's quiet timer starts again.
    private func account(_ lane: SuperDropSenderLane, bytes: Int, files: Int = 0) {
        counters.withLock { $0.sent += Int64(bytes) }
        lane.completedBytes += Int64(bytes)
        let window = completedWindow
        lane.state.withLock { state in
            while let first = state.submitted.first, first.mark != Int64.max, first.mark + window <= lane.completedBytes { state.submitted.removeFirst() }
        }
        activity.withLock { $0 = .now() }
        noteBytes()
        queue.async { [self] in scheduleIdleCheck() }
    }

    /// What a lost line may have had in the network and nowhere else (§15.5): files this far behind its newest bytes are given back to the work list.
    private var completedWindow: Int64 { 16 << 20 }

    private func pump(_ lane: SuperDropSenderLane) {
        while true {
            guard flags.withLock({ $0.sending && !$0.ended }), lane.isAlive else { return }
            if lane.outstanding >= outstandingLimit || lane.throttling { return }  // a completion calls `pump` again
            if lane.file == nil {
                if lane.isRetiring {
                    flush(lane)
                    return standDown(lane)
                }
                guard let work = workList, let index = work.take() else {
                    flush(lane)
                    return becomeIdle(lane)
                }
                lane.state.withLock { $0.idle = false }
                guard begin(lane, index) else { return }
                continue
            }
            guard step(lane) else { return }
        }
    }

    /// The next file of the list on this line. Small files are read whole, hashed and batched (§15.7); the rest goes in pieces.
    private func begin(_ lane: SuperDropSenderLane, _ index: Int) -> Bool {
        let entry = manifest.entries[index]
        let counted = counters.withLock { state -> Int in
            state.begun += 1
            return state.begun
        }
        if lane.queue === queue { onFile?(entry.path, counted) } else { queue.async { [self] in onFile?(entry.path, counted) } }
        var at: Int64 = 0
        let isFirst = firstTaken.withLock { taken -> Bool in
            let was = !taken
            taken = true
            return was
        }
        if resuming, isFirst, firstAt > 0, entry.size >= firstAt {
            at = firstAt
            firstAt = 0
        }
        let big = entry.mac?.big ?? []
        let path = manifest.sourcePath(ofEntry: index)
        lane.state.withLock { $0.submitted.append((index, Int64.max)) }
        if at == 0, big.isEmpty, entry.size <= Int64(Self.smallFileLimit), throttle(of: lane) == 0 {
            return beginSmall(lane, index: index, entry: entry, path: path)
        }
        guard let opened = FileHandle(forReadingAtPath: path) else {
            fail(lane)
            return false
        }
        flush(lane)  // the small files batched before this one go out first: on one line the files arrive in the list's order
        var open = SuperDropSenderLane.OpenFile(index: index, entry: entry, handle: opened)
        if at > 0 {
            // the first file after a resume goes on where the receiver has it: its own SHA-256 rebuilds from our file (§13.5)
            do {
                var remaining = at
                while remaining > 0 {
                    guard let piece = try opened.read(upToCount: Int(min(remaining, 1 << 20))), !piece.isEmpty else {
                        fail(lane)
                        return false
                    }
                    open.hasher.update(data: piece)
                    lane.line.busy()
                    remaining -= Int64(piece.count)
                }
            } catch {
                fail(lane)
                return false
            }
            open.sent = at
        }
        lane.file = open
        lane.line.send(.control(SuperDropMessages.encode(.file(id: offer.id, index: index, at: at))))
        return true
    }

    private func digest(of hasher: SHA256) -> String {
        var text = SuperDropHex.encode(Array(hasher.finalize()))
        if lieAboutDigest { text = String(text.first == "0" ? "1" : "0") + text.dropFirst() }
        return text
    }

    private func beginSmall(_ lane: SuperDropSenderLane, index: Int, entry: SuperDropManifest.Entry, path: String) -> Bool {
        let size = Int(entry.size)
        let buffer = lane.ensureScratch(Self.smallFileLimit + 1)
        let descriptor = open(path, O_RDONLY)
        guard descriptor >= 0 else {
            fail(lane)
            return false
        }
        var total = 0
        var hasher = SHA256()
        while total <= size {
            let got = read(descriptor, buffer + total, size + 1 - total)
            if got < 0 && errno == EINTR { continue }
            if got <= 0 { break }
            total += got
        }
        close(descriptor)
        guard total == size else {  // gone, shorter, or grown since the walk
            fail(lane)
            return false
        }
        if size > 0 { hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: size)) }
        if lane.batch.isEmpty { lane.batch.reserveCapacity(batchLimit + Self.smallFileLimit) }
        lane.batch.append(SuperDropFrame.control(SuperDropMessages.encode(.file(id: offer.id, index: index, at: 0))).encoded())
        if size > 0 {
            SuperDropFrame.appendDataHeader(to: &lane.batch, offset: 0, count: size)
            lane.batch.append(contentsOf: UnsafeRawBufferPointer(start: buffer, count: size))
        }
        lane.batch.append(SuperDropFrame.control(SuperDropMessages.encode(.fileEnd(id: offer.id, index: index, sha256: digest(of: hasher)))).encoded())
        lane.batchBytes += size
        lane.batchFiles += 1
        lane.queuedBytes += Int64(size)
        let mark = lane.queuedBytes
        lane.state.withLock { state in
            if let last = state.submitted.indices.last { state.submitted[last].mark = mark }
        }
        counters.withLock { $0.finished += 1 }
        if lane.batch.count >= batchLimit || lane.batchFiles >= batchFilesLimit { flush(lane) }
        return true
    }

    /// Everything batched goes out in one send.
    private func flush(_ lane: SuperDropSenderLane) {
        guard !lane.batch.isEmpty else { return }
        let data = lane.batch
        let bytes = lane.batchBytes
        let files = lane.batchFiles
        lane.batch = Data()
        lane.batchBytes = 0
        lane.batchFiles = 0
        lane.outstanding += data.count
        lane.line.send(raw: data) { [self] ok in
            lane.queue.async { [self] in
                lane.outstanding -= data.count
                guard ok else { return }  // the line is down: its end reports it
                account(lane, bytes: bytes, files: files)
                pump(lane)
            }
        }
    }

    /// One piece, one big-attribute piece or the end of the file on the line. Returns false when the pump must wait.
    private func step(_ lane: SuperDropSenderLane) -> Bool {
        guard var open = lane.file else { return true }
        let entry = open.entry
        switch open.stage {
        case .body:
            guard let handle = open.handle else { return true }
            let chunk: Data
            do { chunk = try handle.read(upToCount: pieceBytes) ?? Data() } catch {
                fail(lane)
                return false
            }
            if chunk.isEmpty {
                guard open.sent == entry.size else {  // it may have been changed since the walk
                    fail(lane)
                    return false
                }
                try? handle.close()
                open.handle = nil
                open.stage = .big
                lane.file = open
                return true
            }
            guard open.sent + Int64(chunk.count) <= entry.size else {  // it grew since the walk
                fail(lane)
                return false
            }
            open.hasher.update(data: chunk)
            let offset = UInt64(open.sent)
            open.sent += Int64(chunk.count)
            lane.file = open
            sendPiece(lane, offset: offset, chunk: chunk)
            return !lane.throttling
        case .big:
            let bigs = entry.mac?.big ?? []
            if open.bigData == nil {
                guard open.bigIndex < bigs.count else {
                    open.stage = .end
                    lane.file = open
                    return true
                }
                let item = bigs[open.bigIndex]
                let held = entry.bigValues?[item.name]
                guard let data = held ?? SuperDropMacReader.readBig(path: manifest.sourcePath(ofEntry: open.index), name: item.name, expected: item.size), Int64(data.count) == item.size else {
                    fail(lane)  // gone, or another size than the walk saw
                    return false
                }
                open.bigData = data
                open.bigPosition = 0
            }
            guard let data = open.bigData else { return true }
            if open.bigPosition >= data.count {
                open.bigData = nil
                open.bigIndex += 1
                lane.file = open
                return true
            }
            let chunk = Data(data[open.bigPosition..<min(data.count, open.bigPosition + pieceBytes)])
            open.hasher.update(data: chunk)
            let offset = UInt64(open.sent)
            open.sent += Int64(chunk.count)
            open.bigPosition += chunk.count
            lane.file = open
            sendPiece(lane, offset: offset, chunk: chunk)
            return !lane.throttling
        case .end:
            let text = digest(of: open.hasher)
            lane.file = nil
            lane.line.send(.control(SuperDropMessages.encode(.fileEnd(id: offer.id, index: open.index, sha256: text))))
            let mark = lane.queuedBytes
            lane.state.withLock { state in
                if let at = state.submitted.lastIndex(where: { $0.index == open.index }) { state.submitted[at].mark = mark }
            }
            counters.withLock { $0.finished += 1 }
            return true
        }
    }

    private func sendPiece(_ lane: SuperDropSenderLane, offset: UInt64, chunk: Data) {
        lane.outstanding += chunk.count
        lane.queuedBytes += Int64(chunk.count)
        let pause = throttle(of: lane)
        if pause > 0 { lane.throttling = true }
        lane.line.send(.data(offset: offset, bytes: chunk)) { [self] ok in
            lane.queue.async { [self] in
                lane.outstanding -= chunk.count
                guard ok else { return }
                account(lane, bytes: chunk.count)
                if pause > 0 {
                    lane.queue.asyncAfter(deadline: .now() + .milliseconds(pause)) { [self] in
                        lane.throttling = false
                        pump(lane)
                    }
                } else {
                    pump(lane)
                }
            }
        }
    }

    /// No file for this line now: once every send of it is taken, the transfer may be complete (§15.6).
    private func becomeIdle(_ lane: SuperDropSenderLane) {
        guard lane.outstanding == 0, lane.file == nil, lane.batch.isEmpty else { return }
        lane.state.withLock { $0.idle = true }
        queue.async { [self] in checkAllSent() }
    }

    /// A line told to stand down has sent what it was given: it ends in order, which is no loss (§15.3).
    private func standDown(_ lane: SuperDropSenderLane) {
        guard lane.outstanding == 0, lane.file == nil, lane.batch.isEmpty else { return }
        lane.state.withLock { $0.idle = true }
        if lane !== primaryLane { lane.line.finish() }
        queue.async { [self] in checkAllSent() }
    }

    /// Every file is given out and every line has sent what it was given: `done` (§9.3).
    private func checkAllSent() {
        guard flags.withLock({ $0.sending && !$0.ended }), !doneSent, let work = workList, work.isEmpty, machine.phase == .sending else { return }
        guard lanes.allSatisfy({ !$0.isAlive || $0.isIdle }), lanes.contains(where: { $0.isAlive }) else { return }
        doneSent = true
        armIdleTimer()  // now the wait is for `saved`
        run(machine.handle(.allSent))
    }

    /// An accepted transfer must keep moving (rule book §9.3 rule 8): each piece the network takes, and the `done`, start the wait again.
    private func armIdleTimer() {
        activity.withLock { $0 = .now() }
        scheduleIdleCheck()
    }

    private func scheduleIdleCheck() {
        guard !idleCheckScheduled, !ended else { return }
        idleCheckScheduled = true
        scheduleIdle(after: idleSeconds)
    }

    private func scheduleIdle(after delay: Double) {
        idleTimer = after(delay) { [weak self] in
            guard let self else { return }
            let last = activity.withLock { $0 }
            let quiet = Double(DispatchTime.now().uptimeNanoseconds &- last.uptimeNanoseconds) / 1e9
            if quiet >= idleSeconds {
                idleCheckScheduled = false
                run(.idleTimeout)
            } else {
                scheduleIdle(after: max(0.05, idleSeconds - quiet))
            }
        }
    }

    private var idleTimer: DispatchWorkItem?

    /// The transfer is over but the line stays until the pairing under way has its result (§14.5: files and trust are independent).
    private var lingering = false

    private func endLinger() {
        guard lingering else { return }
        lingering = false
        pairing = nil
        onPairCode = nil
        onPairResult = nil
        line.finish()
    }

    private func finish(_ outcome: SuperDropOutcome) {
        guard !ended else { return }
        ended = true
        flags.withLock { $0.ended = true }
        helloTimer?.cancel()
        answerTimer?.cancel()
        idleTimer?.cancel()
        governorTimer?.cancel()
        governorTimer = nil
        let linger = pairing?.isRunning == true && SuperDropReceiverSession.lingers(after: outcome)
        if !linger { pairing?.cancel() }
        for lane in lanes + connecting where lane !== primaryLane {
            lane.queue.async {
                lane.releaseFile()
                if outcome == .done { lane.line.finish() } else { lane.line.close() }
            }
        }
        primaryLane.releaseFile()
        if outcome == .done { names = machine.peerNames }
        if outcome == .paused { saveRecord() }
        if linger { lingering = true } else { line.finish() }
        onEnd?(outcome)
        onPhase = nil
        onBytes = nil
        onFile = nil
        onEnd = nil
        onLines = nil
        if !linger {
            onPairCode = nil
            onPairResult = nil
        }
    }

    /// Bytes handed over so far (for a test).
    public var bytesSent: Int64 { counters.withLock { $0.sent } }

    private func after(_ seconds: Double, _ work: @escaping @Sendable () -> Void) -> DispatchWorkItem {
        let item = DispatchWorkItem(block: work)
        queue.asyncAfter(deadline: .now() + seconds, execute: item)
        return item
    }
}
