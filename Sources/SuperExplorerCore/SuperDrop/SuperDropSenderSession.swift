import CryptoKit
import Foundation
import Network
import UniformTypeIdentifiers

/// The sending end of one connection (rule book §9): connects, proves nothing but checks the other end's ID, offers the files and folders
/// (the offer, then the list) and — only after Accept — sends the files in list order, each in pieces, hashed as they are read. **Everything runs on `queue`**; `cancel()` may be called from any thread.
public final class SuperDropSenderSession: @unchecked Sendable {  // confined to `queue`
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
    private var fileEntries: [Int]
    private var nextFile = 0
    private var machine: SuperDropSendMachine
    private let pieceBytes: Int
    private let throttleMilliseconds: Int
    private let helloSeconds: Double
    private let answerSeconds: Double
    private let idleSeconds: Double
    private var handle: FileHandle?
    private var hasher = SHA256()
    /// Tests only (`@testable`): say a wrong SHA-256 in every `fileend`, as a sender with a damaged disk or a hostile one would.
    var lieAboutDigest = false
    /// Bytes of the current file handed to the network.
    private var fileSent: Int64 = 0
    /// The big attributes (NB5b) that follow the current file's own bytes in the same stream: which one, its bytes and where in them.
    private var bigIndex = 0
    private var bigData: Data?
    private var bigPosition = 0
    /// Bytes of all files handed to the network.
    private var sent: Int64 = 0
    private var helloTimer: DispatchWorkItem?
    private var answerTimer: DispatchWorkItem?
    private var idleTimer: DispatchWorkItem?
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
    private var firstAt: Int64 = 0
    private var firstIndex = -1
    /// What the sender keeps to continue after this app was quit, and where (nil: nothing is written down).
    public private(set) var record: SuperDropOutgoingRecord?
    private let outgoing: SuperDropOutgoingFiles?
    /// Seconds between pings and of silence that ends a line (§13.2); tests shorten them.
    public var pingSeconds = SuperDropResume.pingSeconds
    public var deadSeconds = SuperDropResume.deadSeconds

    public var onPhase: (@Sendable (Phase) -> Void)?
    /// Bytes handed to the network and taken by it so far (all files).
    public var onBytes: (@Sendable (Int64) -> Void)?
    /// The file now going out (its path in the list) and how many files are finished.
    public var onFile: (@Sendable (String, Int) -> Void)?
    public var onEnd: (@Sendable (SuperDropOutcome) -> Void)?
    // NB7: pairing (rule book §14)
    /// This computer's own ID; set it to speak the pairing section (the hello then says `pair:1`).
    public var me: SuperDropID?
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

    /// - Parameters:
    ///   - peer: the ID the person chose on the map; the handshake fails when the other end shows another.
    ///   - answerSeconds: how long to wait for an answer (a little longer than the receiver's 2 minutes, which closes the line first).
    ///   - pieceBytes: size of a data frame (8 MiB at most, §9.1).
    ///   - throttleMilliseconds: a pause after every piece (tests only).
    public init(
        manifest: SuperDropManifest, offer: SuperDropOffer, peer: SuperDropID, endpoint: NWEndpoint, tls: SuperDropTLS, helloName: String, os: String,
        answerSeconds: Double = Double(SuperDropReceiving.answerSeconds) + 10, helloSeconds: Double = Double(SuperDropReceiving.helloSeconds),
        pieceBytes: Int = SuperDropFrame.maxPieceBytes, throttleMilliseconds: Int = 0, idleSeconds: Double = Double(SuperDropReceiving.idleSeconds),
        resuming record: SuperDropOutgoingRecord? = nil, outgoing: SuperDropOutgoingFiles? = nil, speaksResume: Bool = true, peerName: String = ""
    ) {
        queue = DispatchQueue(label: "app.superexplorer.superdrop.send")
        let refusal = SuperDropRefusal()
        self.refusal = refusal
        let connection = NWConnection(to: endpoint, using: tls.parameters(expecting: peer, onRefused: { refusal.set($0) }))
        line = SuperDropLine(connection: connection, queue: queue)
        self.manifest = manifest
        self.offer = offer
        listParts = manifest.parts(id: offer.id)
        fileEntries = manifest.entries.indices.filter { !manifest.entries[$0].isFolder && manifest.entries[$0].link == nil }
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
    }

