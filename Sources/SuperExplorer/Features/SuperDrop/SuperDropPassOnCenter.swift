import CryptoKit
import Foundation
import Observation
import os
import SuperExplorerCore

// NB16 (rule book §23): a computer that is out of reach is seen and asked through the computers in between. This is the part every Mac that keeps Bluetooth watch does:
// it passes on small "who is near" messages (tokens and distances, never a name) and sealed envelopes (never opened by the computer that carries them), and it draws
// far computers on the map. Asking a far computer (the sealed question and its answer) is `SuperDropPassOnCenter+Exchange`.

@MainActor
@Observable
final class SuperDropPassOnCenter {
    static let shared = SuperDropPassOnCenter()
    static let namespace = SuperDropPassOnSettings.namespace

    private(set) var stored: SuperDropPassOnSettings
    /// What the test state shows of the computers that carry for others: counts only (§23.7), never a name or a token.
    private(set) var counts = Counts()
    struct Counts: Equatable {
        var envelopesHeard = 0
        var envelopesPassed = 0
        var envelopesOpened = 0
        var nearHeard = 0
        var nearSent = 0
        var linksCut = 0
        var silentEvicted = 0
        var linksRefused = 0
        var linksNotOpened = 0
        var passedDirect = 0
        var passedViaNearest = 0
        var passedToNobody = 0
        var dropped: [String: Int] = [:]
    }

    @ObservationIgnored var relay = SuperDropPassOnRelay()
    @ObservationIgnored var far = SuperDropFarBook()
    /// The receiver's replay set: a number opened once is never opened again within its life (§23.4).
    @ObservationIgnored var replay = SuperDropPassOnNumbers(capacity: SuperDropPassOnLimits.replayCapacity, seconds: SuperDropPassOnLimits.replaySeconds)
    /// The tickets this Mac made (§23.8). A lock, not the main actor: the session's queue spends one while the first question of a line is judged.
    nonisolated static let ticketBox = OSAllocatedUnfairLock(initialState: SuperDropPassOnTickets())
    @ObservationIgnored private var holders: [ObjectIdentifier: IncomingHolder] = [:]
    @ObservationIgnored private var activePasses = 0
    @ObservationIgnored private var waitingPasses: [@MainActor () -> Void] = []
    @ObservationIgnored private var lastNear = Date.distantPast
    /// The far computers for the map (recomputed at every tick and when something arrived).
    private(set) var reachedNow: [SuperDropID: Reach] = [:]
    /// How many far tokens nobody could resolve to a computer this Mac trusts (counted, never drawn).
    private(set) var strangersFar = 0

    // the exchange (SuperDropPassOnCenter+Exchange)
    struct SentQuestion {
        var number: [UInt8]
        var peer: SuperDropID
        weak var model: SuperDropOutgoing?
        var expires: Date
        var files: UInt32
        var totalBytes: UInt64
    }
    struct AskedQuestion {
        var number: [UInt8]
        var sender: SuperDropID
        var senderName: String
        var senderKey: [UInt8]
        var reply: [UInt8]
        var port: UInt16
        var addresses: [SuperDropPassOnAddress]
        var files: UInt32
        var totalBytes: UInt64
        var text: String
        var arrived: Date
    }
    struct ExchangeCounts: Equatable {
        var questionsSent = 0
        var answersGot = 0
        var questionsGot = 0
        var answersSent = 0
        var noRoad = 0
        var refusedBlocked = 0
        var refusedLimited = 0
        var replayRefused = 0
        var badEnvelopes = 0
        var ticketsMade = 0
        var ticketsSpent = 0
        var expired = 0
    }
    @ObservationIgnored var sent: [String: SentQuestion] = [:]
    @ObservationIgnored var asked: [String: AskedQuestion] = [:]
    var exchangeCounts = ExchangeCounts()
    /// Why the last send could not be routed ("no key stored", "this Mac does not help pass on", "not reached through anyone", "ok"), for the test state.
    var lastRoute = ""
    @ObservationIgnored var ownSends: [Date] = []
    var lastSentence = ""

    struct Reach: Equatable {
        var relay: String   // the relay's name when it is trusted or on the map, else "" (= "another computer")
        var steps: Int
        var token: [UInt8]
        var heardAt: Date
    }

    private init() {
        stored = AppServices.shared.settings.get(Self.namespace, as: SuperDropPassOnSettings.self, fallback: SuperDropPassOnSettings())
    }

    // MARK: the switch (§23.10)

    /// "Help pass signals on": the person's choice, else on only when both of NB15's switches are on.
    var helpOn: Bool { stored.help ?? SuperDropReadyInBackground.shared.wanted }
    var isDefaultChoice: Bool { stored.help == nil }

