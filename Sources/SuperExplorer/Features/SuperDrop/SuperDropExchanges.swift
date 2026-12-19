import AppKit
import Network
import Observation
import Synchronization
import SuperExplorerCore
import SwiftUI
import UniformTypeIdentifiers

/// Who a file comes from or goes to, as the cards and the test state show it.
struct SuperDropPerson: Equatable {
    var id: SuperDropID
    var name: String
    var os: SuperDropOS
}

// MARK: incoming

/// A file somebody offers this computer (NB2, rule book §9–§10): the question, then the receiving. One per connection that got as far as
/// an offer. It is the `@Observable` truth the card, the transfers row and the test state read; the session behind it runs on its own queue.
@MainActor
@Observable
final class SuperDropIncoming: TransferQuestionCard {
    enum State: String {
        case asking, receiving, saved, declined, timedOut, cancelled, failed
    }

    let transferID: String
    let from: SuperDropPerson
    let offer: SuperDropOffer
    /// False: the file does not fit. The sender has been told; the card says so and has no Accept.
    let hasRoom: Bool
    private(set) var state = State.asking
    private(set) var bytes: Int64 = 0
    private(set) var savedPath: String?
    private(set) var quarantined = false
    private(set) var reason: String?
    /// The person closed the "not enough space" card.
    private(set) var dismissed = false
    /// NB3: one question, one answer — the first thing that leaves `open` (the card, the notification, the timeout, the sender) wins.
    private(set) var questionState: SuperDropQuestionState
    @ObservationIgnored let session: SuperDropReceiverSession
    @ObservationIgnored fileprivate(set) var transfer: Transfer?
    @ObservationIgnored fileprivate var lastBytes: Int64 = 0

    init(from: SuperDropPerson, offer: SuperDropOffer, hasRoom: Bool, session: SuperDropReceiverSession) {
        self.from = from
        self.offer = offer
        self.hasRoom = hasRoom
        self.session = session
        transferID = offer.id
        questionState = SuperDropQuestionState(hasRoom: hasRoom)
    }

    /// The file's name as the person sees it and as it will be saved: the sender's text reduced to a plain name (rule book §10.4), so a
    /// name with a bidirectional override or a path in it cannot look like another file on the card.
    var displayName: String { SuperDropReceiving.safeName(offer.name) }

    /// Does the person still owe an answer, or a "got it" for a card that only informs?
    var isOpen: Bool { (state == .asking && questionState.isOpen) || (!hasRoom && !dismissed) }

    /// Waits for an answer the person can still give (a notification is made for it): not a card that only informs.
    var needsAnswer: Bool { state == .asking && hasRoom && questionState.isOpen }

    var questionID: String { transferID }
    var questionTitle: String { String(localized: "“\(from.name)” wants to send you a file") }
    func makeCard() -> AnyView { AnyView(SuperDropQuestionCard(question: self, style: .popover)) }

    func accept(via route: SuperDropAnswerRoute = .card) { SuperDropExchanges.shared.answer(self, .accept, via: route) }
    func decline(via route: SuperDropAnswerRoute = .card) { SuperDropExchanges.shared.answer(self, .decline, via: route) }
    func dismiss() {
        dismissed = true
        SuperDropExchanges.shared.questionsChanged()
    }

    fileprivate func setBytes(_ value: Int64) { bytes = value }
    fileprivate func resolve(_ change: (inout SuperDropQuestionState) -> Bool) -> Bool { change(&questionState) }
    fileprivate func finish(_ new: State, reason: String? = nil, saved: URL? = nil, quarantined: Bool = false) {
        state = new
        self.reason = reason
        savedPath = saved?.path
        self.quarantined = quarantined
    }
}

// MARK: outgoing

/// A file this computer sends: preparing (hashing), waiting for the answer, sending, and how it ended.
@MainActor
@Observable
final class SuperDropOutgoing: Identifiable {
    enum State: String {
        case preparing, waiting, declined, noAnswer, sending, sent, cancelled, failed
    }