    public func start() {
        queue.async { [self] in
            line.onReady = { [self] _ in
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
                // a handshake the check refused is the person's mistake to hear about ("not the computer you picked"), not "lost"
                run(machine.handle(refusal.isWrongComputer ? .wrongComputer : .connectionClosed))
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
    /// Put the transfer away: the line is closed and the transfer waits (quit, §13.9). The end reaches `onEnd` as `.paused` when the other computer speaks §13.
    public func pause() { queue.async { [self] in line.close() } }
    /// Break the line as a cable pulled out would (tests only: the e2e seam `superdrop.test.cut-line`).
    public func cutLine() { queue.async { [self] in line.cut() } }
    /// The record as it is now (after the session ended).
    public func currentRecord() -> SuperDropOutgoingRecord? { queue.sync { record } }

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
            if case .hello = message {
                machine.peerResumes = speaksResume && SuperDropMessages.helloAdvertisesResume(json)
                speaksPairing = me != nil && SuperDropMessages.helloAdvertisesPairing(json)
            }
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

    private func run(_ actions: [SuperDropAction]) {
        for action in actions {
            switch action {
            case .send(let message):
                if !ended { line.send(.control(SuperDropMessages.encode(message, resume: speaksResume, pair: me != nil))) }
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
                for part in listParts { line.send(.control(SuperDropMessages.encode(part))) }
                listParts = []
            case .beginSending:
                answerTimer?.cancel()
                helloTimer?.cancel()
                beginSending()
            case .checkChanges(let next, let at):
                checkChanges(next: next, at: at)
            case .ask, .beginWriting, .openFile, .removeFile, .checkFile, .verify:
                break
            case .finish(let outcome):
                finish(outcome)
            }
        }
    }

    /// The receiver said yes (or, after a resume, `go`): the files go out. A first time the transfer is written down (§13.9).
    private func beginSending() {
        if resuming {
            for skip in machine.skipped { skippedSet.insert(skip.index) }
            record?.skipped = skippedSet.sorted()
            let from = max(0, machine.next)
            firstIndex = from
            fileEntries = manifest.entries.indices.filter { $0 >= from && !manifest.entries[$0].isFolder && manifest.entries[$0].link == nil && !skippedSet.contains($0) }
            // what the receiver holds counts as sent: the files before `next` and the first file's `at`
            sent = SuperDropResume.bytesAfterHave(
                sizes: manifest.entries.indices.map { index in
                    let entry = manifest.entries[index]
                    return entry.isFolder || entry.link != nil || skippedSet.contains(index) ? 0 : entry.size + (entry.mac?.bigBytes ?? 0)
                }, next: from, at: firstAt)
            nextFile = 0
            record?.unanswered = nil
            saveRecord()
        } else if record?.unanswered == true {
            record?.unanswered = nil  // the receiver said yes
            saveRecord()
        }
        onPhase?(.sending)
        onBytes?(sent)
        armIdleTimer()
        sendNextFile()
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
        record?.bytes = sent
        guard let record, let outgoing else { return }
        outgoing.write(record)
    }

    /// Begin the next file of the list: `file`, its pieces, `fileend` — no answer is awaited in between (§9.3 rule 10).
    private func sendNextFile() {
        guard !ended, machine.phase == .sending else { return }
        if nextFile >= fileEntries.count {
            armIdleTimer()  // now the wait is for `saved`
            return run(machine.handle(.allSent))
        }
        let index = fileEntries[nextFile]
        let entry = manifest.entries[index]
        guard let opened = FileHandle(forReadingAtPath: manifest.sourcePath(ofEntry: index)) else { return run(machine.handle(.diskFailed)) }
        handle = opened
        hasher = SHA256()
        fileSent = 0
        bigIndex = 0
        bigData = nil
        bigPosition = 0
        var at: Int64 = 0
        if resuming, index == firstIndex || nextFile == 0, firstAt > 0, entry.size >= firstAt {
            // the first file after a resume goes on where the receiver has it: its own SHA-256 rebuilds from our file (§13.5)
            at = firstAt
            firstAt = 0
            do {
                var remaining = at
                while remaining > 0 {
                    guard let piece = try opened.read(upToCount: Int(min(remaining, 1 << 20))), !piece.isEmpty else { return run(machine.handle(.diskFailed)) }
                    hasher.update(data: piece)
                    line.busy()  // a big partial file takes a while: the other side must hear the line is alive
                    remaining -= Int64(piece.count)
                }
            } catch { return run(machine.handle(.diskFailed)) }
            fileSent = at
        }
        onFile?(entry.path, nextFile)
        line.send(.control(SuperDropMessages.encode(.file(id: offer.id, index: index, at: at))))
        sendNextPiece(entry: entry, index: index)
    }

    private func sendNextPiece(entry: SuperDropManifest.Entry, index: Int) {
        guard !ended, machine.phase == .sending, let handle else { return }
        let chunk: Data
        do { chunk = try handle.read(upToCount: pieceBytes) ?? Data() } catch { return run(machine.handle(.diskFailed)) }
        if chunk.isEmpty {
            // the file is out: it must be as long as the list said (it may have been changed since the walk)
            guard fileSent == entry.size else { return run(machine.handle(.diskFailed)) }
            try? handle.close()
            self.handle = nil
            return sendNextBigPiece(entry: entry, index: index)
        }
        guard fileSent + Int64(chunk.count) <= entry.size else { return run(machine.handle(.diskFailed)) }  // it grew since the walk
        hasher.update(data: chunk)
        let offset = UInt64(fileSent)
        line.send(.data(offset: offset, bytes: chunk)) { [self] ok in
            queue.async { [self] in
                guard ok else { return }  // the line is down: its end reports it
                fileSent += Int64(chunk.count)
                sent += Int64(chunk.count)
                armIdleTimer()
                onBytes?(sent)
                if throttleMilliseconds > 0 {
                    queue.asyncAfter(deadline: .now() + .milliseconds(throttleMilliseconds)) { [self] in sendNextPiece(entry: entry, index: index) }
                } else {
                    sendNextPiece(entry: entry, index: index)
                }
            }
        }
    }

    /// The bytes of the file's big attributes (resource fork, custom icon…), one after the other, as more of the same stream (rule book §12.5); then `fileend`.
    private func sendNextBigPiece(entry: SuperDropManifest.Entry, index: Int) {
        guard !ended, machine.phase == .sending else { return }
        let bigs = entry.mac?.big ?? []
        if bigData == nil {
            guard bigIndex < bigs.count else { return endFile(index: index) }
            let item = bigs[bigIndex]
            let held = entry.bigValues?[item.name]
            guard let data = held ?? SuperDropMacReader.readBig(path: manifest.sourcePath(ofEntry: index), name: item.name, expected: item.size), Int64(data.count) == item.size else {
                return run(machine.handle(.diskFailed))  // gone, or another size than the walk saw
            }
            bigData = data
            bigPosition = 0
        }
        guard let data = bigData else { return }
        if bigPosition >= data.count {
            bigData = nil
            bigIndex += 1
            return sendNextBigPiece(entry: entry, index: index)
        }
        let chunk = Data(data[bigPosition..<min(data.count, bigPosition + pieceBytes)])
        hasher.update(data: chunk)
        let offset = UInt64(fileSent)
        line.send(.data(offset: offset, bytes: chunk)) { [self] ok in
            queue.async { [self] in
                guard ok else { return }
                fileSent += Int64(chunk.count)
                sent += Int64(chunk.count)
                bigPosition += chunk.count
                armIdleTimer()
                onBytes?(sent)
                if throttleMilliseconds > 0 {
                    queue.asyncAfter(deadline: .now() + .milliseconds(throttleMilliseconds)) { [self] in sendNextBigPiece(entry: entry, index: index) }
                } else {
                    sendNextBigPiece(entry: entry, index: index)
                }
            }
        }
    }

    private func endFile(index: Int) {
        var digest = SuperDropHex.encode(Array(hasher.finalize()))
        if lieAboutDigest { digest = String(digest.first == "0" ? "1" : "0") + digest.dropFirst() }
        nextFile += 1
        line.send(.control(SuperDropMessages.encode(.fileEnd(id: offer.id, index: index, sha256: digest)))) { [self] ok in
            queue.async { [self] in
                guard ok else { return }
                sendNextFile()
            }
        }
    }

    /// An accepted transfer must keep moving (rule book §9.3 rule 8): each piece the network takes, and the `done`, start the wait again.
    private func armIdleTimer() {
        idleTimer?.cancel()
        idleTimer = after(idleSeconds) { [weak self] in self?.run(.idleTimeout) }
    }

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
        helloTimer?.cancel()
        answerTimer?.cancel()
        idleTimer?.cancel()
        let linger = pairing?.isRunning == true && SuperDropReceiverSession.lingers(after: outcome)
        if !linger { pairing?.cancel() }
        try? handle?.close()
        handle = nil
        if outcome == .done { names = machine.peerNames }
        if outcome == .paused { saveRecord() }
        if linger { lingering = true } else { line.finish() }
        onEnd?(outcome)
        onPhase = nil
        onBytes = nil
        onFile = nil
        onEnd = nil
        if !linger {
            onPairCode = nil
            onPairResult = nil
        }
    }

    /// Bytes handed over so far (for a test; read on the queue).
    public var bytesSent: Int64 { queue.sync { sent } }

    private func after(_ seconds: Double, _ work: @escaping @Sendable () -> Void) -> DispatchWorkItem {
        let item = DispatchWorkItem(block: work)
        queue.asyncAfter(deadline: .now() + seconds, execute: item)
        return item
    }
}
