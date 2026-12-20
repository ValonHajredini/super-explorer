import CryptoKit
import Foundation

// NB9 (rule book §16): who can see this Mac. Everything here is pure; the app and the login helper both use it.

/// The three choices (§16.1), made for one network.
public enum SuperDropVisibility: String, Codable, CaseIterable, Sendable {
    /// "Everyone here": announced with its name, any computer may ask.
    case everyone
    /// "Only computers I trust": announced without a name; only computers the person trusts see it and may ask.
    case trusted
    /// "Nobody": not announced; new questions from anyone are refused. Sending from this Mac still works.
    case nobody

    /// The hello this mode announces (§16.2); `nil` = nothing is announced at all.
    public var wire: SuperDropWireVisibility? {
        switch self {
        case .everyone: .everyone
        case .trusted: .trustedOnly
        case .nobody: nil
        }
    }

    /// What the map says under this computer's own node (§16.1).
    public var stateText: String {
        switch self {
        case .everyone: String(localized: "Visible to everyone")
        case .trusted: String(localized: "Only computers you trust")
        case .nobody: String(localized: "Hidden")
        }
    }

    /// The word of the choice in a menu or a pop-up.
    public var choiceText: String {
        switch self {
        case .everyone: String(localized: "Everyone here")
        case .trusted: String(localized: "Only computers I trust")
        case .nobody: String(localized: "Nobody")
        }
    }
}

/// What a reader does with a hello it found (§16.3).
public enum SuperDropReader {
    /// The hello to draw, or `nil` = do not draw this computer at all. A computer that shows itself to trusted computers only (`vis=trusted`) is drawn **only if this Mac
    /// trusts its ID**, and then under **the name stored when it was trusted** (its hello carries none); anybody else — everyone-visible computers, older apps
    /// that do not know the key — is drawn as before. A blocked computer that asks to be trusted-only is not drawn (it is not trusted).
    public static func shown(_ hello: SuperDropHello, trust book: SuperDropTrustBook) -> SuperDropHello? {
        guard hello.visibility == .trustedOnly else { return hello }
        guard let entry = book.trustedEntry(hello.id) else { return nil }
        var shown = hello
        shown.name = entry.name.isEmpty ? SuperDropName.fallback(for: hello.id) : entry.name
        return shown
    }
}

/// Whether this Mac lets a computer's question (or pairing request, or resumption of a paused transfer) in at all (§16.4). **A refusal here is the stranger limit's answer**
/// — the same wire message as NB7's "ask again later" — so nobody learns the mode from it, and nothing of it reaches the person.
public enum SuperDropVisibilityGate {
    public static let refusalWaitSeconds = SuperDropStrangerLimits.windowSeconds

    public static func allows(_ mode: SuperDropVisibility, peer: SuperDropID, trust book: SuperDropTrustBook) -> Bool {
        switch mode {
        case .everyone: true
        case .trusted: book.isTrusted(peer)
        case .nobody: false
        }
    }
}

/// "Accept without asking" (§16.7): only for a computer the person trusts **and** switched it on for, and only by the ID the TLS handshake proved — never by name.
public enum SuperDropAutoAccept {
    public static func applies(to provenPeer: SuperDropID, trust book: SuperDropTrustBook) -> Bool {
        !book.isBlocked(provenPeer) && book.trustedEntry(provenPeer)?.acceptWithoutAsking == true
    }
}

// MARK: networks

/// One network this Mac has seen and what the person chose there (§16.5). The fingerprint is a hash that is never shown or sent.
public struct SuperDropNetworkChoice: Codable, Equatable, Sendable {
    public var fingerprint: String
    public var mode: SuperDropVisibility
    public var lastSeen: Date

    public init(fingerprint: String, mode: SuperDropVisibility, lastSeen: Date) {
        self.fingerprint = fingerprint
        self.mode = mode
        self.lastSeen = lastSeen
    }
}

/// What the Mac knows about the network it is on now.
public struct SuperDropVisibilityState: Equatable, Sendable {
    public var mode: SuperDropVisibility
    /// The person has not chosen for this network yet: it starts as "Nobody" and the map asks once.
    public var isNew: Bool
    /// A router is there but its hardware address is not known yet (§16.5): nothing is announced, nobody is asked, and the Mac looks again in a moment.
    public var isPending: Bool
    public init(mode: SuperDropVisibility, isNew: Bool, isPending: Bool = false) {
        self.mode = mode
        self.isNew = isNew
        self.isPending = isPending
    }
}

extension SuperDropVisibility {
    /// 0 = shows least. **The most restrictive wins** when the Mac is on several networks (§16.5).
    public var openness: Int {
        switch self {
        case .nobody: 0
        case .trusted: 1
        case .everyone: 2
        }
    }
}