    func setHelp(_ on: Bool) {
        stored.help = on
        try? AppServices.shared.settings.set(Self.namespace, stored)
        DistributedNotificationCenter.default().postNotificationName(SuperDropHandOverSignal.settingChanged, object: nil, userInfo: nil, deliverImmediately: true)  // the helper reads the switch again at once (NB15's way of telling it)
        if !on { reachedNow = [:] }
        SuperDropService.shared.passOnChanged()
    }

    /// Whether this Mac carries other computers' signals right now: the switch, a running Bluetooth radio, and this network is not "Nobody" (§16, §23.10).
    var passesForOthers: Bool { helpOn && SuperDropBluetoothCenter.shared.isEnabled && SuperDropVisibilityCenter.currentMode != .nobody }

    // MARK: incoming links (§23.5)

    private final class IncomingHolder {
        let link: any SuperDropRadioLink
        var dispatcher = SuperDropPassOnLink.Dispatcher()
        var done = false
        let since = Date()
        init(link: any SuperDropRadioLink) { self.link = link }
    }

    /// The one place an incoming Bluetooth link goes first: the first frame's type decides (0x10 envelope, 0x11 who-is-near, NB14's types go to the share channel exactly as before).
    func incoming(link: any SuperDropRadioLink) {
        // NB14 §21.3 stays as it was: while a computer nobody classified yet holds the channel (it has said nothing), a second one is turned away unanswered — unless the holder has
        // been silent for half the cut-off, which no real computer is (§23.6): then it is evicted, so a passer-by that reconnects every 10 s cannot keep a real link out
        let idle = AppServices.shared.environment.superDropShareHandshakeMilliseconds.map { Double($0) / 1000 } ?? SuperDropPassOnLink.idleSeconds  // NB14's own seam shortens it in tests
        let silent = holders.values.first { !$0.done }
        switch SuperDropPassOnLink.Admission.decide(silentHolderAge: silent.map { Date().timeIntervalSince($0.since) }, idleSeconds: idle) {
        case .take: break
        case .refuse:
            SuperDropShareCenter.shared.noteRefusedLink()
            link.close()
            return
        case .evictSilentAndTake:
            if let silent {
                silent.done = true
                holders[ObjectIdentifier(silent.link)] = nil
                SuperDropShareCenter.shared.noteSilentLinkCut()
                counts.linksCut += 1
                counts.silentEvicted += 1
                silent.link.close()
            }
        }
        let holder = IncomingHolder(link: link)
        let key = ObjectIdentifier(link)
        holders[key] = holder
        link.onData = { [weak self, weak holder] bytes in
            MainActor.assumeIsolated {
                guard let self, let holder, !holder.done else { return }
                self.feed(holder, bytes)
            }
        }
        link.onClosed = { [weak self] in MainActor.assumeIsolated { self?.holders[key] = nil } }
        // a link that says nothing for 10 s is cut (NB14's handshake timer, the same number)
        DispatchQueue.main.asyncAfter(deadline: .now() + idle) { [weak self, weak holder] in
            MainActor.assumeIsolated {
                guard let self, let holder, !holder.done else { return }
                holder.done = true
                SuperDropShareCenter.shared.noteSilentLinkCut()
                self.counts.linksCut += 1
                self.holders[key] = nil
                holder.link.close()
            }
        }
    }

    private func feed(_ holder: IncomingHolder, _ bytes: [UInt8]) {
        let key = ObjectIdentifier(holder.link)
        switch holder.dispatcher.append(bytes) {
        case .needMore, .reading:
            return
        case .shareChannel(let replayBytes):
            holder.done = true
            holders[key] = nil
            SuperDropShareCenter.shared.incoming(link: holder.link)
            holder.link.onData?(replayBytes)
        case .envelope(let envelope):
            holder.done = true
            holders[key] = nil
            heard(envelope: envelope)
            holder.link.close()
        case .whoIsNear(let message):
            holder.done = true
            holders[key] = nil
            heard(near: message)
            holder.link.close()
        case .close:
            holder.done = true
            holders[key] = nil
            counts.linksRefused += 1
            holder.link.close()
        }
    }

    // MARK: who is near (§23.6)

    private func heard(near message: [UInt8]) {
        counts.nearHeard += 1
        far.add(message, now: Date())
        refreshReached()
        SuperDropBluetoothCenter.shared.farChanged()
    }

