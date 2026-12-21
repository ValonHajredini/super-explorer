import AppKit
import Observation
import SuperExplorerCore
import SwiftUI

/// NB7 (rule book §14): the computers the person trusts or blocked, the limits strangers ask under, and the pairings (the code both screens show)
/// that make a computer trusted. **The app writes the lists** (`superdrop-trust` in the settings); the login helper only reads them.
@MainActor
@Observable
final class SuperDropTrust {
    static let shared = SuperDropTrust()

    @ObservationIgnored nonisolated let store: SuperDropTrustStore
    /// The one decision before a question or a pairing request is shown (blocked, stranger limits). Called from the sessions' queues.
    @ObservationIgnored nonisolated let admitter: SuperDropAdmitter

    /// The lists as they are now (read again after every change).
    private(set) var book: SuperDropTrustBook
    /// The file could not be read as saved (§14.10): the person is told in Settings ▸ Super Drop; nobody is trusted from what was lost.
    private(set) var damaged = false
    /// How many questions and pairing requests were refused before any card (the test state; nothing else of them reaches the person).
    private(set) var blockedRefusals = 0
    private(set) var limitedRefusals = 0
    private(set) var lastLimitedWait = 0
    /// The pairings of this run, oldest first (the last 12).
    private(set) var pairings: [SuperDropPairingModel] = []

    private init() {
        store = SuperDropTrustStore(settings: AppServices.shared.settings)
        admitter = SuperDropAdmitter(store: store, mode: { SuperDropVisibilityCenter.currentMode })
        let reading = store.read()
        book = reading.book
        damaged = reading.isDamaged
    }

    // MARK: what is known of a computer

    func isTrusted(_ id: SuperDropID) -> Bool { book.isTrusted(id) }
    func isBlocked(_ id: SuperDropID) -> Bool { book.isBlocked(id) }

    /// A computer that is not trusted but calls itself what a trusted one is called: the name the person trusts (§14.9).
    func lookalike(of id: SuperDropID, name: String) -> String? { book.lookalike(of: id, name: name)?.name }

    func reload() { refresh() }

    private func refresh() {
        let reading = store.read()
        book = reading.book
        damaged = reading.isDamaged
    }

    // MARK: changing the lists (every one is a command and a menu line too)

    func trust(_ id: SuperDropID, name: String) {
        let key = lineKeys[id]
        store.update { $0.trust(id, name: name, now: Date(), key: key) }
        changed()
    }

    /// NB16 (§14.12): the key an authenticated line showed for `id` (the handshake proved the other computer owns it and the ID is its hash). Kept in memory for the
    /// pairing that follows; a computer that is trusted already gets it written into its entry (the book refuses a key that does not hash to the ID).
    private var lineKeys: [SuperDropID: [UInt8]] = [:]
    private(set) var keysNoted = 0

    func noteKey(_ id: SuperDropID, key: [UInt8]) {
        guard SuperDropID.make(publicKeyX963: Data(key)) == id else { return }
        if lineKeys.count > 64 { lineKeys = [:] }
        lineKeys[id] = key
        guard book.trustedEntry(id)?.key != key, book.isTrusted(id) || book.isBlocked(id) else { return }
        var changedBook = false
        store.update { changedBook = $0.noteKey(id, key: key) }
        if changedBook {
            keysNoted += 1
            refresh()
            SuperDropService.shared.trustChanged()
        }
    }

    /// The stored key of a trusted computer, or `nil` (it is drawn but cannot be asked through others, §23.9).
    func key(of id: SuperDropID) -> [UInt8]? { book.trustedEntry(id)?.key }

    func stopTrusting(_ id: SuperDropID) {
        store.update { $0.stopTrusting(id) }
        changed()
    }

    /// Blocking also ends a pairing under way with that computer and answers its open question "Decline" (the caller).
    func block(_ id: SuperDropID, name: String) {
        store.update { $0.block(id, name: name, now: Date()) }
        for model in pairings where model.peer.id == id && model.isActive { model.cancel() }
        changed()
    }

    func unblock(_ id: SuperDropID) {
        store.update { $0.unblock(id) }
        changed()
    }

