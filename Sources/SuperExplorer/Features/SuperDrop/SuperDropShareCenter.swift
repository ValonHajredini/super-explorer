import AppKit
import CryptoKit
import Observation
import SuperExplorerCore
import SwiftUI

// NB14 (rule book §21): share a Wi-Fi with a trusted computer on another network. The Core does the crypto, the messages and the order of events
// (`SuperDropShareChannel`, `SuperDropShareMachine`); this file connects them to a radio link, a clock, the person's two presses and the Mac's Wi-Fi.
// **The password is in memory only as long as the machine needs it, and is never written, logged or put in a test's state** (§21.7).

/// One share, from either side. The sharer's is made when the person presses Share, the joiner's when a computer opens a link to this one.
@MainActor
@Observable
final class SuperDropShareSession: TransferQuestionCard, Identifiable {
    let id = UUID().uuidString
    let role: SuperDropShareMachine.Role
    private(set) var peer: SuperDropPerson
    private(set) var offer: SuperDropWifiOffer?
    private(set) var code: String?
    private(set) var myPress: Bool?
    private(set) var outcome: SuperDropShareOutcome?
    private(set) var phase = SuperDropShareMachine.Phase.idle
    /// The channel is up and the other computer is who it must be.
    private(set) var established = false
    /// A word of detail under "The password was not sent." (why the link could not be made, …).
    private(set) var note = ""
    /// The joiner: the secret arrived and this Mac is joining. The sharer: see `passwordWritten`.
    private(set) var secretArrived = false
    var dismissed = false

    @ObservationIgnored private var machine: SuperDropShareMachine?
    @ObservationIgnored private var channel: SuperDropShareChannel?
    @ObservationIgnored private var link: (any SuperDropRadioLink)?
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// §21.3: a channel whose handshake is not done within `handshakeMilliseconds` is cut off (either side).
    @ObservationIgnored private var handshakeTimer: Task<Void, Never>?
    static let handshakeMilliseconds = 10_000
    @ObservationIgnored private var notified = false
    /// The joiner pressed Join while Location was never answered: the card shows the reason and Continue (§21.8) before macOS asks.
    private(set) var locationPending = false
    /// The join failed while Location was off, so the words say where to turn it on.
    private(set) var locationRefused = false

    private static let unknown = SuperDropID(bytes: [UInt8](repeating: 0, count: 20))!

    // MARK: making one

    /// The sharer: the offer and the secret the person confirmed. Nothing travels yet.
    init(sharing offer: SuperDropWifiOffer, secret: SuperDropWifiSecret, to peer: SuperDropPerson, me: SuperDropID) {
        role = .sharer
        self.peer = peer
        self.offer = offer
        machine = SuperDropShareMachine(sharing: offer, secret: secret, me: me, peer: peer.id)
    }

    /// The joiner: a link opened by a computer nobody knows yet (the handshake tells who).
    init(joining link: any SuperDropRadioLink) {
        role = .joiner
        peer = SuperDropPerson(id: Self.unknown, name: "", os: .mac)
        self.link = link
    }

    // MARK: the link

    func startSharer(link: any SuperDropRadioLink, identity: P256.Signing.PrivateKey) {
        self.link = link
        let channel = SuperDropShareChannel(initiating: identity, expecting: peer.id)
        self.channel = channel
        wire(link)
        armTimer()
        armHandshakeTimer()
        do {
            for frame in try channel.start() { link.send(frame) }
        } catch { broken() }
    }

    func startJoiner(identity: P256.Signing.PrivateKey) {
        guard let link else { return }
        channel = SuperDropShareChannel(
            responding: identity,
            isAllowed: { id in MainActor.assumeIsolated { SuperDropTrust.shared.isTrusted(id) && !SuperDropTrust.shared.isBlocked(id) } })
        wire(link)
        armTimer()
        armHandshakeTimer()
    }