    /// Called once a second by the Bluetooth center's tick.
    func tick(bluetooth: SuperDropBluetoothCenter) {
        let now = Date()
        far.expire(now: now)
        refreshReached()
        expireSent(now: now)
        guard passesForOthers, bluetooth.canLink, let me = bluetooth.ownTokenNow else { return }
        guard now.timeIntervalSince(lastNear) >= SuperDropWhoIsNear.sendSeconds else { return }
        lastNear = now
        let measured = bluetooth.measuredTokens
        let learned = far.entries.values.flatMap { $0 }
        guard !(measured.isEmpty && learned.isEmpty) else { return }
        let message = SuperDropWhoIsNear.compose(me: me, measured: measured, learned: learned)
        guard let bytes = SuperDropWhoIsNear.encode(message) else { return }
        let frame = SuperDropPassOnLink.encode(whoIsNear: bytes)
        for target in nearest(bluetooth, excluding: [], limit: SuperDropPassOnLimits.concurrentPasses) {
            send(frame, toToken: target, bluetooth: bluetooth) { [weak self] in self?.counts.nearSent += 1 }
        }
    }

    /// The nearest tokens this Mac hears itself, computers with no direct network line first (§23.5: the passing on is for what the network does not reach; a computer that is on the network
    /// as well is used only when it is the nearest way on, because a computer that straddles two networks is exactly the one that carries a message from one to the other).
    private func nearest(_ bluetooth: SuperDropBluetoothCenter, excluding: Set<String>, limit: Int) -> [[UInt8]] {
        let own = bluetooth.ownTokenSet
        var measured: [String: Double] = [:]
        for m in bluetooth.measuredTokens { measured[SuperDropSignal.hex(m.token)] = m.metres }
        var candidates: [(hex: String, networked: Bool, metres: Double)] = []
        for hex in bluetooth.heardTokens where !own.contains(hex) && !excluding.contains(hex) {
            var networked = false
            if let text = bluetooth.resolve(token: hex), let id = SuperDropID.parse(text) { networked = SuperDropService.shared.endpoint(of: id) != nil }
            candidates.append((hex, networked, measured[hex] ?? 99))
        }
        candidates.sort { ($0.networked ? 1 : 0, $0.metres, $0.hex) < ($1.networked ? 1 : 0, $1.metres, $1.hex) }
        return candidates.prefix(limit).compactMap { SuperDropSignal.bytes(hex: $0.hex) }
    }