    /// A trusted computer that renamed itself keeps its check and shows its new name (§14.5). **Only a name that came over an authenticated line
    /// counts** (the question's or the pairing's hello, from the ID the TLS handshake proved): the announcement on the network is anybody's word, and a
    /// computer that copied a trusted ID there must not be able to rename the entry the same-name warning compares with.
    func noteName(_ id: SuperDropID, name: String) {
        guard book.trustedEntry(id)?.name != name, !name.isEmpty else { return }
        store.update { $0.noteName(id, name: name) }
        refresh()
        SuperDropService.shared.trustChanged()
    }

    /// "Accept without asking" for a trusted computer (§16.7). Off by default; stopping to trust turns it off with the entry.
    func setAcceptWithoutAsking(_ id: SuperDropID, _ on: Bool) {
        store.update { $0.setAcceptWithoutAsking(id, on) }
        changed()
    }

    private func changed() {
        refresh()
        SuperDropBluetoothCenter.shared.trustChanged()  // NB13 (§20.3.6): the key held for a computer no longer trusted goes, a new own key goes to the rest
        SuperDropService.shared.trustChanged()
        DistributedNotificationCenter.default().postNotificationName(SuperDropHandOverSignal.trustChanged, object: nil, userInfo: nil, deliverImmediately: true)
        SuperDropExchanges.shared.questionsChanged()
    }

    // MARK: refusals (counted, never shown)

    func refused(_ admission: SuperDropAdmission) {
        switch admission {
        case .blocked: blockedRefusals += 1
        case .limited(let wait):
            limitedRefusals += 1
            lastLimitedWait = wait
        case .show: break
        }
    }

    // MARK: pairings

    /// A pairing begins: `incoming` = the other computer started it. `press` / `cancelLine` reach the session behind it.
    func begin(
        peer: SuperDropPerson, alone: Bool, incoming: Bool, press: @escaping (Bool) -> Void, cancelLine: @escaping () -> Void
    ) -> SuperDropPairingModel {
        let model = SuperDropPairingModel(peer: peer, alone: alone, incoming: incoming, press: press, cancelLine: cancelLine)
        // a new pairing with a computer replaces the notes of an earlier one
        for old in pairings where old.peer.id == peer.id && !old.isActive { old.dismiss() }
        pairings.append(model)
        if pairings.count > 12 { pairings.removeFirst(pairings.count - 12) }
        SuperDropExchanges.shared.questionsChanged()
        return model
    }

    /// The pairing the cards and the node show for a computer: the one under way, else the last one that has something to say.
    func pairing(with id: SuperDropID) -> SuperDropPairingModel? {
        pairings.last { $0.peer.id == id && $0.isActive } ?? pairings.last { $0.peer.id == id && $0.hasNote }
    }

    /// Pairing requests with no file that ask this computer (the small card, §14.6).
    var requests: [SuperDropPairingModel] { pairings.filter { $0.incoming && $0.alone && $0.isActive } }

    func code(_ code: String, model: SuperDropPairingModel) {
        model.setCode(code)
        // it trusts that computer already: the other side only needs this one's yes (§14.5)
        if isTrusted(model.peer.id), model.myPress == nil { model.press(true) }
        SuperDropExchanges.shared.questionsChanged()
    }

    func finished(_ result: SuperDropPairingResult, model: SuperDropPairingModel) {
        guard model.outcome == nil else { return }
        switch result {
        case .trusted:
            trust(model.peer.id, name: model.peer.name)
            SuperDropBluetoothCenter.shared.pairingFinished(with: model.peer.id)  // NB13 (§20.3.5): hand the signal key over right after a pairing
            model.setOutcome(.trusted)
        case .rejected: model.setOutcome(.mismatch)
        case .timedOut: model.setOutcome(.timedOut)
        case .failed: model.setOutcome(.failed)
        case .lineEnded: model.setOutcome(model.cancelledHere || model.code == nil ? .quiet : .failed)
        }
        SuperDropExchanges.shared.questionsChanged()
    }