    private func armHandshakeTimer() {
        let ms = AppServices.shared.environment.superDropShareHandshakeMilliseconds ?? Self.handshakeMilliseconds
        handshakeTimer = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(ms))
            guard !Task.isCancelled, let self, !established, outcome == nil else { return }
            SuperDropShareCenter.shared.noteHandshakeTimeout()
            broken()
        }
    }

    private func wire(_ link: any SuperDropRadioLink) {
        link.onData = { [weak self] bytes in self?.received(bytes) }
        link.onClosed = { [weak self] in self?.broken() }
    }

    private func armTimer() {
        let ms = AppServices.shared.environment.superDropPairingMilliseconds ?? SuperDropPairCode.timeoutSeconds * 1000
        timer = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(ms))
            guard !Task.isCancelled else { return }
            self?.timedOut()
        }
    }

    private func received(_ bytes: [UInt8]) {
        guard outcome == nil, let channel else { return }
        do {
            let result = try channel.receive(bytes)
            for frame in result.frames { link?.send(frame) }
            if let who = result.established { becameEstablished(who) }
            for plain in result.plain {
                switch SuperDropShareMessages.decode(plain) {
                case .success(let message): feed(.received(message))
                case .failure: broken()
                }
            }
        } catch { broken() }
    }

    private func becameEstablished(_ who: SuperDropID) {
        established = true
        handshakeTimer?.cancel()
        let service = SuperDropService.shared
        let name = service.peers.first { $0.id == who }?.hello.name ?? SuperDropName.fallback(for: who)
        let os = service.peers.first { $0.id == who }?.hello.os ?? .mac
        peer = SuperDropPerson(id: who, name: SuperDropNotificationText.oneLine(name), os: os)
        switch role {
        case .sharer:
            feed(.start)
        case .joiner:
            guard let me = service.me?.id else { return broken() }
            machine = SuperDropShareMachine(joiningAs: me, peer: who)
            SuperDropShareCenter.shared.joinerEstablished(self)
        }
    }

    // MARK: the machine

    private func feed(_ event: SuperDropShareMachine.Event) {
        guard var current = machine else { return }
        let actions = current.handle(event)
        machine = current
        phase = current.phase
        apply(actions)
    }

    private func apply(_ actions: [SuperDropShareMachine.Action]) {
        for action in actions {
            switch action {
            case .send(let message): transmit(message)
            case .showOffer(let shown): offer = shown
            case .showCode(let text):
                code = text
                SuperDropShareCenter.shared.codeShown(self)
            case .join(let payload): join(payload)
            case .finish(let result): finish(result)
            }
        }
        SuperDropShareCenter.shared.changed()
    }

    private func transmit(_ message: SuperDropSharePlain) {
        guard let channel, let link else { return }
        var message = message
        if role == .sharer, case .pair(.pairOpen(let nonce)) = message, SuperDropShareCenter.shared.consumeCorruption() {
            // e2e only: the nonce that opens the commitment is not the one that was committed to, so the codes cannot agree (the seam of "wrong code")
            message = .pair(.pairOpen(nonce: nonce.hasPrefix("0") ? "1" + nonce.dropFirst() : "0" + nonce.dropFirst()))
        }
        var bytes = SuperDropShareMessages.encode(message)
        defer { for index in bytes.indices { bytes[index] = 0 } }
        do { link.send(try channel.send(bytes)) } catch { broken() }
    }

    private func join(_ payload: SuperDropWifiPayload) {
        secretArrived = true
        let platform = SuperDropShareCenter.shared.platform
        Task { [weak self] in
            let result = await platform.join(ssid: payload.offer.ssid, security: payload.offer.security, password: payload.secret)
            payload.secret.wipe()
            if result != nil, platform.locationState != .allowed { self?.locationRefused = true }
            self?.feed(.joinResult(result))
        }
    }

    private func finish(_ result: SuperDropShareOutcome) {
        guard outcome == nil else { return }
        outcome = result
        timer?.cancel()
        handshakeTimer?.cancel()
        SuperDropShareCenter.shared.finished(self)
        // the last frame (the joiner's "joined") is on its way: the link is closed a moment after it
        let link = self.link
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            link?.close()
        }
    }

    private func broken() {
        if machine == nil {
            // a link that never got as far as a handshake: nothing to show
            timer?.cancel()
            handshakeTimer?.cancel()
            link?.close()
            outcome = SuperDropShareOutcome(.notSent(.channelBroken))
            SuperDropShareCenter.shared.finished(self)
            return
        }
        feed(.closed)
    }

    private func timedOut() { if machine == nil { broken() } else { feed(.timeout) } }

    /// The sharer could not open a link at all.
    func linkUnavailable(_ text: String) {
        note = text
        outcome = SuperDropShareOutcome(.notSent(.channelBroken))
        timer?.cancel()
        SuperDropShareCenter.shared.finished(self)
    }

    // MARK: what the person does

    /// "They match" / "Join" (`true`) or "Cancel" / "Not Now" (`false`) — the second press of §21.6.
    func press(_ ok: Bool) {
        guard (needsPress || locationPending), outcome == nil else { return }
        if ok, role == .joiner, !locationPending, SuperDropShareCenter.shared.platform.locationState == .notDetermined {
            // the reason first, the system's question only after "Continue" (never a surprise)
            locationPending = true
            SuperDropShareCenter.shared.changed()
            return
        }
        locationPending = false
        myPress = ok
        feed(.press(ok))
    }

    /// "Continue" under the Location sentence: macOS asks now, and the join goes on whatever the answer (the words after a failure say what a refusal did).
    func continueAfterLocationReason() {
        guard locationPending, outcome == nil else { return }
        Task { [weak self] in
            _ = await SuperDropShareCenter.shared.platform.requestLocation()
            guard let self, outcome == nil, locationPending else { return }
            locationPending = false
            myPress = true
            feed(.press(true))
        }
    }

    /// Stops a share at any point before the password was sent (and, after it, stops waiting).
    func cancel() {
        guard outcome == nil else { return }
        if phase == .pairing, code != nil, myPress == nil { return press(false) }
        if machine == nil || machine?.phase == .idle {
            note = ""
            outcome = SuperDropShareOutcome(.notSent(.declinedByMe))
            timer?.cancel()
            link?.close()
            SuperDropShareCenter.shared.finished(self)
        } else {
            feed(.closed)
            link?.close()
        }
    }

    func dismiss() {
        dismissed = true
        SuperDropShareCenter.shared.changed()
    }

    // MARK: what it says

    var isActive: Bool { outcome == nil }
    var needsPress: Bool { outcome == nil && code != nil && myPress == nil && phase == .pairing }
    var waitsForThem: Bool { outcome == nil && myPress == true && phase == .pairing }
    var passwordWritten: Bool { machine?.passwordWritten ?? false }
    /// The one fact the tests and the person's words rest on: did the password leave (sharer) or arrive (joiner)?
    var passwordSent: Bool { outcome?.passwordSent ?? (role == .sharer ? passwordWritten : secretArrived) }

    var ssid: String { offer?.ssid ?? "" }

    var message: String {
        let name = peer.name
        if let outcome {
            switch outcome.kind {
            case .joined:
                if role == .sharer { return SuperDropShareText.sharedLine(ssid: ssid, computer: name) }
                return SuperDropShareText.joinedLine(ssid: ssid) + (offer?.portal == true ? " " + SuperDropShareText.portalAfterJoin : "")
            case .notSent:
                return note.isEmpty ? SuperDropShareText.notSent : SuperDropShareText.notSent + " " + note
            case .joinFailed(let failure):
                if role == .sharer { return SuperDropShareText.sharerJoinFailure(failure, ssid: ssid, computer: name) }
                let words = SuperDropShareText.joinFailure(failure, ssid: ssid)
                return locationRefused && (failure == .notFound || failure == .failed) ? words + " " + SuperDropShareText.joinerLocationRefused : words
            case .sentUnconfirmed:
                return String(localized: "The password was sent, but \(name) did not say whether it joined “\(ssid)”.")
            }
        }
        switch role {
        case .sharer:
            if !established { return String(localized: "Connecting to \(name) over Bluetooth…") }
            if let code {
                if myPress == true { return SuperDropShareText.waitingForThem(computer: name) }
                return String(localized: "Check that \(name) shows the same code.")
            }
            if passwordWritten { return String(localized: "Waiting for \(name) to join “\(ssid)”…") }
            return String(localized: "Waiting for \(name)…")
        case .joiner:
            if locationPending { return SuperDropShareText.joinerLocationSentence }
            if secretArrived { return String(localized: "Joining “\(ssid)”…") }
            if myPress == true { return String(localized: "Waiting for \(name) to send the Wi-Fi…") }
            if code != nil { return String(localized: "Check that \(name) shows the same code.") }
            return String(localized: "Getting a code…")
        }
    }

    var title: String {
        switch role {
        case .sharer: String(localized: "Share the Wi-Fi “\(ssid)” with \(peer.name)")
        case .joiner: SuperDropShareText.joinTitle(computer: peer.name, ssid: ssid)
        }
    }

    // TransferQuestionCard
    var questionID: String { "wifi:" + id }
    var questionTitle: String { title }
    func makeCard() -> AnyView { AnyView(SuperDropShareCard(session: self, style: .popover)) }

    var testState: [String: Any] {
        var kind = "active"
        if let outcome {
            switch outcome.kind {
            case .joined: kind = "joined"
            case .notSent(let reason): kind = "notSent:\(reason)"
            case .joinFailed(let failure): kind = "joinFailed:\(failure)"
            case .sentUnconfirmed: kind = "sentUnconfirmed"
            }
        }
        return [
            "id": id, "role": role == .sharer ? "sharer" : "joiner", "peer": peer.name, "peerID": peer.id.string, "ssid": ssid,
            "security": offer.map { $0.security == .open ? "open" : "personal" } ?? "", "portal": offer?.portal ?? false,
            "code": code ?? "", "myPress": myPress.map { $0 ? "yes" : "no" } ?? "", "phase": String(describing: phase), "outcome": kind,
            "locationPending": locationPending, "locationRefused": locationRefused, "passwordSent": passwordSent, "message": message, "needsPress": needsPress, "established": established, "dismissed": dismissed,
        ]
    }
}

