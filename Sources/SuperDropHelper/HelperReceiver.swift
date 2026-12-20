import Foundation
import Network
import Synchronization
import SuperExplorerCore

/// One question or transfer the helper holds: the same life as the app's `SuperDropIncoming`, without cards or transfer rows.
final class HelperIncoming {
    enum State: String {
        case asking, receiving, paused, saved, declined, timedOut, cancelled, failed
    }

    let transferID: String
    let peer: SuperDropID
    let peerName: String
    let offer: SuperDropOffer
    let hasRoom: Bool
    let session: SuperDropReceiverSession
    var state = State.asking
    var bytes: Int64 = 0
    var savedPath: String?
    var savedCount = 0
    var quarantined = false
    var reason: String?
    var questionState: SuperDropQuestionState
    /// NB7 (§14): the sender is a computer the person trusts / is dressed as one they trust (read from the app's lists, never written here).
    var trusted = false
    var lookalike = ""

    init(question: SuperDropReceiverSession.Question, session: SuperDropReceiverSession) {
        transferID = question.offer.id
        peer = question.peer
        peerName = question.peerName.isEmpty ? SuperDropName.fallback(for: question.peer) : question.peerName
        offer = question.offer
        hasRoom = question.hasRoom
        self.session = session
        questionState = SuperDropQuestionState(hasRoom: question.hasRoom)
    }

    var displayName: String { SuperDropOfferText.label(offer) }
    var needsAnswer: Bool { state == .asking && hasRoom && questionState.isOpen }

    /// The sender's name as one plain line for a notification or a menu line.
    var senderLine: String {
        let line = SuperDropNotificationText.oneLine(peerName)
        return line.isEmpty ? SuperDropName.fallback(for: peer) : line
    }

    var info: SuperDropQuestionInfo {
        var info = SuperDropQuestionInfo(transferID: transferID, peer: peer.string, sender: senderLine, offer: offer)
        info.trusted = trusted
        info.lookalike = lookalike
        return info
    }
}

/// Receiving without a window (NB2's rules, the same Core session): the line comes up, the sender's question is held until the person
/// answers (a notification, the menu bar menu), then the file is written under a hidden staging name, checked, landed on the first free
/// name in Downloads and quarantined. **No data frame before Accept** is the Core machine's rule, not ours.
///
/// `acceptsNew` is what the hand-over turns off when the app is running: a line already open (a question, an accepted transfer) goes on to
/// its end — an NWListener that is cancelled does not close the connections it already accepted.
@MainActor
final class HelperReceiver {
    private(set) var incoming: [HelperIncoming] = []
    private(set) var handshakes = 0
    private(set) var refused: [String] = []
    /// NB7: questions refused before any card or notification (counted for the test state only).
    private(set) var blockedRefusals = 0
    private(set) var limitedRefusals = 0
    private(set) var answerLog: [(transferID: String, via: String, outcome: String)] = []
    var acceptsNew = false
    /// NB9 (§16): what this Mac shows on the network it is on now, for the sessions' queues (the helper looks at the network itself, with the same Core code as the app).
    private nonisolated static let live = Mutex<SuperDropVisibility>(.nobody)
    nonisolated static var currentMode: SuperDropVisibility { live.withLock { $0 } }
    static func setMode(_ mode: SuperDropVisibility) { live.withLock { $0 = mode } }
    /// NB9 (§16.7): a question from a computer the person accepts without asking was answered at once; the controller posts "Receiving …" for it.
    var onAutoAccepted: (HelperIncoming) -> Void = { _ in }
    private(set) var autoAccepted = 0
    /// NB9 (§16.6): the folder the person chose for received files, read from the app's setting (the helper never writes it).
    let receiveStore: SuperDropReceiveStore
    private(set) var receiveFallbacks = 0

    var onChange: () -> Void = {}
    /// A question left `open` without an answer from the person, or a file was saved, or an accepted one did not make it.
    var onOutcome: (HelperIncoming, SuperDropOutcome, [URL]) -> Void = { _, _, _ in }

    private let environment: AppEnvironment
    private let ops: FileOperations
    private let gate = IncomingGate()
    private var tls: SuperDropTLS?
    private var me: (name: String, os: SuperDropOS)?
    private var models: [ObjectIdentifier: HelperIncoming] = [:]
    /// NB6: the transfers this helper holds while it waits for the sender to come back (§13.4). For an id it does not hold it answers `later`: the app may hold it.
    let book = SuperDropReceiveBook()
    /// NB7: the app's trusted / blocked lists, **read only** (the helper never writes them), and the stranger limits (§14.10).
    let trustStore: SuperDropTrustStore
    let admitter: SuperDropAdmitter

