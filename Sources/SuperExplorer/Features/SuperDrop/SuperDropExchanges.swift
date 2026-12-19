import AppKit
import Network
import Observation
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

/// Files and folders somebody offers this computer (NB2/NB4, rule book §9–§10): the question, then the receiving. One per connection that got as far as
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
    /// Not nil: a file of the transfer is bigger than this Mac's volume can hold (the most a file may be there). The card says so and has no Accept (NB5).
    let tooLargeLimit: Int64?
    /// The names this Mac changes (or changed) to be able to write the transfer (NB5); nil = none.
    private(set) var names: SuperDropNamesReport?
    /// This computer's name, for "N names were changed on …".
    let computerName: String
    private(set) var state = State.asking
    private(set) var bytes: Int64 = 0
    private(set) var savedPath: String?
    /// Where each top-level item landed (NB4), in the list's order.
    private(set) var savedPaths: [String] = []
    private(set) var current = ""
    private(set) var filesDone = 0
    private(set) var quarantined = false
    private(set) var reason: String?
    /// The person closed the "not enough space" card.
    private(set) var dismissed = false
    /// NB3: one question, one answer — the first thing that leaves `open` (the card, the notification, the timeout, the sender) wins.
    private(set) var questionState: SuperDropQuestionState
    @ObservationIgnored let session: SuperDropReceiverSession
    @ObservationIgnored fileprivate(set) var transfer: Transfer?
    @ObservationIgnored fileprivate var lastBytes: Int64 = 0
    @ObservationIgnored fileprivate var lastFiles = 0
    @ObservationIgnored fileprivate var awake: (any NSObjectProtocol)?

    init(
        from: SuperDropPerson, offer: SuperDropOffer, hasRoom: Bool, session: SuperDropReceiverSession, tooLargeLimit: Int64? = nil,
        computerName: String = ""
    ) {
        self.from = from
        self.offer = offer
        self.hasRoom = hasRoom
        self.tooLargeLimit = tooLargeLimit
        self.computerName = computerName
        self.session = session
        transferID = offer.id
        questionState = SuperDropQuestionState(hasRoom: hasRoom)
    }

    /// What the transfer is called in a sentence: the plain name of the one item picked, else "3 items" (rule book §9.4). The sender's text is
    /// reduced to a plain name, so a bidirectional override or a path in a name cannot make an item look like another one.
    var displayName: String { SuperDropOfferText.label(offer) }

    /// Does the person still owe an answer, or a "got it" for a card that only informs?
    var isOpen: Bool { (state == .asking && questionState.isOpen) || (!hasRoom && !dismissed) }

    /// Waits for an answer the person can still give (a notification is made for it): not a card that only informs.
    var needsAnswer: Bool { state == .asking && hasRoom && questionState.isOpen }

    var questionID: String { transferID }
    var questionTitle: String { SuperDropOfferText.question(sender: from.name, offer: offer) }
    func makeCard() -> AnyView { AnyView(SuperDropQuestionCard(question: self, style: .popover)) }

    func accept(via route: SuperDropAnswerRoute = .card) { SuperDropExchanges.shared.answer(self, .accept, via: route) }
    func decline(via route: SuperDropAnswerRoute = .card) { SuperDropExchanges.shared.answer(self, .decline, via: route) }
    func dismiss() {
        dismissed = true
        SuperDropExchanges.shared.questionsChanged()
    }

    fileprivate func setBytes(_ value: Int64) { bytes = value }
    fileprivate func setNames(_ report: SuperDropNamesReport?) { names = report }
    fileprivate func setFile(_ path: String, done: Int) {
        current = path
        filesDone = done
    }
    fileprivate func resolve(_ change: (inout SuperDropQuestionState) -> Bool) -> Bool { change(&questionState) }
    fileprivate func finish(_ new: State, reason: String? = nil, saved: [URL] = [], quarantined: Bool = false) {
        state = new
        self.reason = reason
        savedPaths = saved.map(\.path)
        savedPath = saved.first?.path
        self.quarantined = quarantined
    }
}

// MARK: outgoing

/// Files and folders this computer sends to one computer: preparing (walking the selection), maybe waiting in line behind an earlier send to
/// the same computer, waiting for the answer, sending, and how it ended (NB4).
@MainActor
@Observable
final class SuperDropOutgoing: Identifiable {
    enum State: String {
        case preparing, queued, waiting, declined, noAnswer, sending, sent, cancelled, failed
    }

