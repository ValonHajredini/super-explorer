import CryptoKit
import Foundation

/// The receiving end of one connection (rule book §9, §10): drives `SuperDropReceiveMachine` over a `SuperDropLine`, writes the file to a
/// hidden working place, checks it and gives it its name in the destination folder. **Everything runs on the line's queue**; the person's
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
        /// False: there is no room for the file; the question is only shown, Accept is off, and the sender has been told.
        public var hasRoom: Bool
    }

    public enum Verdict: Sendable { case show, busy }

    private let line: SuperDropLine
    private let destination: URL
    private let ops: FileOperations
    private let helloName: String
    private let os: String
    private let freeBytes: @Sendable () -> Int64?
    private let answerSeconds: Double
    private let helloSeconds: Double
    private let idleSeconds: Double
    private var machine: SuperDropReceiveMachine
    private var peer: SuperDropID?
    private var peerName = ""
    private var peerOS = SuperDropOS.other("")
    private var holder: SuperDropHolder?
    private var handle: FileHandle?
    private var hasher = SHA256()
    private var saved: URL?
    private var helloTimer: DispatchWorkItem?
    private var answerTimer: DispatchWorkItem?
    private var idleTimer: DispatchWorkItem?
    private var ended = false

    /// Asked when a question is ready: `.busy` when another question from the same computer is open.
    public var onQuestion: (@Sendable (Question) -> Verdict)?
    /// Bytes of the file received so far.
    public var onBytes: (@Sendable (Int64) -> Void)?
    /// The person said yes and the file is being written.
    public var onAccepted: (@Sendable () -> Void)?
    /// The line is closed: how it ended and, for `.done`, where the file is.
    public var onEnd: (@Sendable (SuperDropOutcome, URL?) -> Void)?
    public private(set) var offer: SuperDropOffer?
    /// The ID the other end's certificate showed (read on the line's queue).
    public var peerID: SuperDropID? { peer }

    public init(
        line: SuperDropLine, helloName: String, os: String, destination: URL, ops: FileOperations,
        freeBytes: @escaping @Sendable () -> Int64? = { nil }, answerSeconds: Double = Double(SuperDropReceiving.answerSeconds),
        helloSeconds: Double = Double(SuperDropReceiving.helloSeconds), idleSeconds: Double = Double(SuperDropReceiving.idleSeconds)
    ) {
        self.line = line
        self.destination = destination
        self.ops = ops
        self.helloName = helloName
        self.os = os
        self.freeBytes = freeBytes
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
        machine = SuperDropReceiveMachine(helloName: helloName, os: os, freeBytes: freeBytes())
        run(machine.handle(.start))
    }

    private func received(_ frame: SuperDropFrame) {
        if machine.phase == .receiving { armIdleTimer() }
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
            }
        case .data(let offset, let bytes):
            let actions = machine.handle(.dataReceived(offset: offset, count: bytes.count))
            guard actions.isEmpty else { return run(actions) }  // bytes before the person said yes, out of order, past the end
            do {
                try handle?.write(contentsOf: bytes)
                hasher.update(data: bytes)
            } catch {
                return run(machine.handle(.diskFailed))
            }
            onBytes?(machine.bytesReceived)
        }
    }

    private func acceptNow() {
        guard machine.phase == .asking else { return }
        do {
            let holder = try ops.beginReceive(in: destination)
            self.holder = holder
            handle = try FileHandle(forWritingTo: holder.file)
        } catch {
            return run(machine.handle(.diskFailed))
        }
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
            case .ask(let offer, let hasRoom):
                helloTimer?.cancel()
                guard let peer else { break }
                let question = Question(offer: offer, peer: peer, peerName: peerName, peerOS: peerOS, hasRoom: hasRoom)
                let verdict = onQuestion?(question) ?? .show
                if verdict == .busy {
                    run(machine.handle(.busy))
                } else if hasRoom {
                    answerTimer = after(answerSeconds) { [weak self] in self?.run { $0.handle(.answerTimeout) } }
                }
            case .beginWriting, .beginSending:
                break  // the file was opened when the person said yes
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

    private func verify() {
        try? handle?.close()
        handle = nil
        guard let offer, let holder else { return run(machine.handle(.verified(false))) }
        let digest = SuperDropHex.encode(Array(hasher.finalize()))
        guard machine.bytesReceived == offer.size, digest == offer.sha256 else { return run(machine.handle(.verified(false))) }
        // marked while it is still hidden, so there is no moment at which it is named and unmarked
        SuperDropQuarantine.mark(holder.file)
        do {
            saved = try ops.landReceived(holder, name: SuperDropReceiving.safeName(offer.name), in: destination)
        } catch {
            return run(machine.handle(.diskFailed))
        }
        run(machine.handle(.verified(true)))
    }

    private func finish(_ outcome: SuperDropOutcome) {
        guard !ended else { return }
        ended = true
        helloTimer?.cancel()
        answerTimer?.cancel()
        idleTimer?.cancel()
        try? handle?.close()
        handle = nil
        // whatever is left of the hidden working place goes: a half file is never kept (and after landing it is an empty folder)
        if let holder { ops.endReceive(holder) }
        holder = nil
        line.finish()
        onEnd?(outcome, outcome == .done ? saved : nil)
        // let go of everything the app hung on this session (they point back at it): it is released with its line
        onQuestion = nil
        onBytes = nil
        onAccepted = nil
        onEnd = nil
    }

    private func after(_ seconds: Double, _ work: @escaping @Sendable () -> Void) -> DispatchWorkItem {
        let item = DispatchWorkItem(block: work)
        line.queue.asyncAfter(deadline: .now() + seconds, execute: item)
        return item
    }
}