    init(environment: AppEnvironment, ops: FileOperations) {
        book.answerUnknownAsLater()
        self.environment = environment
        self.ops = ops
        trustStore = SuperDropTrustStore(settings: SettingsStore(userData: environment.userData), readOnly: true)
        admitter = SuperDropAdmitter(store: trustStore, mode: { HelperReceiver.currentMode })
        receiveStore = SuperDropReceiveStore(settings: SettingsStore(userData: environment.userData), readOnly: true)
    }

    /// Where files go now: the chosen folder, else Downloads (looked at again for every transfer, §16.6).
    func destinationFolder() -> URL {
        let resolution = receiveStore.resolve(environment: environment)
        if resolution.unusable != nil { receiveFallbacks += 1 }
        return resolution.folder
    }

    func configure(tls: SuperDropTLS?, name: String, os: SuperDropOS) {
        self.tls = tls
        me = (name, os)
    }

    /// NB10: the name the person chose in the app; what the next line's hello says (a line already open keeps what it said).
    func rename(_ name: String) { me = (name, me?.os ?? .mac) }

    var liveLines: Int { gate.live }
    var open: [HelperIncoming] { incoming.filter(\.needsAnswer) }
    var receiving: [HelperIncoming] { incoming.filter { $0.state == .receiving } }