    let id = UUID()
    let to: SuperDropPerson
    let sources: [URL]
    /// The order sends to one computer take their turns in.
    let sequence: Int
    private(set) var name: String
    private(set) var size: Int64 = 0
    private(set) var transferID = ""
    private(set) var items = 0
    private(set) var files = 0
    private(set) var links = 0
    private(set) var state = State.preparing
    private(set) var bytes: Int64 = 0
    private(set) var current = ""
    private(set) var filesDone = 0
    private(set) var reason: String?
    /// What the receiving computer said it changed in the names (its `saved`, NB5); nil = none.
    private(set) var names: SuperDropNamesReport?
    @ObservationIgnored fileprivate var session: SuperDropSenderSession?
    @ObservationIgnored fileprivate var transfer: Transfer?
    @ObservationIgnored fileprivate var lastBytes: Int64 = 0
    @ObservationIgnored fileprivate var lastFiles = 0
    @ObservationIgnored fileprivate var prepare: Task<Void, Never>?
    @ObservationIgnored fileprivate var cancelFlag = SuperDropCancelFlag()
    @ObservationIgnored fileprivate var manifest: SuperDropManifest?
    @ObservationIgnored fileprivate var offer: SuperDropOffer?
    @ObservationIgnored fileprivate var endpoint: NWEndpoint?
    @ObservationIgnored fileprivate var awake: (any NSObjectProtocol)?
    /// The connection was started (the earlier send to this computer is over).
    @ObservationIgnored fileprivate var started = false

    init(to: SuperDropPerson, sources: [URL], sequence: Int) {
        self.to = to
        self.sources = sources
        self.sequence = sequence
        name = sources.count == 1 ? sources[0].lastPathComponent : Formatting.itemCount(sources.count)
    }

    var isActive: Bool { state == .preparing || state == .queued || state == .waiting || state == .sending }

    /// The words under the computer's node on the map.
    var statusText: String {
        switch state {
        case .preparing: String(localized: "Preparing…")
        case .queued: TransferText.waitingForEarlierSend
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
    fileprivate func setNames(_ report: SuperDropNamesReport?) { names = report }
    fileprivate func setOffer(_ offer: SuperDropOffer, manifest: SuperDropManifest) {
        size = offer.size
        transferID = offer.id
        name = SuperDropOfferText.label(offer)
        items = offer.itemCount
        files = offer.count
        links = offer.links
        self.offer = offer
        self.manifest = manifest
    }
    fileprivate func setBytes(_ value: Int64) { bytes = value }
    fileprivate func setFile(_ path: String, done: Int) {
        current = path
        filesDone = done
    }
}

/// A flag the walk reads from its own thread.
nonisolated final class SuperDropCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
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
    /// How many "stay awake" activities were begun and ended (NB4: the test state; a transfer that ends gives its activity back).
    private(set) var awakeStarted = 0
    private(set) var awakeEnded = 0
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
    static func downloads() -> URL { SuperDropReceiving.downloadsFolder(environment: AppServices.shared.environment) }

    nonisolated static func freeBytes(in folder: URL) -> Int64? { SuperDropReceiving.freeBytes(in: folder) }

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
        let forcedMax = environment.superDropMaxFileBytes
        let answer = Double(environment.superDropAnswerTimeoutMilliseconds ?? SuperDropReceiving.answerSeconds * 1000) / 1000
        let session = SuperDropReceiverSession(
            line: line, helloName: me.name, os: me.os.token, destination: destination, ops: AppServices.shared.fileOperations,
            freeBytes: { forced ?? Self.freeBytes(in: destination) },
            maxFileSize: { forcedMax ?? SuperDropReceiving.maxFileSize(in: destination) },
            rules: SuperDropNameRules(system: environment.superDropReceiverRules ?? .mac), answerSeconds: answer)
        let gate = self.gate
        let key = ObjectIdentifier(session)
        session.onQuestion = { [weak self] question in
            // one question at a time from one sender (rule book §9.6)
            guard gate.ask(question.peer, key: key) else { return .busy }
            Self.onMain { self?.question(question, session: session) }
            return .show
        }
        // the question is answered: the same sender may ask the next one while this transfer runs (rule book §9.6)
        session.onAccepted = { gate.answered(peer: session.peerID, key: key) }
        session.onNames = { [weak self] report in Self.onMain { self?.namesKnown(report, session: session) } }
        session.onBytes = { [weak self] bytes in Self.onMain { self?.received(bytes, session: session) } }
        session.onFile = { [weak self] path, done in Self.onMain { self?.receivedFile(path, done: done, session: session) } }
        session.onEnd = { [weak self] outcome, urls in
            let peer = session.peerID
            gate.leave(peer: peer, key: key)
            Self.onMain { self?.ended(session: session, outcome: outcome, files: urls) }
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
            session: session, tooLargeLimit: question.tooLargeLimit, computerName: me?.name ?? "")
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
            SuperDropQuestionInfo(transferID: model.transferID, peer: model.from.id.string, sender: Self.senderLine(model), offer: model.offer)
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
        let title = TransferText.receiveTitle(items: model.offer.itemCount, computer: model.from.name)
        let one = model.offer.isOneFile
        let transfer = TransferCenter.shared.beginNetwork(
            kind: .receive, title: one ? TransferText.receiveTitle(file: model.displayName, computer: model.from.name) : title,
            total: model.offer.size, window: nil)
        transfer.tracker.setTotals(bytes: model.offer.size, files: model.offer.count)
        transfer.tracker.setCurrent(model.displayName)
        let session = model.session
        _ = transfer.tracker.onCancel { session.cancel() }
        model.transfer = transfer
        if let names = model.names { Self.showNames(names, computer: model.computerName, on: transfer) }
        model.awake = Self.stayAwake(String(localized: "Receiving files with Super Drop"))
        awakeStarted += 1
        model.finish(.receiving)
        session.accept()
    }