    /// A line that only pairs is over (`Trust…`): a result already said how it went; otherwise the other computer was busy or the line failed.
    func lineEnded(_ outcome: SuperDropOutcome, model: SuperDropPairingModel) {
        lineOutcomes.append("sender: \(outcome)")
        guard model.outcome == nil else { return }
        switch outcome {
        case .busy, .limited: model.setOutcome(.busy)
        case .cancelledByUser: model.setOutcome(.quiet)
        case .failed(.timedOut): model.setOutcome(.timedOut)
        default: model.setOutcome(model.cancelledHere ? .quiet : .failed)
        }
        SuperDropExchanges.shared.questionsChanged()
    }

    // MARK: the commands (the node's menu, the File menu, the palette)

    /// Node menu ▸ Trust…: a pairing with no file (§14.6).
    func startTrusting(_ id: SuperDropID) {
        guard !isTrusted(id), !isBlocked(id), let peer = SuperDropService.shared.peers.first(where: { $0.id == id }) else { return }
        SuperDropExchanges.shared.startPairing(with: peer, endpoint: SuperDropService.shared.endpoint(of: id))
    }

    func blockComputer(_ id: SuperDropID) {
        let name = SuperDropService.shared.peers.first { $0.id == id }?.hello.name ?? SuperDropName.fallback(for: id)
        // the question that is open from it is declined, then it is blocked
        for question in SuperDropExchanges.shared.incoming where question.from.id == id && question.needsAnswer { question.decline(via: .card) }
        block(id, name: name)
    }

    /// Tests: They match / They don't match on the newest pairing that waits for this side's person.
    func pressNewest(_ ok: Bool) {
        pairings.last { $0.needsPress }?.press(ok)
    }

    // MARK: test state

    /// Tests: how each pairing-only line ended, in words.
    private(set) var lineOutcomes: [String] = []
    func noteLineOutcome(_ text: String) { lineOutcomes.append(text) }

    var testState: [String: Any] {
        func entries(_ list: [SuperDropTrustEntry]) -> [[String: Any]] {
            list.map { ["id": $0.id.string, "shortID": $0.id.shortString, "name": $0.name, "since": $0.since.timeIntervalSince1970, "acceptWithoutAsking": $0.acceptWithoutAsking] }
        }
        return [
            "trusted": entries(book.trusted), "blocked": entries(book.blocked),
            "damaged": damaged, "blockedRefusals": blockedRefusals, "limitedRefusals": limitedRefusals, "lastLimitedWait": lastLimitedWait,
            "pairings": pairings.map { $0.testState }, "lineOutcomes": lineOutcomes,
            "limits": ["perComputer": SuperDropStrangerLimits.perComputer, "allStrangers": SuperDropStrangerLimits.allStrangers, "windowSeconds": SuperDropStrangerLimits.windowSeconds],
        ]
    }
}

/// One pairing: the code, who pressed what, and how it ended. `@Observable`, so the cards and the map follow it.
@MainActor
@Observable
final class SuperDropPairingModel: TransferQuestionCard, Identifiable {
    enum Outcome: String {
        case trusted, mismatch, timedOut, failed
        /// The other computer would not take the request (blocked it, or too many questions).
        case busy
        /// Nothing to say: the line ended before there was a code (the other computer was busy, or the transfer simply ended).
        case quiet
    }

    let id = UUID()
    let peer: SuperDropPerson
    /// A pairing with no file ("Trust…").
    let alone: Bool
    /// The other computer started it.
    let incoming: Bool
    private(set) var code: String?
    private(set) var myPress: Bool?
    private(set) var outcome: Outcome?
    private(set) var dismissed = false
    /// This side's person ended it ("Not now", a block): the line's end then says nothing.
    private(set) var cancelledHere = false
    @ObservationIgnored private let pressLine: (Bool) -> Void
    @ObservationIgnored private let cancelLine: () -> Void

    init(peer: SuperDropPerson, alone: Bool, incoming: Bool, press: @escaping (Bool) -> Void, cancelLine: @escaping () -> Void) {
        self.peer = peer
        self.alone = alone
        self.incoming = incoming
        pressLine = press
        self.cancelLine = cancelLine
    }

