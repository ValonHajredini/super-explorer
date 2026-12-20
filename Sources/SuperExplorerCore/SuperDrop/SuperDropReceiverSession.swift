import CryptoKit
import Foundation

/// The receiving end of one connection (rule book §9, §10): drives `SuperDropReceiveMachine` over a `SuperDropLine`, writes the tree to a
/// hidden working place, checks every file and gives each top-level item its name in the destination folder (all or nothing). **Everything runs on the line's queue**; the person's
/// answers (`accept`, `decline`, `cancel`) are queued onto it from any thread. The app only listens (the hooks) and shows.
public final class SuperDropReceiverSession: @unchecked Sendable {  // confined to `line.queue`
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
    private var machine: SuperDropReceiveMachine
    private var peer: SuperDropID?
    private var peerName = ""
    private var peerOS = SuperDropOS.other("")
    private var holder: SuperDropHolder?
    private var writer: SuperDropTreeWriter?
    private var hasher = SHA256()
    /// The file being received (NB5b): its position in its stream (the file's own bytes, then each big attribute's), and the big attribute being filled.
    private var streamPosition: Int64 = 0
    private var currentEntry: SuperDropList.Entry?
    private var bigIndex = 0
    private var bigBuffer = Data()
    private var bigValues: [String: Data] = [:]
    private var saved: [URL] = []
    private var helloTimer: DispatchWorkItem?
    private var answerTimer: DispatchWorkItem?
    private var idleTimer: DispatchWorkItem?
    private var ended = false
    private var namesTold = false
    // NB6: resume (rule book §13)
    /// The offer and list parts as the sender wrote them (kept to write `list.json` when the person says yes).
    private var offerText: String?
    private var partTexts: [String] = []
    /// Set once the record of this transfer is on disk (a break then pauses it); a transfer without a record ends as before.
    private var recording = false
    private var isRestored = false
    private var superseded = false
    private var speaksResume = false
    private var floorIndex = 0
    private var sizeChanges: [Int: Int64] = [:]
    private var lastRecord = DispatchTime.now()
    private var bytesSinceRecord: Int64 = 0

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
    /// A line that only wants to pair (`pair` with `alone`): may it? `.show` lets it, anything else is answered `error busy` and the line is closed. Never shown to the person.
    public var onPairingRequest: (@Sendable (SuperDropID, String) -> Verdict)?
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
        machine = SuperDropReceiveMachine(helloName: helloName, os: os, freeBytes: nil)
    }

    /// Begin: the line comes up (the sender's certificate is checked there) and the hello is said.
    public func start() {
        // a line that never finishes its handshake or never says hello is let go too
        helloTimer = after(helloSeconds) { [weak self] in self?.run { $0.handle(.helloTimeout) } }
        line.onReady = { [self] peer in ready(peer) }
        line.onFrame = { [self] frame in received(frame) }
        line.onBadFrame = { [self] in run(machine.handle(.malformed)) }
        line.onEnd = { [self] _ in
            if lingering {
                pairing?.cancel()
                endLinger()
                return
            }
            run(machine.handle(.connectionClosed))
        }
        line.start()
    }

    // MARK: what the person does (any thread)

    public func accept() { line.queue.async { [self] in acceptNow() } }
    public func decline() { line.queue.async { [self] in run(machine.handle(.userDeclined)) } }
    public func cancel() { line.queue.async { [self] in run(machine.handle(.userCancelled)) } }
    /// This side's person pressed "They match" (`true`) or "They don't match" (`false`) (§14.5).
    public func pairingPress(_ ok: Bool) { line.queue.async { [self] in pairing?.press(ok) } }
    /// "Not now": end the pairing with nothing stored and nothing said to the other side but the line's end (the transfer, if any, goes on).
    public func cancelPairing() { line.queue.async { [self] in pairing?.cancel() } }
    /// The code the pairing shows, once known.
    public var pairingCode: String? { line.queue.sync { pairing?.code } }
    /// Put the transfer away: the line is closed and the transfer waits for the sender (quit, §13.9). The end reaches `onEnd` as `.paused` once the record is written.
    public func pause() { line.queue.async { [self] in line.close() } }
    /// Break the line as a cable pulled out would (tests only: the e2e seam `superdrop.test.cut-line`).
    public func cutLine() { line.queue.async { [self] in line.cut() } }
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
        // the free space is looked at when the offer comes (the machine is made with it then)
        machine = SuperDropReceiveMachine(
            helloName: helloName, os: os, freeBytes: freeBytes(), maxFileSize: maxFileSize(), rules: rules,
            destinationLength: rules.length(destination.path))
        run(machine.handle(.start))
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
                run(machine.handle(.malformed))
            case .success(let message):
                if case .ping = message { return }  // a ping proves the line lives, not that the transfer moves (§13.2)
                if handlePairing(message, json: json) { return }
                armIfAccepted()
                if case .hello(_, let name, let os) = message {
                    peerName = SuperDropName.clean(name)
                    peerOS = SuperDropOS(token: os)
                    speaksResume = book != nil && SuperDropMessages.helloAdvertisesResume(json)
                    machine.peerResumes = speaksResume
                    speaksPairing = me != nil && SuperDropMessages.helloAdvertisesPairing(json)
                }
                if case .resume(let id) = message, speaksResume, machine.phase == .awaitOffer { return handleResume(id) }
                if case .offer(let offer) = message {
                    self.offer = offer
                    offerText = String(decoding: json, as: UTF8.self)
                }
                if case .list = message, speaksResume { partTexts.append(String(decoding: json, as: UTF8.self)) }
                run(machine.handle(.received(message)))
                if case .hello = message, speaksResume, !ended { line.startKeepAlive(pingSeconds: pingSeconds, deadSeconds: deadSeconds) }
                if case .hello = message, speaksPairing, !ended, let peer, wantsPairing?(peer) == true {
                    line.send(.control(SuperDropMessages.encode(.pairWant)))  // §14.4: this side does not trust the sender yet — it may start
                }
                if case .change(_, let files) = message, isRestored, !ended { noteChanges(files) }
                if !namesTold, !ended, machine.list?.isComplete == true, let report = machine.namesReport {
                    namesTold = true
                    onNames?(report)
                }
            }
        case .data(let offset, let bytes):
            armIfAccepted()
            let actions = machine.handle(.dataReceived(offset: offset, count: bytes.count))
            guard actions.isEmpty else { return run(actions) }  // bytes before the person said yes, out of order, past the end
            do {
                try splitStream(bytes)
                hasher.update(data: bytes)
            } catch {
                return run(machine.handle(.diskFailed))
            }
            onBytes?(machine.bytesReceived)
            noteData(bytes.count)
        }
    }

    /// The pairing messages (§14.3), taken before the machine sees them: it would end the line on a message it does not know. `true` when `message` was one.
    private func handlePairing(_ message: SuperDropMessage, json: Data) -> Bool {
        switch message {
        case .pair(_, let alone):
            guard speaksPairing, let me, let peer, pairing == nil else {
                run(machine.handle(.malformed))  // a computer that did not say `pair:1`, or a second pairing on the line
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
                run(machine.handle(.malformed))  // a pairing message with no pairing under way
                return true
            }
            pairing.received(message)
            return true
        case .pairWant:
            run(machine.handle(.malformed))  // only a receiver says it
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
        if machine.phase == .receiving || machine.isAcceptPending { armIdleTimer() }
    }

    private func acceptNow() {
        guard machine.phase == .asking, !machine.isAcceptPending else { return }
        answerTimer?.cancel()
        run(machine.handle(.userAccepted))
        armIdleTimer()
        onAccepted?()
    }

    /// Feed the machine one event (for the timers, which hold the session weakly).
    private func run(_ event: (inout SuperDropReceiveMachine) -> [SuperDropAction]) { run(event(&machine)) }

    private func run(_ actions: [SuperDropAction]) {
        for action in actions {
            switch action {
            case .send(let message):
                if !ended { line.send(.control(SuperDropMessages.encode(message, resume: book != nil, pair: me != nil))) }
            case .ask(let offer, let hasRoom, let limit):
                helloTimer?.cancel()
                guard let peer else { break }
                let question = Question(offer: offer, peer: peer, peerName: peerName, peerOS: peerOS, hasRoom: hasRoom, tooLargeLimit: limit, peerPairs: speaksPairing)
                let verdict = onQuestion?(question) ?? .show
                pairAsked = true
                if verdict != .show { pairRefused = true }
                switch verdict {
                case .busy, .blocked: run(machine.handle(.busy))
                case .limited(let wait): run(machine.handle(.limited(waitSeconds: wait)))
                case .show:
                    if hasRoom { answerTimer = after(answerSeconds) { [weak self] in self?.run { $0.handle(.answerTimeout) } } }
                    if let waiting = pendingPair, !ended {
                        pendingPair = nil
                        _ = handlePairing(waiting, json: Data())
                    }
                }
            case .beginWriting:
                beginWriting()
            case .openFile(let index, let at):
                openFile(index, at: at)
            case .removeFile(let index):
                if let entry = machine.list?.entries[index] { writer?.removeFile(entry.diskComponents) }
            case .checkChanges:
                break
            case .checkFile(let index, let sha256):
                checkFile(index, sha256: sha256)
            case .beginSending, .sendList:
                break
            case .verify:
                verify()
            case .finish(let outcome):
                finish(outcome)
            }
        }
    }

    /// A transfer that was accepted must keep moving (rule book §9.3 rule 8): every frame starts the wait again.
    private func armIdleTimer() {
        idleTimer?.cancel()
        idleTimer = after(idleSeconds) { [weak self] in self?.run { $0.handle(.idleTimeout) } }
    }

    /// The person said yes and the whole list is good: make the working tree (every folder of the list; the files come as they are sent).
    private func beginWriting() {
        guard let list = machine.list else { return run(machine.handle(.diskFailed)) }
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
            return run(machine.handle(.diskFailed))
        }
        answerTimer?.cancel()
        armIdleTimer()
        startRecord()
    }

    /// The person said yes and the tree is made: write down what a restart needs (`list.json`, `resume.json`, §13.5) and hold the transfer in the book.
    private func startRecord() {
        guard speaksResume, let book, let holder, let offer, let peer, let list = machine.list, let offerText else { return }
        let saved = SuperDropSavedList(
            id: offer.id, peer: peer.string, peerName: peerName, peerOS: peerOS.token, destination: destination.path, offer: offerText, parts: partTexts,
            created: Date().timeIntervalSince1970)
        let progress = SuperDropProgress(id: offer.id, next: 0, at: 0, contact: Date().timeIntervalSince1970)
        guard SuperDropResumeFiles.writeList(saved, in: holder.folder), SuperDropResumeFiles.writeProgress(progress, in: holder.folder) else { return }
        writer?.durable = true
        recording = true
        floorIndex = 0
        lastRecord = .now()
        book.add(SuperDropHeld(holder: holder, saved: saved, progress: progress, peer: peer, offer: offer, list: list, destination: destination))
        _ = book.takeOver(id: offer.id, close: letGoClosure())
        partTexts = []
    }

    /// Replace `resume.json` with where the transfer is on disk now (§13.5): the file being written is `fsync`ed first, so the record never says more than the disk has.
    private func recordProgress(state: String = "paused") {
        guard recording, let holder, let id = offer?.id, let list = machine.list else { return }
        writer?.sync()
        var next = floorIndex
        while next < list.entries.count, !list.entries[next].isFile || machine.skipped.contains(next) { next += 1 }
        var at: Int64 = 0
        if let file = machine.currentFile, file < list.entries.count {
            next = file
            at = min(machine.currentBytes, list.entries[file].size)
        }
        let progress = SuperDropProgress(
            id: id, next: next, at: at, skipped: machine.skipped.sorted(), sizes: sizeChanges.sorted { $0.key < $1.key }.map { [Int64($0.key), $0.value] },
            contact: Date().timeIntervalSince1970, state: state)
        _ = SuperDropResumeFiles.writeProgress(progress, in: holder.folder)
        book?.update(id: id) { $0 = progress }
        book?.setList(id: id, list)
        lastRecord = .now()
        bytesSinceRecord = 0
    }

    private func noteData(_ count: Int) {
        guard recording else { return }
        bytesSinceRecord += Int64(count)
        if bytesSinceRecord >= SuperDropResume.recordBytes
            || Double(DispatchTime.now().uptimeNanoseconds &- lastRecord.uptimeNanoseconds) / 1e9 >= SuperDropResume.recordSeconds
        {
            recordProgress()
        }
    }

    /// The sender's `change` was taken (§13.6): remember the new sizes, and that skipped files stay skipped.
    private func noteChanges(_ files: [SuperDropSizeChange]) {
        for change in files where !machine.skipped.contains(change.index) { sizeChanges[change.index] = change.size }
        recordProgress()
    }

    /// `resume {id}` came on this line as the first message after the hello (§13.4).
    private func handleResume(_ id: String) {
        guard let book, let peer else { return run(machine.handle(.malformed)) }
        helloTimer?.cancel()
        func refuse(_ code: String) {
            line.send(.control(SuperDropMessages.encode(.error(code: code, id: id, index: nil), resume: true)))
            finish(.notOurs)
        }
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
        run(
            machine.restore(
                offer: held.offer, list: held.list, next: reconciled.next, at: reconciled.at, filesDone: reconciled.filesDone,
                bytes: reconciled.bytes, skipped: Set(held.progress.skipped), expected: reconciled.expected))
        armIdleTimer()
        book.update(id: id) { $0.next = reconciled.next; $0.at = reconciled.at; $0.contact = Date().timeIntervalSince1970 }
        recordProgress()
        onResumed?(held, reconciled)
        onBytes?(machine.bytesReceived)
    }

    private func openFile(_ index: Int, at: Int64) {
        guard let entry = machine.list?.entries[index] else { return run(machine.handle(.diskFailed)) }
        hasher = SHA256()
        do {
            if isRestored || at > 0 {
                try writer?.resumeFile(entry.diskComponents, keeping: at)
                // the SHA-256 is one hash over the whole file: what is already held is read back into it (§13.5)
                if at > 0 { try writer?.readBack(entry.diskComponents, count: at) { hasher.update(data: $0); line.busy() } }
            } else {
                try writer?.beginFile(entry.diskComponents)
            }
        } catch { return run(machine.handle(.diskFailed)) }
        currentEntry = entry
        streamPosition = at
        bigIndex = 0
        bigBuffer = Data()
        bigValues = [:]
        onFile?(entry.path, machine.filesDone)
    }

    private func checkFile(_ index: Int, sha256: String) {
        if let entry = currentEntry {
            var values = bigValues
            for attribute in entry.mac?.attributes ?? [] { values[attribute.name] = attribute.value }
            writer?.finishFile(applying: entry.mac == nil && rules.system == .mac ? nil : application(for: entry, values: values))
        } else {
            writer?.finishFile()
        }
        currentEntry = nil
        let digest = SuperDropHex.encode(Array(hasher.finalize()))
        floorIndex = max(floorIndex, index + 1)
        run(machine.handle(.fileChecked(digest == sha256)))
        if recording, !ended, Double(DispatchTime.now().uptimeNanoseconds &- lastRecord.uptimeNanoseconds) / 1e9 >= 1 { recordProgress() }
        if !ended { onFile?(machine.list?.entries[index].path ?? "", machine.filesDone) }
    }

    private func application(for entry: SuperDropList.Entry, values: [String: Data]) -> SuperDropMacApplication {
        SuperDropMacApplication(
            mac: entry.mac ?? SuperDropMacData(), values: values, link: entry.link, mode: rules.system == .windows ? .windows : .mac)
    }

    /// Hand the bytes of one data frame to the file or, past its own bytes, to the big attribute being filled (§12.5). Every size was checked by the machine.
    private func splitStream(_ bytes: Data) throws {
        guard let entry = currentEntry else { try writer?.write(bytes); return }
        var rest = bytes[...]
        while !rest.isEmpty {
            if streamPosition < entry.size {
                let take = Int(min(Int64(rest.count), entry.size - streamPosition))
                try writer?.write(Data(rest.prefix(take)))
                rest = rest.dropFirst(take)
                streamPosition += Int64(take)
            } else {
                let bigs = entry.mac?.big ?? []
                guard bigIndex < bigs.count else { throw SuperDropTreeWriter.Failure.cannotWrite }
                let item = bigs[bigIndex]
                let take = Int(min(Int64(rest.count), item.size - Int64(bigBuffer.count)))
                bigBuffer.append(rest.prefix(take))
                rest = rest.dropFirst(take)
                streamPosition += Int64(take)
                if Int64(bigBuffer.count) == item.size {
                    bigValues[item.name] = bigBuffer
                    bigBuffer = Data()
                    bigIndex += 1
                }
            }
        }
    }

    /// Every file is whole and checked: give each top-level item its name, all or none.
    private func verify() {
        // folders last, children first: a folder's dates are right only once nothing more is made in it (§12.7)
        if let list = machine.list {
            for entry in list.entries.reversed() where entry.isFolder {
                writer?.finishFolder(entry.diskComponents, applying: application(for: entry, values: Dictionary(uniqueKeysWithValues: (entry.mac?.attributes ?? []).map { ($0.name, $0.value) })))
            }
        }
        writer?.close()
        writer = nil
        guard let list = machine.list, let holder else { return run(machine.handle(.verified(false))) }
        let tops = list.entries.filter(\.isTopLevel).map { (name: $0.path, isFolder: $0.isFolder) }
        do {
            saved = try ops.landReceived(holder, tops: tops, in: destination)
        } catch {
            return run(machine.handle(.verified(false)))
        }
        lockReceived(list: list, landed: saved)
        run(machine.handle(.verified(true)))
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
        if outcome == .done { names = machine.namesReport }
        let linger = !superseded && pairing?.isRunning == true && Self.lingers(after: outcome)
        if superseded { line.close() } else if !linger { line.finish() }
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