// MARK: the center

@MainActor
@Observable
final class SuperDropShareCenter {
    static let shared = SuperDropShareCenter()

    /// The sessions of this run that have a card (sharer: from Share; joiner: once the handshake proved who it is). The last 8.
    private(set) var sessions: [SuperDropShareSession] = []
    /// The sheet that is up, if any.
    private(set) var draft: SuperDropShareDraft?
    /// e2e only: the sharer opens the pairing with a nonce that is not the committed one (a "wrong code").
    private(set) var corruptsNonce = false
    @ObservationIgnored private var joiners: [SuperDropShareSession] = []
    @ObservationIgnored private var notified: Set<String> = []
    @ObservationIgnored private(set) var sheetsShown = 0
    @ObservationIgnored private(set) var refusedLinks = 0

    @ObservationIgnored lazy var platform: any SuperDropWifiPlatform = SuperDropWifiPlatforms.make(environment: AppServices.shared.environment)
    @ObservationIgnored lazy var keychain: any SuperDropWifiKeychain = SuperDropWifiKeychains.make(environment: AppServices.shared.environment)

    private init() {}

    var cards: [SuperDropShareSession] { sessions.filter { !$0.dismissed } }
    var needingAnswer: [SuperDropShareSession] { sessions.filter { $0.needsPress } }