/// The short list of networks (§16.5): at most `maxNetworks`, the one seen longest ago goes first. A damaged entry is dropped, a damaged file is an empty list
/// (every network is then new: it asks again, it never guesses a wider choice).
public struct SuperDropNetworkBook: Codable, Equatable, Sendable {
    public static let maxNetworks = 32
    public var networks: [SuperDropNetworkChoice] = []

    public init(networks: [SuperDropNetworkChoice] = []) {
        self.networks = networks
        normalize()
    }

    private enum CodingKeys: String, CodingKey { case networks }
    private struct Lossy: Decodable {
        let choice: SuperDropNetworkChoice?
        init(from decoder: Decoder) throws { choice = try? SuperDropNetworkChoice(from: decoder) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        networks = ((try? c.decodeIfPresent([Lossy].self, forKey: .networks)) ?? []).compactMap(\.choice)
        normalize()
    }

    private mutating func normalize() {
        var seen = Set<String>()
        networks = networks.filter { SuperDropNetworkFingerprint.isFingerprint($0.fingerprint) && seen.insert($0.fingerprint).inserted }
        if networks.count > Self.maxNetworks {
            networks = Array(networks.sorted { $0.lastSeen > $1.lastSeen }.prefix(Self.maxNetworks))
        }
    }

    public func choice(for fingerprint: String?) -> SuperDropNetworkChoice? {
        guard let fingerprint else { return nil }
        return networks.first { $0.fingerprint == fingerprint }
    }

    /// The mode on `fingerprint` and whether the person was never asked there. **Unknown and unreadable networks are "Nobody", asked.** `unlisted` is what a network
    /// that is not in the list starts as (the e2e stand-in starts as everyone, so no other test meets a question).
    public func state(for fingerprint: String?, unlisted: SuperDropVisibility = .nobody) -> SuperDropVisibilityState {
        if let choice = choice(for: fingerprint) { return SuperDropVisibilityState(mode: choice.mode, isNew: false) }
        return SuperDropVisibilityState(mode: unlisted, isNew: unlisted == .nobody)
    }

    /// The state on every network the Mac is on at once (§16.5): **each is looked at on its own and the most restrictive mode rules**; the person is asked while any of them
    /// is unanswered; a network still "pending" shows nothing and asks nothing yet (`pendingExpired` = it took too long: it counts as one that cannot be told).
    /// `unknownChoice` is the answer the person gave in this run for networks that cannot be told (nothing to remember them by). No network at all = nothing to be visible on.
    public func state(for links: [SuperDropNetworkLink], unlisted: SuperDropVisibility = .nobody, unknownChoice: SuperDropVisibility? = nil, pendingExpired: Bool = false) -> SuperDropVisibilityState {
        guard !links.isEmpty else { return SuperDropVisibilityState(mode: .nobody, isNew: false) }
        var mode = SuperDropVisibility.everyone
        var isNew = false
        var isPending = false
        for link in links {
            let one: SuperDropVisibilityState
            if link.isPending && !pendingExpired {
                one = SuperDropVisibilityState(mode: .nobody, isNew: false, isPending: true)
                isPending = true
            } else if let fingerprint = link.fingerprint {
                one = state(for: fingerprint, unlisted: unlisted)
            } else if let unknownChoice {
                one = SuperDropVisibilityState(mode: unknownChoice, isNew: false)
            } else {
                one = SuperDropVisibilityState(mode: unlisted, isNew: unlisted == .nobody)
            }
            if one.mode.openness < mode.openness { mode = one.mode }
            if one.isNew { isNew = true }
        }
        return SuperDropVisibilityState(mode: mode, isNew: isNew, isPending: isPending)
    }

    /// Remember the person's choice for this network. No fingerprint = nothing to remember it by (the caller keeps it for this run only).
    public mutating func set(_ mode: SuperDropVisibility, for fingerprint: String?, now: Date) {
        guard let fingerprint, SuperDropNetworkFingerprint.isFingerprint(fingerprint) else { return }
        if let index = networks.firstIndex(where: { $0.fingerprint == fingerprint }) {
            networks[index].mode = mode
            networks[index].lastSeen = now
        } else {
            networks.append(SuperDropNetworkChoice(fingerprint: fingerprint, mode: mode, lastSeen: now))
        }
        normalize()
    }

    /// The Mac is on this network now (keeps a network that is used from being forgotten). `true` when something changed.
    @discardableResult
    public mutating func touch(_ fingerprint: String?, now: Date, minimumGap: TimeInterval = 3600) -> Bool {
        guard let fingerprint, let index = networks.firstIndex(where: { $0.fingerprint == fingerprint }),
            now.timeIntervalSince(networks[index].lastSeen) >= minimumGap
        else { return false }
        networks[index].lastSeen = now
        return true
    }
}

/// Where the list lives: settings namespace `superdrop-visibility`. **The app writes it; the login helper only reads** (`readOnly`), and works out the network itself.
public struct SuperDropVisibilityStore: Sendable {
    public static let namespace = "superdrop-visibility"
    private let settings: SettingsStore
    public let readOnly: Bool