    /// The list is in and the receiving system changes some names (NB5): the card says so before the person answers, the row while it runs.
    private func namesKnown(_ report: SuperDropNamesReport, session: SuperDropReceiverSession) {
        guard let model = models[ObjectIdentifier(session)] else { return }
        model.setNames(report)
        if let transfer = model.transfer { Self.showNames(report, computer: model.computerName, on: transfer) }
        questionsChanged()
    }

    private static func showNames(_ report: SuperDropNamesReport, computer: String, on transfer: Transfer) {
        transfer.changedNames = report
        transfer.changedNamesComputer = computer
    }

    private func received(_ bytes: Int64, session: SuperDropReceiverSession) {
        guard let model = models[ObjectIdentifier(session)] else { return }
        model.setBytes(bytes)
        if let transfer = model.transfer, bytes > model.lastBytes {
            transfer.tracker.add(bytes: bytes - model.lastBytes)
            model.lastBytes = bytes
        }
    }

    private func receivedFile(_ path: String, done: Int, session: SuperDropReceiverSession) {
        guard let model = models[ObjectIdentifier(session)] else { return }
        model.setFile(path, done: done)
        guard let transfer = model.transfer else { return }
        transfer.tracker.setCurrent((path as NSString).lastPathComponent)
        while model.lastFiles < done {
            transfer.tracker.fileFinished()
            model.lastFiles += 1
        }
    }