    // MARK: who may be shared with (§21.1)

    /// Only a trusted computer this one sees "On another network".
    func canShare(to id: SuperDropID) -> Bool {
        let trust = SuperDropTrust.shared
        guard trust.isTrusted(id), !trust.isBlocked(id) else { return false }
        // one share at a time with one computer: while a card for it is still open there is nothing more to share
        if sessions.contains(where: { $0.isActive && $0.peer.id == id }) { return false }
        return SuperDropService.shared.peers.first { $0.id == id }?.anotherNetwork == true
    }

    // MARK: sharing

    /// "Share Wi-Fi…": the sheet, on the window that shows the map. Nothing travels yet.
    func beginShare(to id: SuperDropID) {
        guard canShare(to: id), draft == nil, let peer = SuperDropService.shared.peers.first(where: { $0.id == id }) else { return }
        guard let window = AppServices.shared.windows.focused?.window ?? NSApp.windows.first(where: { $0.isVisible && $0.windowController is BrowserWindowController }),
            window.attachedSheet == nil, let presenter = window.contentViewController
        else { return }
        let person = SuperDropPerson(id: id, name: SuperDropNotificationText.oneLine(peer.hello.name), os: peer.hello.os)
        let draft = SuperDropShareDraft(peer: person)
        self.draft = draft
        sheetsShown += 1
        let host = NSHostingController(rootView: SuperDropShareSheetView(draft: draft))
        host.preferredContentSize = NSSize(width: 460, height: 430)
        draft.close = { [weak self, weak presenter, weak host] in
            if let host { presenter?.dismiss(host) }
            self?.draft = nil
        }
        presenter.presentAsSheet(host)
        draft.begin()
    }

    /// The person pressed Share on the sheet. The link opens now; the password still waits for both presses.
    func start(sharing offer: SuperDropWifiOffer, secret: SuperDropWifiSecret, to peer: SuperDropPerson) {
        let service = SuperDropService.shared
        guard let me = service.me?.id, let identity = service.identityKey else { secret.wipe(); return }
        let session = SuperDropShareSession(sharing: offer, secret: secret, to: peer, me: me)
        add(session)
        SuperDropBluetoothCenter.shared.openLink(to: peer.id) { [weak session] link in
            guard let session else { return }
            guard let link else {
                session.linkUnavailable(String(localized: "Couldn’t open a Bluetooth connection to \(peer.name)."))
                return
            }
            session.startSharer(link: link, identity: identity)
        }
    }