    let id = UUID()
    let to: SuperDropPerson
    let file: URL
    private(set) var name: String
    private(set) var size: Int64 = 0
    private(set) var transferID = ""
    private(set) var state = State.preparing
    private(set) var bytes: Int64 = 0
    private(set) var reason: String?
    @ObservationIgnored fileprivate var session: SuperDropSenderSession?
    @ObservationIgnored fileprivate var transfer: Transfer?
    @ObservationIgnored fileprivate var lastBytes: Int64 = 0
    @ObservationIgnored fileprivate var prepare: Task<Void, Never>?
    @ObservationIgnored fileprivate var cancelledWhilePreparing = false

    init(to: SuperDropPerson, file: URL) {
        self.to = to
        self.file = file
        name = file.lastPathComponent
    }

    var isActive: Bool { state == .preparing || state == .waiting || state == .sending }

    /// The words under the computer's node on the map.
    var statusText: String {
        switch state {
        case .preparing: String(localized: "Preparing…")
        case .waiting: String(localized: "Waiting for \(to.name)…")
        case .declined: String(localized: "Declined")
        case .noAnswer: String(localized: "No answer")
        case .sending:
            size > 0 ? String(localized: "Sending… \(min(100, Int(Double(bytes) / Double(size) * 100))) %") : String(localized: "Sending…")
        case .sent: String(localized: "Sent")
        case .cancelled: reason ?? String(localized: "Cancelled")
        case .failed: reason ?? String(localized: "Couldn’t send")
        }
    }

    fileprivate func set(_ new: State, reason: String? = nil) {
        state = new
        self.reason = reason
    }
    fileprivate func setOffer(_ offer: SuperDropOffer) {
        size = offer.size
        transferID = offer.id
        name = offer.name
    }
    fileprivate func setBytes(_ value: Int64) { bytes = value }
}

// MARK: the hub

/// The conversations of Super Drop (NB2): what comes in on the private line and what goes out, with TR1's rows for the bytes. The
/// network and the disk are on the sessions' own queues (Core); this class only decides what the person sees and records.
@MainActor
@Observable
final class SuperDropExchanges {
    static let shared = SuperDropExchanges()

    private(set) var incoming: [SuperDropIncoming] = []
    private(set) var outgoing: [SuperDropOutgoing] = []
    /// Lines whose handshake came up (this computer's listener).
    private(set) var handshakes = 0
    /// Handshakes that were refused, and why (the system's, a sentence).
    private(set) var refused: [String] = []
    /// How often the Dock was asked to bounce for a question while the app was in the background.
    private(set) var attentionRequests = 0
    /// How many questions were shown (an e2e app is never in the background, so this is what a test can count).
    private(set) var questionsShown = 0
    /// NB3: who shows the open questions to the person (the notifications); told on every change.
    @ObservationIgnored var presenters: [any SuperDropQuestionPresenter] = []
    /// NB3: how every question was settled, oldest first (the test state): an answer, or the end without one.
    struct AnswerRecord { var transferID: String; var via: String; var outcome: String }
    private(set) var answerLog: [AnswerRecord] = []
    /// Open incoming lines (before and after the question).
    var liveLines: Int { gate.live }

    @ObservationIgnored private var tls: SuperDropTLS?
    @ObservationIgnored private var me: SuperDropService.Me?
    @ObservationIgnored private let gate = IncomingGate()
    @ObservationIgnored private var models: [ObjectIdentifier: SuperDropIncoming] = [:]

    private init() {}

    func configure(tls: SuperDropTLS?, me: SuperDropService.Me?) {
        self.tls = tls
        self.me = me
    }