    func listenerParameters() -> NWParameters {
        guard let tls else { return NWParameters.tcp }
        return tls.parameters(expecting: nil) { [weak self] reason in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.refused.append(reason) } }
        }
    }

    func accept(connection: NWConnection) {
        guard acceptsNew, tls != nil, let me, gate.enter() else {
            connection.cancel()
            return
        }
        let destination = destinationFolder()
        let line = SuperDropLine(connection: connection, queue: DispatchQueue(label: "app.superexplorer.superdrop.helper.receive"))
        let forced = environment.superDropFreeBytes
        let forcedMax = environment.superDropMaxFileBytes
        let answer = Double(environment.superDropAnswerTimeoutMilliseconds ?? SuperDropReceiving.answerSeconds * 1000) / 1000
        let session = SuperDropReceiverSession(
            line: line, helloName: me.name, os: me.os.token, destination: destination, ops: ops,
            freeBytes: { forced ?? SuperDropReceiving.freeBytes(in: destination) },
            maxFileSize: { forcedMax ?? SuperDropReceiving.maxFileSize(in: destination) }, rules: SuperDropNameRules(system: environment.superDropReceiverRules ?? .mac),
            answerSeconds: answer)
        session.book = book
        let trustStore = self.trustStore
        session.mayResume = { peer in SuperDropVisibilityGate.allows(HelperReceiver.currentMode, peer: peer, trust: trustStore.book()) }
        let gate = self.gate
        let key = ObjectIdentifier(session)
        let admitter = self.admitter
        // NB12 (§19.5): a typed address is answered before the hello with the same blocked / hidden refusals
        session.admitCaller = { [weak self] peer in
            switch admitter.peek(peer) {
            case .show: return .show
            case .blocked:
                Self.onMain { self?.blockedRefusals += 1 }
                return .blocked
            case .limited(let wait): return .limited(waitSeconds: wait)
            }
        }
        session.onQuestion = { [weak self] question in
            switch admitter.admit(question.peer) {
            case .blocked:
                Self.onMain { self?.blockedRefusals += 1 }
                return .blocked
            case .limited(let wait):
                Self.onMain { self?.limitedRefusals += 1 }
                return .limited(waitSeconds: wait)
            case .show: break
            }
            guard gate.ask(question.peer, key: key) else { return .busy }  // one question at a time from one sender (rule book §9.6)
            Self.onMain { self?.question(question, session: session) }
            return .show
        }
        session.onAccepted = { gate.answered(peer: session.peerID, key: key) }
        session.onBytes = { [weak self] bytes in Self.onMain { self?.received(bytes, session: session) } }
        session.onResumed = { [weak self] held, _ in Self.onMain { self?.resumed(held, session: session) } }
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
        let model = HelperIncoming(question: question, session: session)
        let trust = trustStore.book()
        model.trusted = trust.isTrusted(question.peer)
        model.lookalike = trust.lookalike(of: question.peer, name: model.peerName).map { SuperDropNotificationText.oneLine($0.name) } ?? ""
        models[ObjectIdentifier(session)] = model
        incoming.append(model)
        if incoming.count > 24 { incoming.removeAll { !$0.needsAnswer && $0.state != .receiving && incoming.count > 24 } }
        // NB9 (§16.7): a computer the person accepts without asking, proved by TLS to be that ID: answered at once, no question, a notification instead
        if SuperDropAutoAccept.applies(to: question.peer, trust: trust), question.hasRoom, question.tooLargeLimit == nil,
            answer(transferID: model.transferID, peer: model.peer.string, .accept, via: .automatic)
        {
            autoAccepted += 1
            onAutoAccepted(model)
        }
        onChange()
    }

    /// The one resolver: the first thing that leaves `open` wins (`SuperDropQuestionState`), every later one is ignored.
    @discardableResult
    func answer(transferID: String, peer: String?, _ answer: SuperDropAnswer, via route: SuperDropAnswerRoute) -> Bool {
        guard let model = incoming.last(where: { $0.transferID == transferID && (peer == nil || $0.peer.string == peer) }) else { return false }
        guard model.state == .asking, model.questionState.answer(answer, via: route) else { return false }
        answerLog.append((model.transferID, route.rawValue, answer.rawValue))
        switch answer {
        case .accept:
            model.state = .receiving
            model.session.accept()
        case .decline: model.session.decline()
        }
        onChange()
        return true
    }

    /// "Cancel" in the "Receiving …" notification.
    @discardableResult
    func cancelReceiving(transferID: String, peer: String?) -> Bool {
        guard let model = incoming.last(where: { $0.transferID == transferID && (peer == nil || $0.peer.string == peer) }), model.state == .receiving else { return false }
        model.session.cancel()
        return true
    }

    /// A sender came back for a transfer this helper holds: it goes on without a question (§13.4 rule 1).
    private func resumed(_ held: SuperDropHeld, session: SuperDropReceiverSession) {
        let question = SuperDropReceiverSession.Question(
            offer: held.offer, peer: held.peer, peerName: held.saved.peerName, peerOS: SuperDropOS(token: held.saved.peerOS), hasRoom: true, tooLargeLimit: nil)
        let model = HelperIncoming(question: question, session: session)
        model.state = HelperIncoming.State.receiving
        _ = model.questionState.answer(.accept, via: .test)
        models[ObjectIdentifier(session)] = model
        incoming.append(model)
        onChange()
    }

    private func received(_ bytes: Int64, session: SuperDropReceiverSession) {
        models[ObjectIdentifier(session)]?.bytes = bytes
    }

    private func ended(session: SuperDropReceiverSession, outcome: SuperDropOutcome, files: [URL]) {
        guard let model = models.removeValue(forKey: ObjectIdentifier(session)) else { return }
        let sender = model.peerName
        if model.hasRoom {
            let expired = outcome == .noAnswer
            if model.questionState.phase == .open {
                _ = expired ? model.questionState.expire() : model.questionState.withdraw()
                answerLog.append((model.transferID, "system", expired ? "expired" : "withdrawn"))
            }
        }
        switch outcome {
        case .done:
            model.state = .saved
            model.savedPath = files.first?.path
            model.savedCount = files.count
            model.quarantined = files.first.map { SuperDropQuarantine.attribute(of: $0) != nil } ?? false
        case .declined: model.state = .declined
        case .noAnswer: model.state = .timedOut
        case .noSpace:
            model.state = .failed
            model.reason = String(localized: "There isn’t enough space on this Mac.")
        case .tooLarge:
            model.state = .failed
            model.reason = String(localized: "A file is bigger than this Mac’s disk can hold.")
        case .busy, .limited, .pairingOnly, .senderGaveUp, .cancelledByPeer:
            model.state = .cancelled
            model.reason = String(localized: "“\(sender)” cancelled.")
        case .cancelledByUser: model.state = .cancelled
        case .paused, .notOurs: model.state = .paused
        case .peerForgot: model.state = .cancelled
        case .failed:
            model.state = .failed
            model.reason = String(localized: "Something went wrong.")
        }
        onOutcome(model, outcome, files)
        onChange()
    }

    /// The switch went off: every line is closed (an accepted transfer is cancelled; nothing half-written stays).
    func cancelEverything() {
        acceptsNew = false
        for model in incoming where model.state == .asking || model.state == .receiving {
            if model.state == .receiving { model.session.cancel() } else { model.session.decline() }
        }
    }
}