    /// The Mac does not go to sleep while a transfer runs, in either direction (NB4): one activity per transfer, ended with it.
    nonisolated static func stayAwake(_ reason: String) -> any NSObjectProtocol {
        ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: reason)
    }

    private func endAwake(_ token: (any NSObjectProtocol)?) {
        guard let token else { return }
        ProcessInfo.processInfo.endActivity(token)
        awakeEnded += 1
    }

    private func ended(session: SuperDropReceiverSession, outcome: SuperDropOutcome, files: [URL]) {
        let key = ObjectIdentifier(session)
        guard let model = models.removeValue(forKey: key) else { return }
        if let transfer = model.transfer {
            TransferCenter.shared.endNetwork(transfer)
            model.transfer = nil
        }
        endAwake(model.awake)
        model.awake = nil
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
            let quarantined = files.first.map { SuperDropQuarantine.attribute(of: $0) != nil } ?? false
            model.finish(.saved, saved: files, quarantined: quarantined)
            if let report = session.names { model.setNames(report) }
            if let first = files.first {
                // ONE journal entry for the whole transfer, with every top-level item: ⌘Z sends all of them to the Trash (U1's stamps apply)
                _ = AppServices.shared.journal.record(.receive, items: files.map { JournalItem(from: nil, to: $0) })
                // the name it was saved under (a taken name is numbered), which is what the person will look for
                let name = files.count == 1 ? first.lastPathComponent : Formatting.itemCount(files.count)
                notifications.announce(.received(file: first, name: name, sender: line, peer: peerID), transferID: model.transferID)
            }
        case .declined: model.finish(.declined)
        case .noAnswer: model.finish(.timedOut)
        case .noSpace: model.finish(.failed, reason: String(localized: "There isn’t enough space on this Mac."))
        case .tooLarge: model.finish(.failed, reason: String(localized: "A file is bigger than this Mac’s disk can hold."))
        case .busy, .senderGaveUp, .cancelledByPeer: model.finish(.cancelled, reason: String(localized: "Cancelled by \(sender)"))
        case .cancelledByUser: model.finish(.cancelled)
        case .failed(let failure):
            model.finish(.failed, reason: Self.words(failure, computer: sender, file: model.displayName))
        }
        if wasAccepted {
            switch outcome {
            case .noSpace, .tooLarge, .failed:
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

    private var sendCounter = 0

    /// The person chose files and folders for `peer`: walk the selection (off the main thread), take the turn after any earlier send to the
    /// same computer, offer it and — only when it is accepted — send it (NB4: one transfer, one connection, one question).
    func send(files: [URL], to peer: SuperDropPeer, endpoint: NWEndpoint?, service: SuperDropService) {
        guard tls != nil, me != nil, !files.isEmpty else { return }
        let person = SuperDropPerson(id: peer.id, name: peer.hello.name, os: peer.hello.os)
        outgoing.removeAll { $0.to.id == person.id && !$0.isActive }
        sendCounter += 1
        let model = SuperDropOutgoing(to: person, sources: files, sequence: sendCounter)
        outgoing.append(model)
        guard let endpoint else {
            model.set(.failed, reason: String(localized: "\(person.name) can’t be reached."))
            return
        }
        model.endpoint = endpoint
        let flag = model.cancelFlag
        model.prepare = Task { [weak self, weak model] in
            let environment = AppServices.shared.environment
            let result = await Self.walk(files, flag: flag, hostile: environment.superDropHostileSender, standIn: environment.superDropReceiverRules == .windows)
            guard let self, let model, model.state == .preparing else { return }
            switch result {
            case .failure(let failure):
                if failure == .cancelled { model.set(.cancelled) } else { model.set(.failed, reason: Self.words(failure)) }
                self.pump(peer: person.id)
            case .success(let manifest):
                model.setOffer(manifest.offer(), manifest: manifest)
                model.set(.queued)
                self.pump(peer: person.id)
            }
        }
    }

    nonisolated private static func walk(_ files: [URL], flag: SuperDropCancelFlag, hostile: Bool, standIn: Bool) async -> Result<SuperDropManifest, SuperDropWalkFailure> {
        await Task.detached(priority: .utility) {
            do { return .success(try SuperDropWalker.walk(files, hostile: hostile, standIn: standIn, isCancelled: { flag.isSet })) } catch {
                return .failure((error as? SuperDropWalkFailure) ?? .unreadable(path: ""))
            }
        }.value
    }

    /// Sends to one computer take turns, in the order they were asked for: the first that has its manifest and has nobody before it starts;
    /// the rest show "Waiting for the transfer before it…" in their row and on the map. Sends to other computers do not wait for this one.
    private func pump(peer: SuperDropID) {
        let mine = outgoing.filter { $0.to.id == peer && $0.isActive }.sorted { $0.sequence < $1.sequence }
        // a queued send needs a transfers row of its own (the line says why it has not started)
        for model in mine where model.state == .queued && model.transfer == nil && mine.first(where: { $0.started }) != nil {
            let transfer = TransferCenter.shared.beginNetwork(
                kind: .send, title: TransferText.sendTitle(items: model.items, computer: model.to.name), total: model.size, window: nil)
            transfer.tracker.setTotals(bytes: model.size, files: model.files)
            transfer.waitsInLine = true
            let id = model.id
            _ = transfer.tracker.onCancel { [weak self] in
                Task { @MainActor in if let model = self?.outgoing.first(where: { $0.id == id }) { self?.cancel(model) } }
            }
            model.transfer = transfer
        }
        guard !mine.contains(where: { $0.started }), let next = mine.first, next.state == .queued else { return }
        start(next)
    }

    private func start(_ model: SuperDropOutgoing) {
        guard let tls, let me, let endpoint = model.endpoint, let manifest = model.manifest, let offer = model.offer else { return }
        model.started = true
        // the queue row (if it had one) goes away: the sending row replaces it
        if let transfer = model.transfer {
            TransferCenter.shared.endNetwork(transfer)
            model.transfer = nil
        }
        let throttle = AppServices.shared.environment.copyThrottleMilliseconds
        let session = SuperDropSenderSession(
            manifest: manifest, offer: offer, peer: model.to.id, endpoint: endpoint, tls: tls, helloName: me.name, os: me.os.token,
            answerSeconds: Double(SuperDropReceiving.answerSeconds) + 10, pieceBytes: throttle > 0 ? 256 * 1024 : SuperDropFrame.maxPieceBytes,
            throttleMilliseconds: throttle)
        model.session = session
        model.set(.waiting)
        session.onPhase = { phase in Self.onMain { [weak self] in self?.phase(phase, model: model) } }
        session.onBytes = { bytes in Self.onMain { [weak self] in self?.sent(bytes, model: model) } }
        session.onFile = { path, done in Self.onMain { [weak self] in self?.sentFile(path, done: done, model: model) } }
        session.onEnd = { outcome in Self.onMain { [weak self] in self?.ended(outcome, model: model) } }
        session.start()
    }

    private func phase(_ phase: SuperDropSenderSession.Phase, model: SuperDropOutgoing) {
        guard model.isActive else { return }
        switch phase {
        case .connecting: break
        case .waiting: model.set(.waiting)
        case .sending:
            model.set(.sending)
            let one = model.items == 1 && model.files == 1
            let title = one ? TransferText.sendTitle(file: model.name, computer: model.to.name) : TransferText.sendTitle(items: model.items, computer: model.to.name)
            let transfer = TransferCenter.shared.beginNetwork(kind: .send, title: title, total: model.size, window: nil)
            transfer.tracker.setTotals(bytes: model.size, files: model.files)
            transfer.tracker.setCurrent(model.name)
            let session = model.session
            _ = transfer.tracker.onCancel { session?.cancel() }
            model.transfer = transfer
            model.awake = Self.stayAwake(String(localized: "Sending files with Super Drop"))
            awakeStarted += 1
        }
    }

    private func sent(_ bytes: Int64, model: SuperDropOutgoing) {
        model.setBytes(bytes)
        if let transfer = model.transfer, bytes > model.lastBytes {
            transfer.tracker.add(bytes: bytes - model.lastBytes)
            model.lastBytes = bytes
        }
    }

    private func sentFile(_ path: String, done: Int, model: SuperDropOutgoing) {
        model.setFile(path, done: done)
        guard let transfer = model.transfer else { return }
        transfer.tracker.setCurrent((path as NSString).lastPathComponent)
        while model.lastFiles < done {
            transfer.tracker.fileFinished()
            model.lastFiles += 1
        }
    }

    private func ended(_ outcome: SuperDropOutcome, model: SuperDropOutgoing) {
        if let transfer = model.transfer {
            TransferCenter.shared.endNetwork(transfer)
            model.transfer = nil
        }
        endAwake(model.awake)
        model.awake = nil
        let computer = model.to.name
        switch outcome {
        case .done:
            model.setBytes(model.size)
            model.setNames(model.session?.names)
            model.set(.sent)
        case .declined: model.set(.declined)
        case .noAnswer: model.set(.noAnswer)
        case .noSpace:
            let size = ByteCountFormatter.string(fromByteCount: model.size, countStyle: .file)
            model.set(.failed, reason: String(localized: "Not enough space on \(computer) for \(size)"))
        case .tooLarge(let max):
            if let max {
                let limit = ByteCountFormatter.string(fromByteCount: max, countStyle: .binary)
                model.set(.failed, reason: String(localized: "\(computer) can’t store files over \(limit)"))
            } else {
                model.set(.failed, reason: String(localized: "\(computer) can’t store a file this big"))
            }
        case .busy: model.set(.failed, reason: String(localized: "\(computer) is busy. Try again in a moment."))
        case .cancelledByUser: model.set(.cancelled)
        case .cancelledByPeer, .senderGaveUp: model.set(.cancelled, reason: String(localized: "Cancelled by \(computer)"))
        case .failed(let failure): model.set(.failed, reason: Self.words(failure, computer: computer, file: model.name))
        }
        model.session = nil
        pump(peer: model.to.id)
    }

    /// Cancel from the map or a row: while preparing, waiting in line, waiting for the answer or sending.
    func cancel(_ model: SuperDropOutgoing) {
        guard model.isActive else { return }
        switch model.state {
        case .preparing, .queued:
            model.cancelFlag.set()
            model.prepare?.cancel()
            model.set(.cancelled)
            if let transfer = model.transfer {
                TransferCenter.shared.endNetwork(transfer)
                model.transfer = nil
            }
            pump(peer: model.to.id)
        default:
            model.session?.cancel()
        }
    }

    /// The send the map shows for a computer: the first one that is still going, else the last one.
    func outgoing(for id: SuperDropID) -> SuperDropOutgoing? {
        outgoing.filter { $0.to.id == id && $0.isActive }.min { $0.sequence < $1.sequence } ?? outgoing.last { $0.to.id == id }
    }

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

    static func words(_ failure: SuperDropWalkFailure) -> String {
        switch failure {
        case .cancelled: String(localized: "Cancelled")
        case .nothingToSend: String(localized: "There is nothing to send: links aren’t sent.")
        case .unreadable(let path): String(localized: "“\((path as NSString).lastPathComponent)” can’t be read.")
        case .tooMany: String(localized: "That is too many items for one transfer.")
        case .tooBig: String(localized: "That is too big to send in one transfer.")
        case .name(let path, _): String(localized: "“\((path as NSString).lastPathComponent)” has a name that can’t be sent.")
        }
    }

    // MARK: for the test state

    /// The report as the driver reads it: the count and every listed change.
    static func namesState(_ report: SuperDropNamesReport?) -> Any {
        guard let report else { return NSNull() }
        return ["count": report.count, "list": report.changes.map { ["from": $0.from, "to": $0.to] }]
    }

    var refusedState: [[String: Any]] { refused.map { ["reason": $0] } }

    var testState: [String: Any] {
        [
            "incoming": incoming.map { model -> [String: Any] in
                [
                    "transferID": model.transferID,
                    "from": ["id": model.from.id.string, "name": model.from.name, "os": model.from.os.token],
                    "name": model.offer.name, "size": model.offer.size, "state": model.state.rawValue, "bytes": model.bytes,
                    "hasRoom": model.hasRoom, "savedPath": model.savedPath ?? NSNull(), "quarantine": model.quarantined,
                    "reason": model.reason ?? NSNull(), "title": model.questionTitle, "items": model.offer.itemCount,
                    "files": model.offer.count, "folders": model.offer.folders, "top": model.offer.top, "links": model.offer.links,
                    "topNames": model.offer.items.map { ["name": $0.name, "folder": $0.isFolder] }, "current": model.current,
                    "filesDone": model.filesDone, "savedPaths": model.savedPaths, "tooLargeLimit": model.tooLargeLimit ?? NSNull(),
                    "names": Self.namesState(model.names),
                ]
            },
            "outgoing": outgoing.map { model -> [String: Any] in
                [
                    "transferID": model.transferID, "to": ["id": model.to.id.string, "name": model.to.name], "name": model.name,
                    "size": model.size, "state": model.state.rawValue, "bytes": model.bytes, "reason": model.reason ?? NSNull(),
                    "status": model.statusText, "items": model.items, "files": model.files, "links": model.links,
                    "current": model.current, "filesDone": model.filesDone, "sequence": model.sequence,
                    "queued": model.state == .queued, "names": Self.namesState(model.names),
                ]
            },
            "connections": gate.live, "awake": ["started": awakeStarted, "ended": awakeEnded, "active": awakeStarted - awakeEnded],
            "attentionRequests": attentionRequests, "questionsShown": questionsShown,
            "notifications": SuperDropNotifications.shared.testState,
        ]
    }
}