    /// The parameters of the listener (rule book §8): TLS 1.3 with a certificate on both sides; the sender's ID is learned there.
    func listenerParameters() -> NWParameters {
        guard let tls else { return NWParameters.tcp }
        return tls.parameters(expecting: nil) { [weak self] reason in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.refused.append(reason) } }
        }
    }

    var asking: [SuperDropIncoming] { incoming.filter(\.isOpen) }

    // MARK: the destination

    /// Where files go: the user's Downloads (under e2e the fixture home's).
    static func downloads() -> URL {
        let environment = AppServices.shared.environment
        let folder =
            environment.isE2E
            ? environment.home.appendingPathComponent("Downloads", isDirectory: true)
            : (FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? environment.home.appendingPathComponent("Downloads", isDirectory: true))
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    nonisolated static func freeBytes(in folder: URL) -> Int64? {
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    // MARK: receiving

    /// A connection came in on the listener: take it (the handshake runs), or close it at once when four are open.
    func accept(connection: NWConnection) {
        guard tls != nil, let me, gate.enter() else {
            connection.cancel()
            return
        }
        let environment = AppServices.shared.environment
        let destination = Self.downloads()
        let line = SuperDropLine(connection: connection, queue: DispatchQueue(label: "app.superexplorer.superdrop.receive"))
        let forced = environment.superDropFreeBytes
        let answer = Double(environment.superDropAnswerTimeoutMilliseconds ?? SuperDropReceiving.answerSeconds * 1000) / 1000
        let session = SuperDropReceiverSession(
            line: line, helloName: me.name, os: me.os.token, destination: destination, ops: AppServices.shared.fileOperations,
            freeBytes: { forced ?? Self.freeBytes(in: destination) }, answerSeconds: answer)
        let gate = self.gate
        let key = ObjectIdentifier(session)
        session.onQuestion = { [weak self] question in
            // one question at a time from one sender (rule book §9.6)
            guard gate.ask(question.peer, key: key) else { return .busy }
            Self.onMain { self?.question(question, session: session) }
            return .show
        }
        session.onAccepted = {}
        session.onBytes = { [weak self] bytes in Self.onMain { self?.received(bytes, session: session) } }
        session.onEnd = { [weak self] outcome, url in
            let peer = session.peerID
            gate.leave(peer: peer, key: key)
            Self.onMain { self?.ended(session: session, outcome: outcome, file: url) }
        }
        session.start()
    }

    nonisolated private static func onMain(_ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
    }

    private func question(_ question: SuperDropReceiverSession.Question, session: SuperDropReceiverSession) {
        handshakes += 1
        let name = question.peerName.isEmpty ? SuperDropName.fallback(for: question.peer) : question.peerName
        let model = SuperDropIncoming(
            from: SuperDropPerson(id: question.peer, name: name, os: question.peerOS), offer: question.offer, hasRoom: question.hasRoom,
            session: session)
        models[ObjectIdentifier(session)] = model
        incoming.append(model)
        if incoming.count > 24 { incoming.removeAll { !$0.isOpen && $0.state != .receiving && incoming.count > 24 } }
        questionsShown += 1
        questionsChanged()
        if !NSApp.isActive {
            attentionRequests += 1
            NSApp.requestUserAttention(.informationalRequest)
        }
    }

    fileprivate func questionsChanged() {
        TransferCenter.shared.questions = incoming.filter(\.isOpen)
        let open = incoming.filter(\.needsAnswer).map { model in
            SuperDropQuestionInfo(
                transferID: model.transferID, peer: model.from.id.string, sender: Self.senderLine(model), fileName: model.displayName,
                size: model.offer.size)
        }
        for presenter in presenters { presenter.questionsDidChange(open: open) }
    }

    /// The sender's name as one plain line for a notification.
    private static func senderLine(_ model: SuperDropIncoming) -> String {
        let line = SuperDropNotificationText.oneLine(model.from.name)
        return line.isEmpty ? SuperDropName.fallback(for: model.from.id) : line
    }

    // MARK: the one resolver — where an answer is settled, whoever gives it

    /// The answer of the person, from the card, the popover, a notification or a test: **the first one counts, every later one is ignored**
    /// (`SuperDropQuestionState`). Returns whether this one counted. The notification and the cards of a question that has left `open` go away
    /// through `questionsChanged`. NB3b's login helper answers through the same call.
    @discardableResult
    func answer(transferID: String, peer: String?, _ answer: SuperDropAnswer, via route: SuperDropAnswerRoute) -> Bool {
        guard let model = incoming.last(where: { $0.transferID == transferID && (peer == nil || $0.from.id.string == peer) }) else { return false }
        return self.answer(model, answer, via: route)
    }

    @discardableResult
    func answer(_ model: SuperDropIncoming, _ answer: SuperDropAnswer, via route: SuperDropAnswerRoute) -> Bool {
        guard model.state == .asking, model.resolve({ $0.answer(answer, via: route) }) else { return false }
        answerLog.append(AnswerRecord(transferID: model.transferID, via: route.rawValue, outcome: answer.rawValue))
        switch answer {
        case .accept: begin(model)
        case .decline: model.session.decline()
        }
        questionsChanged()
        return true
    }

    private func begin(_ model: SuperDropIncoming) {
        let title = TransferText.receiveTitle(file: model.displayName, computer: model.from.name)
        let transfer = TransferCenter.shared.beginNetwork(kind: .receive, title: title, total: model.offer.size, window: nil)
        transfer.tracker.setCurrent(model.displayName)
        let session = model.session
        _ = transfer.tracker.onCancel { session.cancel() }
        model.transfer = transfer
        model.finish(.receiving)
        session.accept()
    }

    private func received(_ bytes: Int64, session: SuperDropReceiverSession) {
        guard let model = models[ObjectIdentifier(session)] else { return }
        model.setBytes(bytes)
        if let transfer = model.transfer, bytes > model.lastBytes {
            transfer.tracker.add(bytes: bytes - model.lastBytes)
            model.lastBytes = bytes
        }
    }

    private func ended(session: SuperDropReceiverSession, outcome: SuperDropOutcome, file: URL?) {
        let key = ObjectIdentifier(session)
        guard let model = models.removeValue(forKey: key) else { return }
        if let transfer = model.transfer {
            TransferCenter.shared.endNetwork(transfer)
            model.transfer = nil
        }
        let sender = model.from.name
        let wasAccepted = model.questionState.answered == .accept
        // an unanswered question ends here: nobody answered in time, or the sender / the line took it away
        if model.hasRoom {
            let expired = outcome == .noAnswer
            if model.resolve({ expired ? $0.expire() : $0.withdraw() }) {
                answerLog.append(AnswerRecord(transferID: model.transferID, via: "system", outcome: expired ? "expired" : "withdrawn"))
            }
        }
        let notifications = SuperDropNotifications.shared
        let line = Self.senderLine(model)
        let peerID = model.from.id.string
        switch outcome {
        case .done:
            let quarantined = file.map { SuperDropQuarantine.attribute(of: $0) != nil } ?? false
            model.finish(.saved, saved: file, quarantined: quarantined)
            if let file {
                _ = AppServices.shared.journal.record(.receive, items: [JournalItem(from: nil, to: file)])
                // the name it was saved under (a taken name is numbered), which is what the person will look for
                notifications.announce(.received(file: file, name: file.lastPathComponent, sender: line, peer: peerID), transferID: model.transferID)
            }
        case .declined: model.finish(.declined)
        case .noAnswer: model.finish(.timedOut)
        case .noSpace: model.finish(.failed, reason: String(localized: "There isn’t enough space on this Mac."))
        case .busy, .senderGaveUp, .cancelledByPeer: model.finish(.cancelled, reason: String(localized: "“\(sender)” cancelled."))
        case .cancelledByUser: model.finish(.cancelled)
        case .failed(let failure):
            model.finish(.failed, reason: Self.words(failure, computer: sender, file: model.displayName))
        }
        if wasAccepted {
            switch outcome {
            case .noSpace, .failed:
                notifications.announce(
                    .notSaved(name: model.displayName, sender: line, peer: peerID, reason: model.reason ?? String(localized: "Something went wrong.")),
                    transferID: model.transferID)
            case .busy, .senderGaveUp, .cancelledByPeer:
                notifications.announce(.cancelled(name: model.displayName, sender: line, peer: peerID), transferID: model.transferID)
            default: break
            }
        }
        questionsChanged()
    }

    // MARK: sending

    /// The person chose a file for `peer`: look at it (off the main thread), offer it, and — only when it is accepted — send it.
    func send(file: URL, to peer: SuperDropPeer, endpoint: NWEndpoint?, service: SuperDropService) {
        guard let tls, let me else { return }
        let person = SuperDropPerson(id: peer.id, name: peer.hello.name, os: peer.hello.os)
        outgoing.removeAll { $0.to.id == person.id && !$0.isActive }
        guard !outgoing.contains(where: { $0.to.id == person.id && $0.isActive }) else { return }
        let model = SuperDropOutgoing(to: person, file: file)
        outgoing.append(model)
        guard let endpoint else {
            model.set(.failed, reason: String(localized: "\(person.name) can’t be reached."))
            return
        }
        let environment = AppServices.shared.environment
        model.prepare = Task { [weak self, weak model] in
            let result = await Self.makeOffer(file)
            guard let self, let model, !model.cancelledWhilePreparing else { return }
            switch result {
            case .failure(let failure):
                model.set(.failed, reason: Self.words(failure, file: file.lastPathComponent))
            case .success(let offer):
                model.setOffer(offer)
                let throttle = environment.copyThrottleMilliseconds
                let session = SuperDropSenderSession(
                    file: file, offer: offer, peer: person.id, endpoint: endpoint, tls: tls, helloName: me.name, os: me.os.token,
                    answerSeconds: Double(SuperDropReceiving.answerSeconds) + 10, pieceBytes: throttle > 0 ? 256 * 1024 : SuperDropFrame.maxPieceBytes,
                    throttleMilliseconds: throttle)
                model.session = session
                model.set(.waiting)
                session.onPhase = { phase in
                    Self.onMain { [weak self] in self?.phase(phase, model: model) }
                }
                session.onBytes = { bytes in Self.onMain { [weak self] in self?.sent(bytes, model: model) } }
                session.onEnd = { outcome in Self.onMain { [weak self] in self?.ended(outcome, model: model) } }
                session.start()
            }
        }
    }

    nonisolated private static func makeOffer(_ file: URL) async -> Result<SuperDropOffer, SuperDropOfferMaker.Failure> {
        await Task.detached(priority: .utility) {
            do { return .success(try SuperDropOfferMaker.make(file: file)) } catch { return .failure((error as? SuperDropOfferMaker.Failure) ?? .unreadable) }
        }.value
    }

    private func phase(_ phase: SuperDropSenderSession.Phase, model: SuperDropOutgoing) {
        guard model.isActive else { return }
        switch phase {
        case .connecting: break
        case .waiting: model.set(.waiting)
        case .sending:
            model.set(.sending)
            let title = TransferText.sendTitle(file: model.name, computer: model.to.name)
            let transfer = TransferCenter.shared.beginNetwork(kind: .send, title: title, total: model.size, window: nil)
            transfer.tracker.setCurrent(model.name)
            let session = model.session
            _ = transfer.tracker.onCancel { session?.cancel() }
            model.transfer = transfer
        }
    }

    private func sent(_ bytes: Int64, model: SuperDropOutgoing) {
        model.setBytes(bytes)
        if let transfer = model.transfer, bytes > model.lastBytes {
            transfer.tracker.add(bytes: bytes - model.lastBytes)
            model.lastBytes = bytes
        }
    }

    private func ended(_ outcome: SuperDropOutcome, model: SuperDropOutgoing) {
        if let transfer = model.transfer {
            TransferCenter.shared.endNetwork(transfer)
            model.transfer = nil
        }
        let computer = model.to.name
        switch outcome {
        case .done:
            model.setBytes(model.size)
            model.set(.sent)
        case .declined: model.set(.declined)
        case .noAnswer: model.set(.noAnswer)
        case .noSpace: model.set(.failed, reason: String(localized: "Not enough space on \(computer)"))
        case .busy: model.set(.failed, reason: String(localized: "\(computer) is busy. Try again in a moment."))
        case .cancelledByUser: model.set(.cancelled)
        case .cancelledByPeer, .senderGaveUp: model.set(.cancelled, reason: String(localized: "\(computer) cancelled."))
        case .failed(let failure): model.set(.failed, reason: Self.words(failure, computer: computer, file: model.name))
        }
        model.session = nil
    }

    /// Cancel from the map: while preparing, waiting or sending.
    func cancel(_ model: SuperDropOutgoing) {
        guard model.isActive else { return }
        if model.state == .preparing {
            model.cancelledWhilePreparing = true
            model.prepare?.cancel()
            model.set(.cancelled)
        } else {
            model.session?.cancel()
        }
    }

    func outgoing(for id: SuperDropID) -> SuperDropOutgoing? { outgoing.last { $0.to.id == id } }

    // MARK: words

    static func words(_ failure: SuperDropFailure, computer: String = "", file: String = "") -> String {
        switch failure {
        case .wrongComputer: String(localized: "This is not the computer you picked.")
        case .connectionLost, .timedOut: String(localized: "\(computer) can’t be reached.")
        case .checksum: String(localized: "“\(file)” didn’t arrive intact.")
        case .disk: String(localized: "“\(file)” couldn’t be read or saved.")
        case .version: String(localized: "\(computer) uses a different version of Super Drop.")
        case .protocolViolation, .peerError: String(localized: "Something went wrong with \(computer).")
        }
    }

    static func words(_ failure: SuperDropOfferMaker.Failure, file: String) -> String {
        switch failure {
        case .notAFile: String(localized: "Super Drop sends one file at a time. “\(file)” is not a file.")
        case .tooBig: String(localized: "“\(file)” is too big to send.")
        case .cancelled: String(localized: "Cancelled")
        case .unreadable: String(localized: "“\(file)” can’t be read.")
        }
    }

    // MARK: for the test state

    var refusedState: [[String: Any]] { refused.map { ["reason": $0] } }

    var testState: [String: Any] {
        [
            "incoming": incoming.map { model -> [String: Any] in
                [
                    "transferID": model.transferID,
                    "from": ["id": model.from.id.string, "name": model.from.name, "os": model.from.os.token],
                    "name": model.offer.name, "size": model.offer.size, "state": model.state.rawValue, "bytes": model.bytes,
                    "hasRoom": model.hasRoom, "savedPath": model.savedPath ?? NSNull(), "quarantine": model.quarantined,
                    "reason": model.reason ?? NSNull(),
                ]
            },
            "outgoing": outgoing.map { model -> [String: Any] in
                [
                    "transferID": model.transferID, "to": ["id": model.to.id.string, "name": model.to.name], "name": model.name,
                    "size": model.size, "state": model.state.rawValue, "bytes": model.bytes, "reason": model.reason ?? NSNull(),
                    "status": model.statusText,
                ]
            },
            "connections": gate.live,
            "attentionRequests": attentionRequests, "questionsShown": questionsShown,
            "notifications": SuperDropNotifications.shared.testState,
        ]
    }
}

/// How many incoming lines are open and who has a question open: counted on the listener's threads, so a lock, not the main actor.
nonisolated final class IncomingGate: Sendable {
    private struct Counts {
        var live = 0
        var asking: [SuperDropID: ObjectIdentifier] = [:]
    }
    private let counts = Mutex(Counts())

    var live: Int { counts.withLock { $0.live } }

    /// A new line: `false` when four are open already (rule book §9.6).
    func enter() -> Bool {
        counts.withLock {
            guard $0.live < SuperDropReceiving.maxIncomingConnections else { return false }
            $0.live += 1
            return true
        }
    }

    /// A question from `peer` wants to be shown: `false` when one from the same computer is open.
    func ask(_ peer: SuperDropID, key: ObjectIdentifier) -> Bool {
        counts.withLock {
            guard $0.asking[peer] == nil else { return false }
            $0.asking[peer] = key
            return true
        }
    }

    func leave(peer: SuperDropID?, key: ObjectIdentifier) {
        counts.withLock {
            $0.live = max(0, $0.live - 1)
            if let peer, $0.asking[peer] == key { $0.asking[peer] = nil }
        }
    }
}