    public init(settings: SettingsStore, readOnly: Bool = false) {
        self.settings = settings
        self.readOnly = readOnly
    }

    public func book() -> SuperDropNetworkBook { settings.get(Self.namespace, fallback: SuperDropNetworkBook()) }

    @discardableResult
    public func update(_ change: (inout SuperDropNetworkBook) -> Void) -> SuperDropNetworkBook {
        var book = book()
        guard !readOnly else { return book }
        let before = book
        change(&book)
        if book != before { try? settings.set(Self.namespace, book) }
        return book
    }
}

/// Which network this is, as a fingerprint text (or nil: it cannot be told). Live = the system's own record of the main network service
/// (`SuperDropNetworkProbe`); under e2e a test names it with `SE_SUPERDROP_NETWORK_ID` or the file `<user data>/superdrop/e2e-network-id` (a command writes it, so the app
/// and its helper see the same one). **An e2e app with neither has a fixed network that starts as "Everyone here"**, so a test that is not about visibility never meets the question.
public struct SuperDropNetworkIdentity: Sendable {
    /// Every network the Mac is on, the primary one first (§16.5).
    public var links: [SuperDropNetworkLink]
    /// What a network not in the list starts as.
    public var unlisted: SuperDropVisibility

    /// The primary network's fingerprint.
    public var fingerprint: String? { links.first?.fingerprint }

    public init(fingerprint: String?, unlisted: SuperDropVisibility = .nobody) {
        self.links = [SuperDropNetworkLink(fingerprint: fingerprint)]
        self.unlisted = unlisted
    }

    public init(links: [SuperDropNetworkLink], unlisted: SuperDropVisibility = .nobody) {
        self.links = links
        self.unlisted = unlisted
    }

    /// The fingerprint of a test network name: the same shape as a real one. `none` (or empty) is a network that cannot be fingerprinted.
    public static func testFingerprint(_ name: String) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != "none" else { return nil }
        return SHA256.hash(data: Data("sd-net-e2e|\(name)".utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    public static let e2eDefault = SuperDropNetworkIdentity(fingerprint: testFingerprint("default"), unlisted: .everyone)

    /// The file a test command writes to change the network (`<user data>/superdrop/e2e-network-id`).
    public static func e2eFile(userData: URL) -> URL { userData.appendingPathComponent("superdrop/e2e-network-id") }

    /// Blocking when live (a read of the system's dynamic store): call off the main thread, or accept a millisecond.
    public static func current(environment: AppEnvironment) -> SuperDropNetworkIdentity {
        guard environment.isE2E else {
            return SuperDropNetworkIdentity(links: SuperDropNetworkProbe.readAll().map { SuperDropNetworkFingerprint.link($0) })
        }
        if let text = try? String(contentsOf: e2eFile(userData: environment.userData), encoding: .utf8) { return testIdentity(text) }
        if let id = environment.superDropNetworkID { return testIdentity(id) }
        return e2eDefault
    }

    /// A test network: one name, or several separated by commas (the Mac is on all of them). `none` cannot be told, `pending` is not known yet, `offline` is no network at all.
    public static func testIdentity(_ text: String) -> SuperDropNetworkIdentity {
        let names = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if names.isEmpty { return SuperDropNetworkIdentity(links: [.unknown]) }
        if names == ["offline"] { return SuperDropNetworkIdentity(links: []) }
        return SuperDropNetworkIdentity(links: names.map { $0 == "pending" ? .pending : SuperDropNetworkLink(fingerprint: testFingerprint($0)) })
    }
}

/// NB9: the mode this Mac shows itself in right now, from the list and the network it is on (the app and the helper take the same decision).
public struct SuperDropVisibilityResolver: Sendable {
    public let store: SuperDropVisibilityStore
    public let environment: AppEnvironment

    public init(store: SuperDropVisibilityStore, environment: AppEnvironment) {
        self.store = store
        self.environment = environment
    }

    public func resolve(unknownChoice: SuperDropVisibility? = nil, pendingExpired: Bool = false) -> (identity: SuperDropNetworkIdentity, state: SuperDropVisibilityState) {
        let identity = SuperDropNetworkIdentity.current(environment: environment)
        return (identity, store.book().state(for: identity.links, unlisted: identity.unlisted, unknownChoice: unknownChoice, pendingExpired: pendingExpired))
    }
}