    /// Still being worked on (the person may press), as against only a note of how it ended.
    var isActive: Bool { outcome == nil && !dismissed }
    var needsPress: Bool { isActive && code != nil && myPress == nil }
    var waitsForThem: Bool { isActive && myPress == true }
    /// What the node and the card say once it ended badly.
    var hasNote: Bool { !dismissed && message != nil }

    var message: String? {
        switch outcome {
        case .mismatch: SuperDropTrustText.mismatch(computer: peer.name)
        case .timedOut: SuperDropTrustText.pairingTimedOut(computer: peer.name)
        case .failed: SuperDropTrustText.pairingFailed(computer: peer.name)
        case .busy: String(localized: "\(peer.name) is busy. Try again in a moment.")
        case .trusted, .quiet, nil: nil
        }
    }

    fileprivate func setCode(_ text: String) { code = text }
    fileprivate func setOutcome(_ new: Outcome) { outcome = new }

    /// This side's person presses They match (`true`) or They don't match (`false`).
    func press(_ ok: Bool) {
        guard needsPress else { return }
        myPress = ok
        pressLine(ok)
    }

    /// "Not now", a block: the pairing ends with nothing stored.
    func cancel() {
        guard isActive else { return }
        cancelledHere = true
        cancelLine()
    }

    func dismiss() {
        dismissed = true
        SuperDropExchanges.shared.questionsChanged()
    }

    // the small card of a request with no file lives in the transfers popover too
    var questionID: String { "pair:" + id.uuidString }
    var questionTitle: String { SuperDropTrustText.requestTitle(computer: peer.name) }
    func makeCard() -> AnyView { AnyView(SuperDropPairingRequestCard(model: self, style: .popover)) }

    var testState: [String: Any] {
        [
            "peer": ["id": peer.id.string, "name": peer.name], "alone": alone, "incoming": incoming, "code": code ?? NSNull(),
            "myPress": myPress.map { $0 as Any } ?? NSNull(), "outcome": outcome?.rawValue ?? NSNull(), "message": message ?? NSNull(),
            "active": isActive, "needsPress": needsPress,
        ]
    }
}

// MARK: the small card of a request with no file

/// "ANNA-MBP wants to trust this Mac — code 482 913": They match / Not now (§14.6).
struct SuperDropPairingRequestCard: View {
    enum Style: String { case popover, map }

    let model: SuperDropPairingModel
    let style: Style

    private var prefix: String { "superdrop.pair-request.\(style.rawValue)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                SuperDropPicture(id: model.peer.id)
                    .frame(width: 30, height: 30)
                    .padding(7)
                    .background(.quaternary, in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.questionTitle)
                        .font(.headline)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("\(prefix).title")
                    Text(SuperDropMapView.systemName(model.peer.os) + " · " + model.peer.id.shortString)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if let code = model.code {
                Text(SuperDropTrustText.codeLine(code: code, computer: model.peer.name))
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(prefix).code")
            } else {
                Text(String(localized: "Getting a code…"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                if model.waitsForThem {
                    Text(SuperDropTrustText.waitingForThem(computer: model.peer.name))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("\(prefix).waiting")
                } else {
                    Button(String(localized: "Not now")) { model.cancel() }
                        .accessibilityIdentifier("\(prefix).not-now")
                    Button(String(localized: "They match")) { model.press(true) }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.needsPress)
                        .accessibilityIdentifier("\(prefix).match")
                }
            }
        }
        .padding(style == .map ? 16 : 14)
        .frame(width: style == .map ? 460 : 360, alignment: .leading)
        .modifier(CardBackground(isMap: style == .map))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Question: \(model.questionTitle)"))
        .accessibilityIdentifier(prefix)
    }
}

/// The check beside a trusted computer's name: a seal in the system's green.
struct SuperDropTrustedSeal: View {
    var body: some View {
        Image(systemName: "checkmark.seal.fill")
            .foregroundStyle(Color.green)
            .imageScale(.small)
            .help(String(localized: "A computer you trust"))
            .accessibilityLabel(String(localized: "Trusted"))
    }
}
