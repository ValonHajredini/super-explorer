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
    }

    public enum Verdict: Sendable { case show, busy }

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

    /// Asked when a question is ready: `.busy` when another question from the same computer is open.
    public var onQuestion: (@Sendable (Question) -> Verdict)?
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
        line.onEnd = { [self] _ in run(machine.handle(.connectionClosed)) }
        line.start()
    }

    // MARK: what the person does (any thread)

    public func accept() { line.queue.async { [self] in acceptNow() } }
    public func decline() { line.queue.async { [self] in run(machine.handle(.userDeclined)) } }
    public func cancel() { line.queue.async { [self] in run(machine.handle(.userCancelled)) } }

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
        if machine.phase == .receiving || machine.isAcceptPending { armIdleTimer() }
        switch frame {
        case .control(let json):
            switch SuperDropMessages.decode(json) {
            case .failure:
                run(machine.handle(.malformed))
            case .success(let message):
                if case .hello(_, let name, let os) = message {
                    peerName = SuperDropName.clean(name)
                    peerOS = SuperDropOS(token: os)
                }
                if case .offer(let offer) = message { self.offer = offer }
                run(machine.handle(.received(message)))
                if !namesTold, !ended, machine.list?.isComplete == true, let report = machine.namesReport {
                    namesTold = true
                    onNames?(report)
                }
            }
        case .data(let offset, let bytes):
            let actions = machine.handle(.dataReceived(offset: offset, count: bytes.count))
            guard actions.isEmpty else { return run(actions) }  // bytes before the person said yes, out of order, past the end
            do {
                try splitStream(bytes)
                hasher.update(data: bytes)
            } catch {
                return run(machine.handle(.diskFailed))
            }
            onBytes?(machine.bytesReceived)
        }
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
                if !ended { line.send(.control(SuperDropMessages.encode(message))) }
            case .ask(let offer, let hasRoom, let limit):
                helloTimer?.cancel()
                guard let peer else { break }
                let question = Question(offer: offer, peer: peer, peerName: peerName, peerOS: peerOS, hasRoom: hasRoom, tooLargeLimit: limit)
                let verdict = onQuestion?(question) ?? .show
                if verdict == .busy {
                    run(machine.handle(.busy))
                } else if hasRoom {
                    answerTimer = after(answerSeconds) { [weak self] in self?.run { $0.handle(.answerTimeout) } }
                }
            case .beginWriting:
                beginWriting()
            case .openFile(let index):
                openFile(index)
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
    }

    private func openFile(_ index: Int) {
        guard let entry = machine.list?.entries[index] else { return run(machine.handle(.diskFailed)) }
        do { try writer?.beginFile(entry.diskComponents) } catch { return run(machine.handle(.diskFailed)) }
        hasher = SHA256()
        currentEntry = entry
        streamPosition = 0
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
        run(machine.handle(.fileChecked(digest == sha256)))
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

    private func finish(_ outcome: SuperDropOutcome) {
        guard !ended else { return }
        ended = true
        helloTimer?.cancel()
        answerTimer?.cancel()
        idleTimer?.cancel()
        writer?.close()
        writer = nil
        // whatever is left of the hidden working place goes: nothing of a transfer that did not finish is kept (after landing it is an empty tree)
        if let holder { ops.endReceive(holder) }
        holder = nil
        if outcome == .done { names = machine.namesReport }
        line.finish()
        onEnd?(outcome, outcome == .done ? saved : [])
        // let go of everything the app hung on this session (they point back at it): it is released with its line
        onQuestion = nil
        onBytes = nil
        onFile = nil
        onAccepted = nil
        onNames = nil
        onEnd = nil
    }

    private func after(_ seconds: Double, _ work: @escaping @Sendable () -> Void) -> DispatchWorkItem {
        let item = DispatchWorkItem(block: work)
        line.queue.asyncAfter(deadline: .now() + seconds, execute: item)
        return item
    }
}