    /// One short link: write one frame, close after a moment (§23.5). At most `concurrentPasses` at a time: a periodic who-is-near is dropped when the places are taken
    /// (the next one comes in 15 s); an envelope waits its turn (a few at most), because dropping it would lose a question or an answer.
    private func send(_ frame: Data, toToken token: [UInt8], bluetooth: SuperDropBluetoothCenter, urgent: Bool = false, then done: @escaping @MainActor () -> Void = {}) {
        guard activePasses < SuperDropPassOnLimits.concurrentPasses else {
            if urgent, waitingPasses.count < 8 { waitingPasses.append { [weak self] in self?.send(frame, toToken: token, bluetooth: bluetooth, urgent: true, then: done) } }
            return
        }
        activePasses += 1
        bluetooth.openLink(toToken: token) { [weak self] link in
            guard let self else { return }
            guard let link else {
                self.counts.linksNotOpened += 1
                self.passFinished()
                return
            }
            link.send(frame)
            done()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                MainActor.assumeIsolated {
                    link.close()
                    self.passFinished()
                }
            }
        }
    }

    private func passFinished() {
        activePasses -= 1
        if !waitingPasses.isEmpty, activePasses < SuperDropPassOnLimits.concurrentPasses { waitingPasses.removeFirst()() }
    }

    // MARK: envelopes (§23.3, §23.7)

    func heard(envelope bytes: [UInt8]) {
        let bluetooth = SuperDropBluetoothCenter.shared
        let decision = relay.decide(
            bytes, now: Date(), myTokens: bluetooth.ownTokenSet, passesForOthers: passesForOthers,
            nobodyHere: SuperDropVisibilityCenter.currentMode == .nobody, anyoneToPassTo: bluetooth.canLink)
        counts.envelopesHeard += 1
        switch decision {
        case .open:
            counts.envelopesOpened += 1
            if case .success(let envelope) = SuperDropPassOnEnvelope.parse(bytes) { self.open(envelope) }
        case .pass(let next):
            counts.envelopesPassed += 1
            pass(next, bluetooth: bluetooth)
        case .drop(let why):
            counts.dropped[why.rawValue, default: 0] += 1
        }
    }

    /// Hand an envelope on: straight to the recipient when this Mac hears it itself, else to the nearest computers that are not on a network with it.
    func pass(_ envelope: SuperDropPassOnEnvelope, bluetooth: SuperDropBluetoothCenter) {
        let frame = SuperDropPassOnLink.encode(envelope: envelope.bytes)
        let wanted = SuperDropSignal.hex(envelope.header.recipient)
        if bluetooth.heardTokens.contains(wanted) {
            counts.passedDirect += 1
            send(frame, toToken: envelope.header.recipient, bluetooth: bluetooth, urgent: true)
            return
        }
        let others = nearest(bluetooth, excluding: [], limit: SuperDropPassOnLimits.concurrentPasses)
        if others.isEmpty { counts.passedToNobody += 1 }
        counts.passedViaNearest += others.count
        for token in others {
            send(frame, toToken: token, bluetooth: bluetooth, urgent: true)
        }
    }

    // MARK: far computers on the map (§23.2)

    /// The far computers this Mac may draw: tokens the passed-on messages name that resolve (the same resolver and epochs as a direct advertisement) to a computer this Mac TRUSTS
    /// and does not hear itself. Strangers are counted only.
    func refreshReached() {
        let bluetooth = SuperDropBluetoothCenter.shared
        let now = Date()
        let list = far.far(now: now, heard: bluetooth.heardTokens, mine: bluetooth.ownTokenSet)
        var out: [SuperDropID: Reach] = [:]
        var strangers = 0
        let trust = SuperDropTrust.shared
        for f in list {
            guard let text = bluetooth.resolve(token: f.token), let id = SuperDropID.parse(text), trust.isTrusted(id), !trust.isBlocked(id) else {
                strangers += 1
                continue
            }
            if let old = out[id], old.steps <= f.steps { continue }
            out[id] = Reach(relay: relayName(f.relay, bluetooth: bluetooth), steps: f.steps, token: SuperDropSignal.bytes(hex: f.token) ?? [], heardAt: f.heardAt)
        }
        if !helpAllowedToUse { out = [:] }
        if out != reachedNow { reachedNow = out; SuperDropService.shared.passOnChanged() }
        if strangers != strangersFar { strangersFar = strangers }
    }

    /// Asking through others also needs this Mac's own switch (§23.10: off = this Mac neither passes nor uses the passing on).
    var helpAllowedToUse: Bool { helpOn && SuperDropVisibilityCenter.currentMode != .nobody }

    private func relayName(_ token: String, bluetooth: SuperDropBluetoothCenter) -> String {
        guard let text = bluetooth.resolve(token: token), let id = SuperDropID.parse(text) else { return "" }
        if let peer = SuperDropService.shared.peers.first(where: { $0.id == id }), !peer.isOffline { return peer.hello.name }
        if SuperDropTrust.shared.isTrusted(id), let entry = SuperDropTrust.shared.book.trustedEntry(id), !entry.name.isEmpty { return entry.name }
        return ""
    }

    /// For the service's `applyRecords`: who is reached through whom.
    func reached() -> [SuperDropID: (relay: String, steps: Int)] { reachedNow.mapValues { ($0.relay, $0.steps) } }

    // MARK: the layout (§23.9)

    /// The extra edges for NB13's layout: the passed-on distances, weighted down per step (`factor`); the computer's own unresolved measured tokens anchor the relays.
    func layoutEdges(me: String, bluetooth: SuperDropBluetoothCenter) -> [(a: String, b: String, metres: Double, factor: Double)] {
        guard helpAllowedToUse else { return [] }
        let own = bluetooth.ownTokenSet
        func name(_ hex: String) -> String? {
            if own.contains(hex) { return me }
            return bluetooth.resolve(token: hex) ?? "tok:" + hex
        }
        var edges = far.edges(now: Date(), resolve: name)
        for m in bluetooth.measuredTokens {
            let hex = SuperDropSignal.hex(m.token)
            guard bluetooth.resolve(token: hex) == nil else { continue }
            edges.append((me, "tok:" + hex, m.metres, 1))
        }
        return edges
    }

    // MARK: test state (only counts for the carrier, §23.7)

    var testState: [String: Any] {
        var out: [String: Any] = [
            "helpOn": helpOn, "defaultChoice": isDefaultChoice, "passesForOthers": passesForOthers,
            "carrier": [
                "heard": counts.envelopesHeard, "passed": counts.envelopesPassed, "opened": counts.envelopesOpened,
                "nearHeard": counts.nearHeard, "nearSent": counts.nearSent, "linksCut": counts.linksCut, "silentEvicted": counts.silentEvicted, "linksRefused": counts.linksRefused, "linksNotOpened": counts.linksNotOpened, "passedDirect": counts.passedDirect, "passedViaNearest": counts.passedViaNearest, "passedToNobody": counts.passedToNobody, "activePasses": activePasses,
                "dropped": counts.dropped, "seen": relay.seen.count, "replay": replay.count,
            ] as [String: Any],
            "strangersFar": strangersFar,
        ]
        out["reached"] = reachedNow.map { id, r in ["id": id.string, "via": r.relay, "steps": r.steps] as [String: Any] }.sorted { ($0["id"] as? String ?? "") < ($1["id"] as? String ?? "") }
        out.merge(exchangeState) { a, _ in a }
        return out
    }
}