    private func add(_ session: SuperDropShareSession) {
        sessions.append(session)
        if sessions.count > 8 { sessions.removeFirst(sessions.count - 8) }
        changed()
    }

    // MARK: being shared with

    /// A computer opened a link to this one (the radio's `onIncomingLink`). Nothing shows until the handshake proves it is a trusted computer.
    func incoming(link: any SuperDropRadioLink) {
        // §21.3: one share to receive at a time, and nothing else is looked at while a computer nobody proved yet holds the channel
        let busy = !joiners.isEmpty || sessions.contains { $0.role == .joiner && $0.isActive }
        guard !busy, SuperDropBluetoothCenter.shared.sharingAllowed,
              let identity = SuperDropService.shared.identityKey, SuperDropService.shared.me != nil else {
            refusedLinks += 1
            link.close()
            return
        }
        let session = SuperDropShareSession(joining: link)
        joiners.append(session)
        session.startJoiner(identity: identity)
    }

    fileprivate func joinerEstablished(_ session: SuperDropShareSession) {
        joiners.removeAll { $0 === session }
        add(session)
    }

    fileprivate func codeShown(_ session: SuperDropShareSession) {
        guard session.role == .joiner, let offer = session.offer, let code = session.code, !notified.contains(session.id) else { return }
        notified.insert(session.id)
        let notifications = SuperDropNotifications.shared
        // a notification only for a person who is not looking at the app (NB3's rule), never with the password in it
        guard !notifications.appIsActive || !notifications.hasWindow else { return }
        notifications.notifier.post(
            .wifiShare(id: session.id, sharer: session.peer.name, peer: session.peer.id.string, ssid: offer.ssid, code: code))
    }

    fileprivate func finished(_ session: SuperDropShareSession) {
        joiners.removeAll { $0 === session }
        SuperDropNotifications.shared.notifier.remove(ids: [session.id])
        changed()
    }

    func session(id: String) -> SuperDropShareSession? { sessions.first { $0.id == id } }

    func changed() { SuperDropExchanges.shared.questionsChanged() }

    // MARK: test seams (e2e only)

    private(set) var handshakeTimeouts = 0
    fileprivate func noteHandshakeTimeout() { handshakeTimeouts += 1 }
    /// NB16: the link dispatcher (which sees a link first) turns a link away or cuts a silent one with NB14's own counters, so §21.3's behaviour is unchanged.
    func noteRefusedLink() { refusedLinks += 1 }
    func noteSilentLinkCut() { handshakeTimeouts += 1 }

    func corruptNextNonce() { corruptsNonce = true }

    /// True once for the share that was marked, then the seam is spent.
    fileprivate func consumeCorruption() -> Bool {
        defer { corruptsNonce = false }
        return corruptsNonce
    }

    var testState: [String: Any] {
        var state: [String: Any] = [
            "sessions": sessions.map(\.testState), "sheetsShown": sheetsShown, "refusedLinks": refusedLinks, "handshakeTimeouts": handshakeTimeouts,
            "platform": SuperDropShareCenter.platformState(platform), "keychain": SuperDropShareCenter.keychainState(keychain),
            "corruptsNonce": corruptsNonce,
        ]
        if let draft { state["sheet"] = draft.testState }
        return state
    }

    private static func platformState(_ platform: any SuperDropWifiPlatform) -> [String: Any] {
        var state: [String: Any] = ["name": platform.name, "location": platform.locationState.rawValue]
        if let fake = platform as? SuperDropFolderWifi {
            state["joinRequests"] = fake.joinRequests
            state["joined"] = fake.joined
            state["failures"] = fake.failures
            state["locationAsks"] = fake.locationAsks
        }
        return state
    }

    private static func keychainState(_ keychain: any SuperDropWifiKeychain) -> [String: Any] {
        var state: [String: Any] = ["name": keychain.name, "available": keychain.isAvailable]
        if let fake = keychain as? SuperDropFakeWifiKeychain {
            state["saves"] = fake.saves
            state["names"] = fake.names
        }
        return state
    }
}
