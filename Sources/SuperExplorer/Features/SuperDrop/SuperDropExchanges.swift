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
        /// NB6: the line broke and the transfer waits for the sender (rule book §13); `noContact` after 24 hours without contact.
        case paused, noContact
    }

    let transferID: String
    let from: SuperDropPerson
    let offer: SuperDropOffer
    /// False: the file does not fit. The sender has been told; the card says so and has no Accept.
    let hasRoom: Bool
    /// Not nil: a file of the transfer is bigger than this Mac's volume can hold (the most a file may be there). The card says so and has no Accept (NB5).
    let tooLargeLimit: Int64?
    /// NB7: the sender speaks pairing (its code will come unless this computer trusts it) and when the question arrived.
    let peerPairs: Bool
    let asked = Date()
    /// NB16 (§23.6): the question came sealed through other computers: its message number (hex). There is no line yet, so no session.
    fileprivate(set) var passedOn: String?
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
    /// The line that carries the transfer now; `nil` while it is paused with no line (and for a transfer found again at launch).
    @ObservationIgnored fileprivate(set) var session: SuperDropReceiverSession?
    /// The last time the sender was heard from (NB6: the 24 hours count from here).
    @ObservationIgnored fileprivate(set) var contact = Date()
    @ObservationIgnored fileprivate(set) var transfer: Transfer?
    @ObservationIgnored fileprivate var lastBytes: Int64 = 0
    @ObservationIgnored fileprivate var lastFiles = 0
    @ObservationIgnored fileprivate var awake: (any NSObjectProtocol)?

    init(
        from: SuperDropPerson, offer: SuperDropOffer, hasRoom: Bool, session: SuperDropReceiverSession, tooLargeLimit: Int64? = nil,
        computerName: String = "", peerPairs: Bool = false
    ) {
        self.peerPairs = peerPairs
        self.from = from
        self.offer = offer
        self.hasRoom = hasRoom
        self.tooLargeLimit = tooLargeLimit
        self.computerName = computerName
        self.session = session
        transferID = offer.id
        questionState = SuperDropQuestionState(hasRoom: hasRoom)
    }

    /// NB16 (§23.6): a question that arrived sealed over Bluetooth. It is judged by the same admitter before this exists; Accept answers (sealed) instead of starting a line.
    init(passedOn number: String, from: SuperDropPerson, offer: SuperDropOffer, hasRoom: Bool, computerName: String) {
        passedOn = number
        self.from = from
        self.offer = offer
        self.hasRoom = hasRoom
        tooLargeLimit = nil
        peerPairs = false
        self.computerName = computerName
        session = nil
        transferID = offer.id
        questionState = SuperDropQuestionState(hasRoom: hasRoom)
    }

    /// A transfer the app found again at launch (NB6): it was agreed with the person long ago, so its question is answered.
    init(restored held: SuperDropHeld, computerName: String) {
        let saved = held.saved
        from = SuperDropPerson(
            id: held.peer, name: saved.peerName.isEmpty ? SuperDropName.fallback(for: held.peer) : saved.peerName, os: SuperDropOS(token: saved.peerOS))
        offer = held.offer
        hasRoom = true
        tooLargeLimit = nil
        peerPairs = false
        self.computerName = computerName
        session = nil
        transferID = held.offer.id
        var question = SuperDropQuestionState(hasRoom: true)
        _ = question.answer(.accept, via: .card)
        questionState = question
        state = .paused
        contact = Date(timeIntervalSince1970: held.progress.contact)
    }

    /// NB9: this Mac is hidden from the sender, so the paused transfer waits for the visibility, not only for the sender (set by `SuperDropExchanges.refreshHiddenPauses`).
    var hiddenFromSender = false

    /// The words under the sender's node on the map while the transfer waits (NB6).
    var pausedText: String? {
        switch state {
        case .paused where hiddenFromSender: String(localized: "Paused — this Mac is hidden. Waiting until it is visible to \(from.name)")
        case .paused: String(localized: "Paused — waiting for \(from.name)")
        case .noContact: String(localized: "No contact with \(from.name) for 24 hours")
        default: nil
        }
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

    /// The bar never goes back: what a break loses in flight is sent again, the bar stays where it was (NB6).
    fileprivate func setBytes(_ value: Int64) { bytes = max(bytes, value) }
    fileprivate func setNames(_ report: SuperDropNamesReport?) { names = report }
    fileprivate func setFile(_ path: String, done: Int) {
        current = path
        filesDone = max(filesDone, done)
    }
    fileprivate func setState(_ new: State, contact: Date? = nil) {
        state = new
        if let contact { self.contact = contact }
    }
    fileprivate func attach(_ session: SuperDropReceiverSession?) { self.session = session }
    fileprivate func resolve(_ change: (inout SuperDropQuestionState) -> Bool) -> Bool { change(&questionState) }
    fileprivate func finish(_ new: State, reason: String? = nil, saved: [URL] = [], quarantined: Bool = false) {
        state = new
        self.reason = reason
        savedPaths = saved.map(\.path)
        savedPath = saved.first?.path
        self.quarantined = quarantined
        // NB11 (§18.4): the history keeps how it ended (paths and words only)
        let outcome: SuperDropHistoryEntry.Outcome
        switch new {
        case .saved: outcome = .received
        case .declined: outcome = .declined
        case .timedOut: outcome = .noAnswer
        case .cancelled: outcome = .cancelled
        case .failed: outcome = .failed
        default: return
        }
        let names = new == .saved && !saved.isEmpty ? saved.map(\.lastPathComponent) : offer.items.map(\.name)
        SuperDropHistory.shared.record(
            SuperDropHistoryEntry(
                id: transferID, date: Date(), direction: .received, outcome: outcome, peerID: from.id.string, peerName: from.name, names: names,
                size: offer.size, reason: self.reason, paths: saved.map(\.path)))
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
        /// NB6: the line broke and the transfer waits for the receiver (rule book §13); `noContact` after 24 hours without contact.
        case paused, noContact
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
    /// NB6: what the transfer needs to go on (written down for a restart), the last time the other computer was heard from, and when to try again.
    @ObservationIgnored fileprivate var record: SuperDropOutgoingRecord?
    @ObservationIgnored fileprivate(set) var contact = Date()
    @ObservationIgnored fileprivate var attempt = 0
    @ObservationIgnored fileprivate var lastAttempt: Date?
    @ObservationIgnored fileprivate var nextAttempt = Date()
    @ObservationIgnored fileprivate var lastSeen: String?
    /// NB8 (§15): how many lines carry the transfer and the road of the best of them (nil: it cannot be told). The map and the row say it.
    private(set) var lines = 1
    private(set) var road: SuperDropRoadKind?
    @ObservationIgnored fileprivate var peakLines = 1
    @ObservationIgnored fileprivate var chosenRoad: SuperDropRoadKind?
    @ObservationIgnored fileprivate var probing = false
    /// NB16: this send asked through other computers (§23.6).
    fileprivate(set) var passedOn = false

    init(to: SuperDropPerson, sources: [URL], sequence: Int) {
        self.to = to
        self.sources = sources
        self.sequence = sequence
        name = sources.count == 1 ? sources[0].lastPathComponent : Formatting.itemCount(sources.count)
    }

    var isActive: Bool { state == .preparing || state == .queued || state == .waiting || state == .sending || isPaused }
    var isPaused: Bool { state == .paused || state == .noContact }

    /// The words under the computer's node on the map.
    var statusText: String {
        switch state {
        case .preparing: String(localized: "Preparing…")
        case .queued: TransferText.waitingForEarlierSend
        case .waiting: String(localized: "Waiting for \(to.name)…")
        case .declined: String(localized: "Declined")
        case .noAnswer: String(localized: "No answer")
        case .sending:
            sendingText
        case .sent: String(localized: "Sent")
        case .cancelled: reason ?? String(localized: "Cancelled")
        case .failed: reason ?? String(localized: "Couldn’t send")
        case .paused: String(localized: "Paused — waiting for \(to.name)")
        case .noContact: String(localized: "No contact with \(to.name) for 24 hours")
        }
    }

    /// "Sending… 42 % · 118 MB/s over Cable" (NB8, §15.1): the same speed line the transfers row shows, so the map says how fast and over which road too.
    private var sendingText: String {
        let percent = size > 0 ? String(localized: "Sending… \(min(100, Int(Double(bytes) / Double(size) * 100))) %") : String(localized: "Sending…")
        guard let speed = transfer?.speed, !speed.isEmpty else { return percent }
        return percent + " · " + speed
    }

    fileprivate func set(_ new: State, reason: String? = nil) {
        state = new
        self.reason = reason
        // NB11 (§18.4): the history keeps how it ended (paths and words only); a transfer that is still going is not in it
        let outcome: SuperDropHistoryEntry.Outcome
        switch new {
        case .sent: outcome = .sent
        case .declined: outcome = .declined
        case .noAnswer: outcome = .noAnswer
        case .cancelled: outcome = .cancelled
        case .failed: outcome = .failed
        default: return
        }
        SuperDropHistory.shared.record(
            SuperDropHistoryEntry(
                id: transferID.isEmpty ? id.uuidString.lowercased() : transferID, date: Date(), direction: .sent, outcome: outcome,
                peerID: to.id.string, peerName: to.name, names: sources.map(\.lastPathComponent), size: size, reason: reason,
                paths: sources.map(\.path)))
    }
    fileprivate func setNames(_ report: SuperDropNamesReport?) { names = report }
    fileprivate func setLines(_ count: Int, road: SuperDropRoadKind?) {
        lines = count
        self.road = road
        peakLines = max(peakLines, count)
    }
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
    fileprivate func setBytes(_ value: Int64) { bytes = max(bytes, value) }
    fileprivate func setFile(_ path: String, done: Int) {
        current = path
        filesDone = max(filesDone, done)
    }
    /// A transfer found again at launch (NB6).
    fileprivate func setRestored(_ offer: SuperDropOffer, manifest: SuperDropManifest, record: SuperDropOutgoingRecord) {
        setOffer(offer, manifest: manifest)
        self.record = record
        contact = Date(timeIntervalSince1970: record.contact)
        started = true
        state = .paused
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
    /// NB9: how many questions "Accept without asking" took in (no card was made for them).
    private(set) var autoAccepted = 0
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
    // NB7: the pairings (rule book §14), by the session that carries them
    @ObservationIgnored private var receiverPairings: [ObjectIdentifier: SuperDropPairingModel] = [:]
    @ObservationIgnored private var senderPairings: [ObjectIdentifier: SuperDropPairingModel] = [:]
    @ObservationIgnored private var pairingLines: [UUID: SuperDropPairingSession] = [:]

    // NB6: a broken line continues where it stopped (rule book §13)
    /// Tests only (`superdrop.test.cut-line`): the "network" is down, no line comes up in either direction until `restore-line`.
    private(set) var lineCut = false
    /// How many times a held transfer was taken up again by a new line (receiver) and how many new lines the sender made for one (test state).
    private(set) var resumes = 0
    private(set) var reconnects = 0
    private(set) var quitPauses = 0
    @ObservationIgnored private var quitting = false
    @ObservationIgnored private var outgoingFiles: SuperDropOutgoingFiles?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var resumeObservers: [any NSObjectProtocol] = []
    @ObservationIgnored private var restoredOutgoing = false
    /// A network change was heard (the path monitor, or a test): paused sends try again soon.
    static let networkChanged = Notification.Name("SuperDropExchanges.networkChanged")

    /// After this long without contact a paused transfer asks the person (24 hours; tests shorten it).
    private var contactLimit: TimeInterval {
        AppServices.shared.environment.superDropContactLimitMilliseconds.map { Double($0) / 1000 } ?? SuperDropResume.contactLimit
    }

    private init() {}

    func configure(tls: SuperDropTLS?, me: SuperDropService.Me?) {
        self.tls = tls
        self.me = me
        if tls != nil { startResume() }
    }

    /// NB10: this Mac's name changed (Settings ▸ Super Drop ▸ Name): every line made from now on says the new one.
    func meChanged(_ me: SuperDropService.Me) { self.me = me }

    /// The parameters of the listener (rule book §8): TLS 1.3 with a certificate on both sides; the sender's ID is learned there.
    func listenerParameters() -> NWParameters {
        guard let tls else { return NWParameters.tcp }
        return tls.parameters(expecting: nil) { [weak self] reason in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.refused.append(reason) } }
        }
    }

    var asking: [SuperDropIncoming] { incoming.filter(\.isOpen) }

    /// A transfer this Mac is receiving from `id` that waits for it (NB6): the map says so under that computer.
    func heldIncoming(for id: SuperDropID) -> SuperDropIncoming? { incoming.first { $0.from.id == id && ($0.state == .paused || $0.state == .noContact) } }

    // MARK: the destination

    /// Where files go: the folder the person chose in Settings (NB9, §16.6), else Downloads (under e2e the fixture home's). A chosen folder that cannot be used is Downloads.
    static func downloads() -> URL { SuperDropReceiveCenter.shared.folder() }

    nonisolated static func freeBytes(in folder: URL) -> Int64? { SuperDropReceiving.freeBytes(in: folder) }

    // MARK: receiving

    /// A connection came in on the listener: take it (the handshake runs), or close it at once when four are open.
    func accept(connection: NWConnection) {
        guard tls != nil, let me, !lineCut, gate.enter() else {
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
        session.book = AppServices.shared.superDropBook
        if let lines = environment.superDropLines { session.maxLines = lines }
        let gate = self.gate
        let key = ObjectIdentifier(session)
        // NB7 (rule book §14): blocked and too-frequent computers are refused before any card; nothing of them reaches the person
        let trust = SuperDropTrust.shared
        let admitter = trust.admitter
        let trustStore = trust.store
        session.me = me.id
        session.pairingSeconds = Double(environment.superDropPairingMilliseconds ?? SuperDropPairCode.timeoutSeconds * 1000) / 1000
        session.wantsPairing = { peer in
            let book = trustStore.book()
            return !book.isTrusted(peer) && !book.isBlocked(peer)
        }
        session.onPairingRequest = { peer, _ in
            switch admitter.admit(peer) {
            case .show: return .show
            case .blocked:
                Self.onMain { trust.refused(.blocked) }
                return .blocked
            case .limited(let wait):
                Self.onMain { trust.refused(.limited(waitSeconds: wait)) }
                return .limited(waitSeconds: wait)
            }
        }
        // NB12 (§19.5): a typed address is answered before this Mac says who it is, with the same refusals a question gets (blocked, hidden, not shown): no hello, no card
        session.admitCaller = { peer in
            switch admitter.peek(peer) {
            case .show: return .show
            case .blocked:
                Self.onMain { trust.refused(.blocked) }
                return .blocked
            case .limited(let wait): return .limited(waitSeconds: wait)
            }
        }
        SuperDropBluetoothCenter.install(on: session, trust: trustStore)  // NB13 (§20.3–§20.4): the Bluetooth members of a hello, signal lines, `near`
        session.onPeerKey = { id, key in Self.onMain { SuperDropTrust.shared.noteKey(id, key: key) } }
        session.onPairStarted = { [weak self] alone, name, os in Self.onMain { self?.receiverPairingStarted(session, alone: alone, name: name, os: os) } }
        session.onPairCode = { [weak self] code in Self.onMain { self?.receiverPairingCode(session, code: code) } }
        session.onPairResult = { [weak self] result, _ in Self.onMain { self?.receiverPairingResult(session, result: result) } }
        session.onQuestion = { [weak self] question in
            let admission = admitter.admit(question.peer)
            switch admission {
            case .blocked:
                Self.onMain { trust.refused(admission) }
                return .blocked
            case .limited(let wait):
                Self.onMain { trust.refused(admission) }
                return .limited(waitSeconds: wait)
            case .show: break
            }
            // one question at a time from one sender (rule book §9.6)
            guard gate.ask(question.peer, key: key) else { return .busy }
            Self.onMain { self?.question(question, session: session) }
            return .show
        }
        // the question is answered: the same sender may ask the next one while this transfer runs (rule book §9.6)
        session.onAccepted = { gate.answered(peer: session.peerID, key: key) }
        // NB9 (§16.4): a paused transfer is taken up again only while this Mac shows itself to that computer; until then it waits ("Paused — waiting…")
        session.mayResume = { peer in SuperDropVisibilityGate.allows(SuperDropVisibilityCenter.currentMode, peer: peer, trust: trustStore.book()) }
        session.onResumed = { [weak self] held, reconciled in Self.onMain { self?.resumed(held, reconciled, session: session) } }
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
        SuperDropTrust.shared.noteName(question.peer, name: name)
        let model = SuperDropIncoming(
            from: SuperDropPerson(id: question.peer, name: name, os: question.peerOS), offer: question.offer, hasRoom: question.hasRoom,
            session: session, tooLargeLimit: question.tooLargeLimit, computerName: me?.name ?? "", peerPairs: question.peerPairs)
        models[ObjectIdentifier(session)] = model
        incoming.append(model)
        if incoming.count > 24 { incoming.removeAll { !$0.isOpen && $0.state != .receiving && $0.state != .paused && $0.state != .noContact && incoming.count > 24 } }
        // NB9 (§16.7): "Accept without asking" — only for the ID the TLS handshake proved (`question.peer`), never for a name, and only while every other check says yes:
        // no room or a file the disk cannot hold is still the card's "can't accept". The notification says what is coming; the TR1 row is the usual one.
        // NB16 (§23.8): the person already said yes to this very question through a sealed answer; its one-time ticket opens it here without a second card
        let ticketed =
            question.hasRoom && question.tooLargeLimit == nil
            && SuperDropPassOnCenter.shared.spendTicket(question.offer.ticket, sender: question.peer, items: UInt32(clamping: question.offer.top), bytes: UInt64(max(0, question.offer.size)))
        if ticketed || (SuperDropAutoAccept.applies(to: question.peer, trust: SuperDropTrust.shared.book) && question.hasRoom && question.tooLargeLimit == nil) {
            autoAccepted += ticketed ? 0 : 1
            if answer(model, .accept, via: .automatic) { SuperDropNotifications.shared.announceReceiving(model) }
            return
        }
        questionsShown += 1
        questionsChanged()
        if !NSApp.isActive {
            attentionRequests += 1
            NSApp.requestUserAttention(.informationalRequest)
        }
    }

    func questionsChanged() {
        var cards: [any TransferQuestionCard] = incoming.filter(\.isOpen)
        cards += SuperDropTrust.shared.requests as [any TransferQuestionCard]
        cards += SuperDropShareCenter.shared.sessions.filter { $0.isActive && !$0.dismissed } as [any TransferQuestionCard]  // NB14: a Wi-Fi share waiting for a press
        TransferCenter.shared.questions = cards
        let trust = SuperDropTrust.shared
        var waiting = false
        var open: [SuperDropQuestionInfo] = []
        for model in incoming where model.needsAnswer {
            var info = SuperDropQuestionInfo(transferID: model.transferID, peer: model.from.id.string, sender: Self.senderLine(model), offer: model.offer)
            info.trusted = trust.isTrusted(model.from.id)
            info.lookalike = trust.lookalike(of: model.from.id, name: model.from.name).map { SuperDropNotificationText.oneLine($0) } ?? ""
            if !info.trusted, let pairing = trust.pairing(with: model.from.id), pairing.isActive, let code = pairing.code { info.code = code }
            // a notification is made once, so it waits (a moment) for the code the other computer's pairing brings (§14.4)
            if model.peerPairs, !info.trusted, info.code.isEmpty, Date().timeIntervalSince(model.asked) < Self.codeWait {
                waiting = true
                continue
            }
            open.append(info)
        }
        for presenter in presenters { presenter.questionsDidChange(open: open) }
        if waiting && !codeRecheck {
            codeRecheck = true
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.codeWait + 0.05) { [weak self] in
                MainActor.assumeIsolated {
                    self?.codeRecheck = false
                    self?.questionsChanged()
                }
            }
        }
    }

    /// How long a notification waits for the code before it is made without one (the card shows it the moment it is known).
    static let codeWait: TimeInterval = 1.5
    @ObservationIgnored private var codeRecheck = false

    // MARK: pairings (NB7, rule book §14)

    private func receiverPairingStarted(_ session: SuperDropReceiverSession, alone: Bool, name: String, os: SuperDropOS) {
        guard let id = session.peerID else { return }
        let person = SuperDropPerson(id: id, name: name.isEmpty ? SuperDropName.fallback(for: id) : name, os: os)
        SuperDropTrust.shared.noteName(id, name: person.name)
        let model = SuperDropTrust.shared.begin(
            peer: person, alone: alone, incoming: true, press: { [weak session] ok in session?.pairingPress(ok) },
            cancelLine: { [weak session] in session?.cancelPairing() })
        receiverPairings[ObjectIdentifier(session)] = model
        if alone {
            questionsShown += 1
            if !NSApp.isActive {
                attentionRequests += 1
                NSApp.requestUserAttention(.informationalRequest)
            }
        }
    }

    private func receiverPairingCode(_ session: SuperDropReceiverSession, code: String) {
        guard let model = receiverPairings[ObjectIdentifier(session)] else { return }
        SuperDropTrust.shared.code(code, model: model)
    }

    private func receiverPairingResult(_ session: SuperDropReceiverSession, result: SuperDropPairingResult) {
        guard let model = receiverPairings.removeValue(forKey: ObjectIdentifier(session)) else { return }
        SuperDropTrust.shared.finished(result, model: model)
    }

    private func senderPairing(_ session: SuperDropSenderSession, model: SuperDropOutgoing) -> SuperDropPairingModel {
        if let found = senderPairings[ObjectIdentifier(session)] { return found }
        let made = SuperDropTrust.shared.begin(
            peer: model.to, alone: false, incoming: false, press: { [weak session] ok in session?.pairingPress(ok) },
            cancelLine: { [weak session] in session?.cancelPairing() })
        senderPairings[ObjectIdentifier(session)] = made
        return made
    }

    /// NB13 (§20.4): a signal line to `peer` — its hello carries the Bluetooth members, no offer ever follows. nil while Super Drop's line is not up.
    func makeSignalSession(peer: SuperDropID, endpoint: NWEndpoint, signal: SuperDropHelloSignal, near: SuperDropMessage?) -> SuperDropSignalSession? {
        guard let tls, let me, !lineCut else { return nil }
        return SuperDropSignalSession(peer: peer, endpoint: endpoint, tls: tls, helloName: me.name, os: me.os.token, signal: signal, near: near)
    }

    /// Node menu ▸ Trust…: a line that only pairs (§14.6).
    func startPairing(with peer: SuperDropPeer, endpoint: NWEndpoint?) {
        guard let tls, let me else { return }
        let person = SuperDropPerson(id: peer.id, name: peer.hello.name, os: peer.hello.os)
        let trust = SuperDropTrust.shared
        if let running = trust.pairing(with: person.id), running.isActive { return }
        let id = UUID()
        guard let endpoint else {
            let model = trust.begin(peer: person, alone: true, incoming: false, press: { _ in }, cancelLine: {})
            trust.finished(.failed, model: model)
            return
        }
        let seconds = Double(AppServices.shared.environment.superDropPairingMilliseconds ?? SuperDropPairCode.timeoutSeconds * 1000) / 1000
        let line = SuperDropPairingSession(me: me.id, peer: person.id, endpoint: endpoint, tls: tls, helloName: me.name, os: me.os.token, pairingSeconds: seconds)
        let model = trust.begin(peer: person, alone: true, incoming: false, press: { [weak line] ok in line?.press(ok) }, cancelLine: { [weak line] in line?.cancel() })
        pairingLines[id] = line
        line.onPeerKey = { id, key in Self.onMain { trust.noteKey(id, key: key) } }
        line.onCode = { code in Self.onMain { trust.code(code, model: model) } }
        line.onResult = { result in Self.onMain { trust.finished(result, model: model) } }
        line.onEnd = { [weak self] outcome in
            Self.onMain {
                self?.pairingLines[id] = nil
                trust.lineEnded(outcome, model: model)
            }
        }
        line.start()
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
        if let number = model.passedOn {
            answerPassedOn(model, number: number, answer)
            questionsChanged()
            return true
        }
        switch answer {
        case .accept: begin(model)
        case .decline: model.session?.decline()
        }
        questionsChanged()
        return true
    }

    private func begin(_ model: SuperDropIncoming) {
        let transfer = makeReceiveRow(model)
        model.transfer = transfer
        model.awake = Self.stayAwake(String(localized: "Receiving files with Super Drop"))
        awakeStarted += 1
        model.finish(.receiving)
        model.session?.accept()
    }

    /// The transfers row of a receiving transfer: Cancel stops it (also while it is paused: the sender hears at its next contact), ⌘Q puts it away (NB6).
    private func makeReceiveRow(_ model: SuperDropIncoming) -> Transfer {
        let title = TransferText.receiveTitle(items: model.offer.itemCount, computer: model.from.name)
        let one = model.offer.isOneFile
        let transfer = TransferCenter.shared.beginNetwork(
            kind: .receive, title: one ? TransferText.receiveTitle(file: model.displayName, computer: model.from.name) : title,
            total: model.offer.size, window: nil)
        transfer.tracker.setTotals(bytes: model.offer.size, files: model.offer.count)
        transfer.tracker.setCurrent(model.displayName)
        _ = transfer.tracker.onCancel { [weak self, weak model] in
            Task { @MainActor in if let self, let model { self.cancel(model) } }
        }
        transfer.onTryAgain = { [weak self, weak model] in if let self, let model { self.tryAgain(model) } }
        transfer.onRemove = { [weak self, weak model] in if let self, let model { self.cancel(model) } }
        transfer.onQuit = { [weak self, weak model] in
            guard let self, let model else { return false }
            return self.pauseForQuit(model)
        }
        if let names = model.names { Self.showNames(names, computer: model.computerName, on: transfer) }
        return transfer
    }

    /// Cancel a receiving transfer: a running one tells the sender, a paused one is removed here (what arrived goes with it) and the sender hears at its next contact.
    func cancel(_ model: SuperDropIncoming) {
        switch model.state {
        case .receiving:
            model.session?.cancel()
        case .paused, .noContact:
            removeHeld(model, state: .cancelled)
        default: break
        }
    }

    /// "Cancel" in the notification of a transfer that "Accept without asking" took in.
    @discardableResult
    func cancelReceiving(transferID: String, peer: String?) -> Bool {
        guard let model = incoming.last(where: { $0.transferID == transferID && (peer == nil || $0.from.id.string == peer) }), model.state == .receiving else { return false }
        cancel(model)
        return true
    }

    private func removeHeld(_ model: SuperDropIncoming, state: SuperDropIncoming.State) {
        let book = AppServices.shared.superDropBook
        if let held = book.held(id: model.transferID) { AppServices.shared.fileOperations.endReceive(held.holder) }
        book.remove(id: model.transferID)
        if let transfer = model.transfer {
            TransferCenter.shared.endNetwork(transfer)
            model.transfer = nil
        }
        model.finish(state, reason: nil)
        questionsChanged()
    }

    /// "Try again" after 24 hours without contact: wait for another 24 hours.
    func tryAgain(_ model: SuperDropIncoming) {
        guard model.state == .noContact else { return }
        let now = Date()
        let book = AppServices.shared.superDropBook
        book.update(id: model.transferID) { $0.contact = now.timeIntervalSince1970 }
        if let held = book.held(id: model.transferID) { _ = SuperDropResumeFiles.writeProgress(held.progress, in: held.holder.folder) }
        model.setState(.paused, contact: now)
        model.transfer?.pause = .waiting(computer: model.from.name)
    }

    /// ⌘Q: put the transfer away instead of cancelling it (§13.9). `true` = the transfer is dealt with, the quit does not cancel it.
    private func pauseForQuit(_ model: SuperDropIncoming) -> Bool {
        quitting = true
        quitPauses += 1
        if model.state == .receiving, let session = model.session {
            session.pause()  // its end comes back through `ended` as `.paused` and takes the row away
        } else if let transfer = model.transfer {
            TransferCenter.shared.endNetwork(transfer)
            model.transfer = nil
        }
        return true
    }

    /// A held transfer was taken up again by a new line (§13.4): no question, no click — the row is back to receiving.
    private func resumed(_ held: SuperDropHeld, _ reconciled: SuperDropReconciled, session: SuperDropReceiverSession) {
        resumes += 1
        let model = incoming.last { $0.transferID == held.saved.id && $0.from.id == held.peer } ?? restoredModel(held)
        models[ObjectIdentifier(session)] = model
        model.attach(session)
        model.setState(.receiving, contact: Date())
        if model.transfer == nil {
            let transfer = makeReceiveRow(model)
            transfer.tracker.add(bytes: reconciled.bytes)
            for _ in 0..<reconciled.filesDone { transfer.tracker.fileFinished() }
            model.transfer = transfer
            model.lastBytes = reconciled.bytes
            model.lastFiles = reconciled.filesDone
            model.setBytes(reconciled.bytes)
        }
        model.transfer?.pause = nil
        if model.awake == nil {
            model.awake = Self.stayAwake(String(localized: "Receiving files with Super Drop"))
            awakeStarted += 1
        }
        questionsChanged()
    }

    private func restoredModel(_ held: SuperDropHeld) -> SuperDropIncoming {
        let model = SuperDropIncoming(restored: held, computerName: me?.name ?? "")
        incoming.append(model)
        return model
    }

    /// At launch: the transfers a working folder holds (§13.5) are back as paused rows, waiting for their sender. Nothing is asked again.
    func restore(held: [SuperDropHeld]) {
        for one in held where !incoming.contains(where: { $0.transferID == one.saved.id }) {
            let model = restoredModel(one)
            let reconciled = SuperDropResumeFiles.reconcile(list: one.list, progress: one.progress, items: one.holder.items)
            let transfer = makeReceiveRow(model)
            transfer.tracker.add(bytes: reconciled.bytes)
            for _ in 0..<reconciled.filesDone { transfer.tracker.fileFinished() }
            model.lastBytes = reconciled.bytes
            model.lastFiles = reconciled.filesDone
            model.setBytes(reconciled.bytes)
            model.setFile("", done: reconciled.filesDone)
            transfer.pause = .waiting(computer: model.from.name)
            model.transfer = transfer
        }
        refreshHiddenPauses()
        questionsChanged()
    }

    /// The line of a receiving transfer broke after it was accepted and written down: the transfer waits (§13.3).
    private func paused(_ model: SuperDropIncoming) {
        model.attach(nil)
        let now = Date()
        model.setState(.paused, contact: now)
        if quitting {
            if let transfer = model.transfer {
                TransferCenter.shared.endNetwork(transfer)
                model.transfer = nil
            }
        } else {
            model.transfer?.pause = .waiting(computer: model.from.name)
        }
        refreshHiddenPauses()
    }

    /// NB9 (§16.4): a paused transfer whose sender cannot see this Mac says so, and goes back to "waiting for NAME" the moment it can.
    func refreshHiddenPauses() {
        let mode = SuperDropVisibilityCenter.currentMode
        let book = SuperDropTrust.shared.book
        for model in incoming where model.state == .paused {
            let hidden = !SuperDropVisibilityGate.allows(mode, peer: model.from.id, trust: book)
            if model.hiddenFromSender != hidden { model.hiddenFromSender = hidden }
            if let transfer = model.transfer {
                let wanted: Transfer.Pause = hidden ? .hidden(computer: model.from.name) : .waiting(computer: model.from.name)
                if transfer.pause != wanted { transfer.pause = wanted }
            }
        }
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
        SuperDropTrust.shared.noteLineOutcome("receiver: \(outcome)")
        // NB12 (§19.6): a hello with no version in common puts the other computer on this Mac's map as one that needs an update, with or without a card
        if case .failed(.version) = outcome, let theirs = session.peerID {
            SuperDropService.shared.flagIncompatible(theirs, versions: session.peerVersions, appVersion: session.peerAppVersion)
        }
        guard let model = models.removeValue(forKey: key) else { return }
        // another line carries the transfer now (the sender came back before this one noticed it was dead): nothing changes (§13.7)
        if outcome == .notOurs { return }
        SuperDropNotifications.shared.endReceiving(transferID: model.transferID, paused: outcome == .paused)
        if outcome == .paused {
            endAwake(model.awake)
            model.awake = nil
            if model.session === session { paused(model) }
            questionsChanged()
            return
        }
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
        case .busy, .limited, .pairingOnly, .senderGaveUp, .cancelledByPeer, .peerForgot: model.finish(.cancelled, reason: String(localized: "Cancelled by \(sender)"))
        case .cancelledByUser: model.finish(.cancelled)
        case .failed(let failure):
            model.finish(.failed, reason: Self.words(failure, computer: sender, file: model.displayName))
        case .paused, .notOurs: break  // handled above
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
            // NB15 (§22.5): a computer drawn from the helper's cache has no live endpoint yet. Nothing is sent to a cached computer: wait for the app's own
            // discovery to find it, and say so when it does not.
            if service.fromHelper.contains(peer.id) {
                model.prepare = Task { [weak self, weak model, weak service] in
                    let limit = Date().addingTimeInterval(SuperDropService.liveEndpointWaitSeconds)
                    while Date() < limit {
                        try? await Task.sleep(for: .milliseconds(200))
                        guard !Task.isCancelled, let self, let model, let service, model.state == .preparing else { return }
                        if let live = service.endpoint(of: peer.id) {
                            self.begin(model, files: files, person: person, endpoint: live)
                            return
                        }
                    }
                    guard let model, model.state == .preparing else { return }
                    model.set(.failed, reason: String(localized: "“\(person.name)” isn't answering right now."))
                }
                return
            }
            // NB16 (§23.8): the network found nothing: a sealed question through the computers in between, when this Mac may and has the key
            if case .passOn(let token, _) = SuperDropPassOnCenter.shared.route(to: person.id) {
                beginPassedOn(model, files: files, person: person, token: token)
                return
            }
            let lack = SuperDropPassOnCenter.shared.lastRoute == "not reached through anyone" ? String(localized: "\(person.name) can’t be reached.") : SuperDropPassOnText.cannotReach(person.name)
            model.set(.failed, reason: lack)
            return
        }
        begin(model, files: files, person: person, endpoint: endpoint)
    }

    // MARK: NB16 — asking a computer that is out of reach (§23.6)

    private func beginPassedOn(_ model: SuperDropOutgoing, files: [URL], person: SuperDropPerson, token: [UInt8]) {
        model.passedOn = true
        let flag = model.cancelFlag
        model.prepare = Task { [weak self, weak model] in
            let environment = AppServices.shared.environment
            let result = await Self.walk(files, flag: flag, hostile: environment.superDropHostileSender, standIn: environment.superDropReceiverRules == .windows)
            guard let self, let model, model.state == .preparing else { return }
            switch result {
            case .failure(let failure):
                if failure == .cancelled { model.set(.cancelled) } else { model.set(.failed, reason: Self.words(failure)) }
            case .success(let manifest):
                model.setOffer(manifest.offer(), manifest: manifest)
                guard SuperDropPassOnCenter.shared.sendQuestion(for: model, offer: manifest.offer(), token: token) else {
                    model.set(.failed, reason: SuperDropPassOnText.cannotReach(person.name))
                    return
                }
                model.set(.waiting)
            }
        }
    }

    /// The far computer said yes and a road to it is known: the files go over the ordinary line, with the ticket in the offer so it asks nothing twice.
    func passedOnAccepted(_ model: SuperDropOutgoing, endpoint: NWEndpoint, ticket: [UInt8]) {
        guard model.isActive, model.state == .waiting, var offer = model.offer else { return }
        offer.ticket = SuperDropSignal.hex(ticket)
        model.offer = offer
        model.endpoint = endpoint
        start(model)
    }

    func passedOnDeclined(_ model: SuperDropOutgoing) {
        guard model.isActive else { return }
        model.set(.declined)
    }

    func passedOnNoRoad(_ model: SuperDropOutgoing, sentence: String) {
        guard model.isActive else { return }
        model.set(.failed, reason: sentence)
        PlainAlert.present(
            on: AppServices.shared.windows.focused?.window, title: sentence, detail: String(localized: "Super Drop sends files over a network. Join the same network and try again."),
            buttons: [String(localized: "OK")], style: .informational) { _ in }
    }

    func passedOnNoAnswer(_ model: SuperDropOutgoing) {
        guard model.isActive, model.state == .waiting || model.state == .preparing else { return }
        model.set(.noAnswer)
    }

    // the far side

    /// A sealed question that passed the admitter: the same card as a direct one (no line yet).
    func passedOnQuestionArrived(_ ask: SuperDropPassOnCenter.AskedQuestion, number: String) {
        let name = SuperDropName.clean(ask.senderName).isEmpty ? SuperDropName.fallback(for: ask.sender) : SuperDropName.clean(ask.senderName)
        SuperDropTrust.shared.noteName(ask.sender, name: name)
        let os = SuperDropService.shared.peers.first { $0.id == ask.sender }?.hello.os ?? SuperDropOS(token: "")
        let top = Int(ask.files)
        let text = ask.text.isEmpty ? Formatting.itemCount(top) : ask.text
        let offer = SuperDropOffer(
            id: number, count: top, folders: 0, size: Int64(clamping: ask.totalBytes), top: top, items: [SuperDropOfferItem(name: top == 1 ? text : Formatting.itemCount(top))])
        let destination = Self.downloads()
        let hasRoom = SuperDropReceiving.hasRoom(size: offer.size, available: AppServices.shared.environment.superDropFreeBytes ?? Self.freeBytes(in: destination))
        let model = SuperDropIncoming(passedOn: number, from: SuperDropPerson(id: ask.sender, name: name, os: os), offer: offer, hasRoom: hasRoom, computerName: me?.name ?? "")
        incoming.append(model)
        if incoming.count > 24 { incoming.removeAll { !$0.isOpen && $0.state != .receiving && $0.state != .paused && $0.state != .noContact && incoming.count > 24 } }
        questionsShown += 1
        questionsChanged()
        if !NSApp.isActive {
            attentionRequests += 1
            NSApp.requestUserAttention(.informationalRequest)
        }
    }

    func passedOnExpired(number: String) {
        guard let model = incoming.last(where: { $0.passedOn == number }), model.state == .asking else { return }
        _ = model.resolve { $0.expire() }
        model.setState(.timedOut)
        questionsChanged()
    }

    private func answerPassedOn(_ model: SuperDropIncoming, number: String, _ answer: SuperDropAnswer) {
        let center = SuperDropPassOnCenter.shared
        switch answer {
        case .decline:
            center.declined(number: number)
            model.setState(.declined)
        case .accept:
            model.setState(.receiving)
            center.accepted(number: number) { [weak self, weak model] road, sentence in
                guard let self, let model else { return }
                // the transfer itself arrives as an ordinary line with the ticket, as its own entry; this one has done its work
                self.incoming.removeAll { $0 === model }
                if !road, let sentence {
                    PlainAlert.present(
                        on: AppServices.shared.windows.focused?.window, title: sentence, detail: String(localized: "Super Drop sends files over a network. Join the same network and try again."),
                        buttons: [String(localized: "OK")], style: .informational) { _ in }
                }
                self.questionsChanged()
            }
        }
    }

    private func begin(_ model: SuperDropOutgoing, files: [URL], person: SuperDropPerson, endpoint: NWEndpoint) {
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
        for model in mine where model.state == .queued && model.transfer == nil && mine.first(where: { $0.started && !$0.isPaused }) != nil {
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
        // a paused send (NB6) waits for its computer; it does not keep the next one waiting
        guard !mine.contains(where: { $0.started && !$0.isPaused }), let next = mine.first(where: { $0.state == .queued }) else { return }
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
        model.set(.waiting)
        let roads = SuperDropService.shared.orderedRoads(of: model.to.id)
        guard roads.count > 1 else {
            launch(model, manifest: manifest, offer: offer, endpoint: endpoint, road: roads.first, tls: tls, me: me)
            return
        }
        // NB8 (§15.1): the computer was seen on several roads: try them best first and keep the first that connects within 2 s
        model.probing = true
        Task { @MainActor [weak self, weak model] in
            let chosen = await SuperDropRoadProbe.firstThatConnects(roads)
            guard let self, let model, model.probing else { return }
            model.probing = false
            guard model.isActive, model.session == nil else { return }
            self.launch(model, manifest: manifest, offer: offer, endpoint: chosen?.endpoint ?? endpoint, road: chosen ?? roads.first, tls: tls, me: me)
        }
    }

    /// A sender session for a model, its first line on `road` (§15.1).
    private func makeSender(
        _ model: SuperDropOutgoing, manifest: SuperDropManifest, offer: SuperDropOffer, endpoint: NWEndpoint, road: SuperDropRoadEndpoint?,
        tls: SuperDropTLS, me: SuperDropService.Me, resuming: SuperDropOutgoingRecord? = nil
    ) -> SuperDropSenderSession {
        let environment = AppServices.shared.environment
        let throttle = environment.copyThrottleMilliseconds
        let roadThrottle = environment.superDropRoadThrottle
        let session = SuperDropSenderSession(
            manifest: manifest, offer: offer, peer: model.to.id, endpoint: endpoint, tls: tls, helloName: me.name, os: me.os.token,
            answerSeconds: Double(SuperDropReceiving.answerSeconds) + 10,
            pieceBytes: throttle > 0 || !roadThrottle.isEmpty ? 256 * 1024 : SuperDropFrame.maxPieceBytes,
            throttleMilliseconds: throttle, resuming: resuming, outgoing: outgoingFiles, peerName: model.to.name,
            interface: road?.interface, roadKind: road?.kind)
        session.roadThrottleMilliseconds = roadThrottle
        SuperDropBluetoothCenter.install(on: session, trust: SuperDropTrust.shared.store)
        if let lines = environment.superDropLines { session.maxLines = lines }
        session.onLines = { count, kind in Self.onMain { [weak self] in self?.linesChanged(count, road: kind, model: model) } }
        model.chosenRoad = road?.kind
        if let kind = road?.kind { model.setLines(1, road: kind) }
        return session
    }

    private func launch(
        _ model: SuperDropOutgoing, manifest: SuperDropManifest, offer: SuperDropOffer, endpoint: NWEndpoint, road: SuperDropRoadEndpoint?,
        tls: SuperDropTLS, me: SuperDropService.Me
    ) {
        let session = makeSender(model, manifest: manifest, offer: offer, endpoint: endpoint, road: road, tls: tls, me: me)
        attach(session, to: model)
        // NB7: the pairing that rides on the first contact (§14.3); a computer that is trusted already only has to confirm
        let trust = SuperDropTrust.shared
        session.me = me.id
        session.trustsPeer = trust.isTrusted(model.to.id)
        session.pairingSeconds = Double(AppServices.shared.environment.superDropPairingMilliseconds ?? SuperDropPairCode.timeoutSeconds * 1000) / 1000
        session.onPairCode = { [weak self, weak session, weak model] code in
            Self.onMain {
                guard let self, let session, let model else { return }
                trust.code(code, model: self.senderPairing(session, model: model))
            }
        }
        session.onPairResult = { [weak self, weak session, weak model] result in
            Self.onMain {
                guard let self, let session, let model else { return }
                let pairing = self.senderPairing(session, model: model)
                self.senderPairings[ObjectIdentifier(session)] = nil
                trust.finished(result, model: pairing)
            }
        }
        session.setRoads(SuperDropService.shared.orderedRoads(of: model.to.id))
        session.start()
    }

    /// The lines carrying a send changed (§15.4): the row's road and the map's text follow.
    private func linesChanged(_ count: Int, road: SuperDropRoadKind?, model: SuperDropOutgoing) {
        guard model.isActive else { return }
        model.setLines(count, road: road)
        model.transfer?.road = road
        model.transfer?.lineCount = count
    }

    /// The roads to a computer changed (a cable was plugged in or pulled out): sends to it learn of it at once (§15.3, §15.5).
    func roadsChanged(of id: SuperDropID, now: [SuperDropRoadEndpoint], before: [SuperDropRoadEndpoint]) {
        let gone = Set(before.map(\.kind)).subtracting(now.map(\.kind))
        for model in outgoing where model.to.id == id && model.isActive {
            guard let session = model.session else { continue }
            session.setRoads(now)
            for kind in gone { session.roadGone(kind) }
        }
    }

    private func attach(_ session: SuperDropSenderSession, to model: SuperDropOutgoing) {
        model.session = session
        session.onPhase = { phase in Self.onMain { [weak self] in self?.phase(phase, model: model) } }
        session.onBytes = { bytes in Self.onMain { [weak self] in self?.sent(bytes, model: model) } }
        session.onFile = { path, done in Self.onMain { [weak self] in self?.sentFile(path, done: done, model: model) } }
        session.onEnd = { outcome in Self.onMain { [weak self] in self?.ended(outcome, model: model, from: session) } }
        session.onPeerKey = { id, key in Self.onMain { SuperDropTrust.shared.noteKey(id, key: key) } }
    }

    private func phase(_ phase: SuperDropSenderSession.Phase, model: SuperDropOutgoing) {
        guard model.isActive else { return }
        switch phase {
        case .connecting: break
        case .waiting: if !model.isPaused { model.set(.waiting) }
        case .sending:
            model.set(.sending)
            model.attempt = 0
            if let transfer = model.transfer {
                transfer.pause = nil  // a paused row goes on where it stopped
            } else {
                model.transfer = makeSendRow(model)
            }
            if model.awake == nil {
                model.awake = Self.stayAwake(String(localized: "Sending files with Super Drop"))
                awakeStarted += 1
            }
        }
    }

    /// The transfers row of a sending transfer: Cancel stops it (running or paused), ⌘Q puts it away (NB6).
    private func makeSendRow(_ model: SuperDropOutgoing) -> Transfer {
        let one = model.items == 1 && model.files == 1
        let title = one ? TransferText.sendTitle(file: model.name, computer: model.to.name) : TransferText.sendTitle(items: model.items, computer: model.to.name)
        let transfer = TransferCenter.shared.beginNetwork(kind: .send, title: title, total: model.size, window: nil)
        transfer.tracker.setTotals(bytes: model.size, files: model.files)
        transfer.tracker.setCurrent(model.name)
        transfer.road = model.road
        transfer.lineCount = model.lines
        let id = model.id
        _ = transfer.tracker.onCancel { [weak self] in
            Task { @MainActor in if let model = self?.outgoing.first(where: { $0.id == id }) { self?.cancel(model) } }
        }
        transfer.onTryAgain = { [weak self, weak model] in if let self, let model { self.tryAgain(model) } }
        transfer.onRemove = { [weak self, weak model] in if let self, let model { self.cancel(model) } }
        transfer.onQuit = { [weak self, weak model] in
            guard let self, let model else { return false }
            return self.pauseForQuit(model)
        }
        return transfer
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

    private func ended(_ outcome: SuperDropOutcome, model: SuperDropOutgoing, from session: SuperDropSenderSession) {
        // a line that was let go of (an older attempt) says nothing about the transfer
        guard model.session === session else { return }
        endAwake(model.awake)
        model.awake = nil
        let computer = model.to.name
        // NB12 (§19.1.7): a computer on the map that never answered the line is unreachable (guest-network hint); any hello clears it
        if session.peerVersions != nil {
            SuperDropService.shared.noteUnreachable(model.to.id, false)
        } else if case .failed(let failure) = outcome, failure == .connectionLost || failure == .timedOut {
            SuperDropService.shared.noteUnreachable(model.to.id, true)
        }
        if outcome == .paused {
            let record = session.currentRecord() ?? model.record
            model.session = nil
            guard let record else {
                // nothing was written down (the other computer does not speak resume): as before NB6, the line was lost
                if let transfer = model.transfer { TransferCenter.shared.endNetwork(transfer); model.transfer = nil }
                model.set(.failed, reason: Self.words(.connectionLost, computer: computer, file: model.name))
                pump(peer: model.to.id)
                return
            }
            model.record = record
            model.contact = Date(timeIntervalSince1970: record.contact)
            model.lastAttempt = Date()
            model.nextAttempt = Date().addingTimeInterval(SuperDropResume.retryDelay(attempt: model.attempt))
            model.attempt += 1
            model.set(.paused)
            if quitting {
                if let transfer = model.transfer { TransferCenter.shared.endNetwork(transfer); model.transfer = nil }
            } else {
                let transfer = model.transfer ?? makeSendRow(model)
                model.transfer = transfer
                transfer.pause = .waiting(computer: computer)
            }
            pump(peer: model.to.id)
            return
        }
        if let transfer = model.transfer {
            TransferCenter.shared.endNetwork(transfer)
            model.transfer = nil
        }
        outgoingFiles?.remove(id: model.transferID)
        model.record = nil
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
        case .limited(let wait): model.set(.failed, reason: SuperDropTrustText.limited(computer: computer, waitSeconds: wait))
        case .pairingOnly: break
        case .cancelledByUser: model.set(.cancelled)
        case .cancelledByPeer, .senderGaveUp, .peerForgot: model.set(.cancelled, reason: String(localized: "Cancelled by \(computer)"))
        case .failed(let failure):
            if case .version = failure {
                SuperDropService.shared.flagIncompatible(model.to.id, versions: session.peerVersions, appVersion: session.peerAppVersion)
                let compat = SuperDropService.shared.incompatibility(of: model.to.id)
                model.set(.failed, reason: compat?.reason(name: computer) ?? Self.words(failure, computer: computer, file: model.name))
            } else {
                model.set(.failed, reason: Self.words(failure, computer: computer, file: model.name))
            }
        case .paused, .notOurs: break
        }
        model.session = nil
        pump(peer: model.to.id)
    }

    /// Cancel from the map or a row: while preparing, waiting in line, waiting for the answer or sending.
    func cancel(_ model: SuperDropOutgoing) {
        guard model.isActive else { return }
        switch model.state {
        case .paused, .noContact:
            // no line: the transfer is forgotten here and the other computer hears at its next contact (§13.3)
            outgoingFiles?.remove(id: model.transferID)
            model.record = nil
            if let transfer = model.transfer {
                TransferCenter.shared.endNetwork(transfer)
                model.transfer = nil
            }
            model.set(.cancelled)
            pump(peer: model.to.id)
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
        case .version: String(localized: "\(computer) and this Mac don’t speak the same version of Super Drop. One of them needs an update.")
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

    // MARK: resume (NB6, rule book §13)

    /// Called once the line is configured: the sends written down by an earlier run come back as paused rows, and the watching for a way
    /// to continue begins — the computer reappearing on the map, a network change, the Mac waking up and a slow clock (§13.7).
    private func startResume() {
        guard outgoingFiles == nil else { return }
        let folder = AppServices.shared.environment.userData.appendingPathComponent("superdrop/outgoing", isDirectory: true)
        outgoingFiles = SuperDropOutgoingFiles(folder: folder)
        restoreOutgoing()
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in Task { @MainActor in self?.heard() } }
        monitor.start(queue: DispatchQueue(label: "app.superexplorer.superdrop.path"))
        pathMonitor = monitor
        let wake = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.heard() }
        }
        let change = NotificationCenter.default.addObserver(forName: Self.networkChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.heard() }
        }
        resumeObservers = [wake, change]
    }

    /// Something happened that may have made a way to the other computer (wake, network change): every paused send looks again at once (never within 5 s of its last try).
    @ObservationIgnored private var kick = false
    /// How many times a wake or a network change was heard (test state).
    private(set) var kicks = 0
    private func heard() {
        kicks += 1
        kick = true
    }

    private func restoreOutgoing() {
        guard !restoredOutgoing, let files = outgoingFiles else { return }
        restoredOutgoing = true
        for record in files.loadAll() {
            guard let id = SuperDropID.parse(record.peer), let restored = record.restore(), !outgoing.contains(where: { $0.transferID == record.id }) else {
                files.remove(id: record.id)
                continue
            }
            sendCounter += 1
            let model = SuperDropOutgoing(to: SuperDropPerson(id: id, name: record.peerName.isEmpty ? SuperDropName.fallback(for: id) : record.peerName, os: .mac), sources: [], sequence: sendCounter)
            model.setRestored(restored.offer, manifest: restored.manifest, record: record)
            model.nextAttempt = Date()
            outgoing.append(model)
            let transfer = makeSendRow(model)
            if let bytes = record.bytes, bytes > 0 {
                transfer.tracker.add(bytes: bytes)
                model.lastBytes = bytes
                model.setBytes(bytes)
            }
            transfer.pause = .waiting(computer: model.to.name)
            model.transfer = transfer
        }
    }

    /// Once a second, only while something waits.
    private func tick() {
        let now = Date()
        let limit = contactLimit
        for model in incoming where model.state == .paused {
            if SuperDropResume.isExpired(contact: model.contact, now: now, limit: limit) {
                model.setState(.noContact)
                model.transfer?.pause = .noContact(computer: model.from.name)
            }
        }
        var tried = false
        for model in outgoing where model.state == .paused {
            if SuperDropResume.isExpired(contact: model.contact, now: now, limit: limit) {
                model.set(.noContact)
                model.transfer?.pause = .noContact(computer: model.to.name)
                continue
            }
            tried = reconnectIfDue(model, now: now) || tried
        }
        _ = tried
        kick = false
    }

    /// Look for the computer by its ID and, when it is on the map, make a new line for the same transfer (§13.7).
    @discardableResult
    private func reconnectIfDue(_ model: SuperDropOutgoing, now: Date) -> Bool {
        guard model.session == nil, !lineCut, let tls, let me, let record = model.record else { return false }
        let seen = SuperDropService.shared.endpointTexts[model.to.id.string]
        let reappeared = seen != nil && seen != model.lastSeen
        model.lastSeen = seen
        guard let endpoint = SuperDropService.shared.endpoint(of: model.to.id), seen != nil else { return false }
        if let last = model.lastAttempt, now.timeIntervalSince(last) < SuperDropResume.minimumRetrySeconds { return false }
        guard reappeared || kick || now >= model.nextAttempt else { return false }
        guard let restored = record.restore() else { return false }
        model.endpoint = endpoint
        model.lastAttempt = now
        model.nextAttempt = now.addingTimeInterval(SuperDropResume.retryDelay(attempt: model.attempt))
        reconnects += 1
        let roads = SuperDropService.shared.orderedRoads(of: model.to.id)
        let first = roads.first
        let session = makeSender(model, manifest: restored.manifest, offer: restored.offer, endpoint: first?.endpoint ?? endpoint, road: first, tls: tls, me: me, resuming: record)
        attach(session, to: model)
        session.setRoads(roads)
        session.start()
        return true
    }

    /// "Try again" after 24 hours without contact: wait for another 24 hours.
    func tryAgain(_ model: SuperDropOutgoing) {
        guard model.state == .noContact else { return }
        let now = Date()
        model.contact = now
        model.record?.contact = now.timeIntervalSince1970
        if let record = model.record { outgoingFiles?.write(record) }
        model.attempt = 0
        model.lastAttempt = nil
        model.nextAttempt = now
        model.set(.paused)
        model.transfer?.pause = .waiting(computer: model.to.name)
    }

    /// ⌘Q: put the transfer away instead of cancelling it (§13.9). `true` = dealt with; the quit then does not cancel it.
    private func pauseForQuit(_ model: SuperDropOutgoing) -> Bool {
        quitting = true
        quitPauses += 1
        if let session = model.session {
            session.pause()  // its end comes back through `ended` as `.paused`, which writes the record and takes the row away
        } else if let transfer = model.transfer {
            if model.state == .queued || model.state == .preparing { return false }
            TransferCenter.shared.endNetwork(transfer)
            model.transfer = nil
        }
        return true
    }

    // MARK: tests only (inert without SE_E2E=1: the commands are not registered)

    /// The cable is pulled: every line breaks and none comes up until `restoreLine`.
    func cutLine() {
        lineCut = true
        for model in models.values { model.session?.cutLine() }
        for model in outgoing { model.session?.cutLine() }
    }

    func restoreLine() {
        lineCut = false
    }

    /// The Mac woke up / the network changed.
    func postWake() { NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil) }
    func postNetworkChange() { NotificationCenter.default.post(name: Self.networkChanged, object: nil) }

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
                    "names": Self.namesState(model.names), "paused": model.state == .paused || model.state == .noContact,
                    "pausedText": model.pausedText ?? NSNull(), "contact": model.contact.timeIntervalSince1970,
                    "lines": model.session?.laneCount ?? 0, "peakLines": model.session?.peakLaneCount ?? 0,
                ]
            },
            "outgoing": outgoing.map { model -> [String: Any] in
                [
                    "transferID": model.transferID, "to": ["id": model.to.id.string, "name": model.to.name], "name": model.name,
                    "size": model.size, "state": model.state.rawValue, "bytes": model.bytes, "reason": model.reason ?? NSNull(),
                    "status": model.statusText, "items": model.items, "files": model.files, "links": model.links,
                    "current": model.current, "filesDone": model.filesDone, "sequence": model.sequence,
                    "queued": model.state == .queued, "names": Self.namesState(model.names), "paused": model.isPaused,
                    "contact": model.contact.timeIntervalSince1970, "attempts": model.attempt,
                    "lines": model.lines, "peakLines": model.peakLines, "road": model.road?.token ?? "", "chosenRoad": model.chosenRoad?.token ?? "",
                    "linesOpened": model.session?.linesOpened ?? 0, "lineRoads": model.session?.lineSnapshot().map { $0?.token ?? "" } ?? [],
                ]
            },
            "resume": [
                "lineCut": lineCut, "kicks": kicks, "resumes": resumes, "reconnects": reconnects, "quitPauses": quitPauses,
                "contactLimit": contactLimit, "restored": restoredOutgoing,
            ],
            "connections": gate.live, "awake": ["started": awakeStarted, "ended": awakeEnded, "active": awakeStarted - awakeEnded],
            "attentionRequests": attentionRequests, "questionsShown": questionsShown, "autoAccepted": autoAccepted,
            "notifications": SuperDropNotifications.shared.testState,
            "trust": SuperDropTrust.shared.testState,
        ]
    }
}
