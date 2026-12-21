import Foundation
import Synchronization

/// NB7 (rule book §14.8): one computer the person trusted or blocked — its full ID, the name it had and since when.
public struct SuperDropTrustEntry: Codable, Equatable, Sendable {
    public var id: SuperDropID
    public var name: String
    public var since: Date
    /// NB9 (rule book §16.7): questions from this trusted computer are accepted without a card. Off unless the person switched it on; lost with the entry when
    /// the computer is no longer trusted. (Always false for a blocked entry.)
    public var acceptWithoutAsking: Bool
    /// NB16 (rule book §14.12, §23.9): the computer's public key (65 bytes, X9.63), kept **only if it hashes to `id`** — what a sealed, passed-on question is addressed
    /// with. It was proved on an authenticated TLS line (§14.5) and goes with the entry (Stop Trusting and Block keep it; an entry without one cannot be asked through others).
    public private(set) var key: [UInt8]?

    public init(id: SuperDropID, name: String, since: Date, acceptWithoutAsking: Bool = false, key: [UInt8]? = nil) {
        self.id = id
        self.name = Self.stored(name)
        self.since = since
        self.acceptWithoutAsking = acceptWithoutAsking
        self.key = Self.checked(key, for: id)
    }

    /// The key only when it is the one the ID is the hash of: a key that is not is never stored (the entry is then as it was before NB16).
    public static func checked(_ key: [UInt8]?, for id: SuperDropID) -> [UInt8]? {
        guard let key, key.count == 65, key[0] == 4, SuperDropID.make(publicKeyX963: Data(key)) == id else { return nil }
        return key
    }

    /// Record a key proved on a line. `true` when the entry now holds it (was missing, or was another key — which cannot hash to the same ID).
    @discardableResult
    public mutating func setKey(_ candidate: [UInt8]) -> Bool {
        guard let checked = Self.checked(candidate, for: id) else { return false }
        key = checked
        return true
    }

    /// A name as it is kept and shown in the lists: cleaned the way every name from the wire is (§5) and short.
    public static func stored(_ name: String) -> String { String(SuperDropName.clean(name).prefix(maxNameLength)) }
    public static let maxNameLength = 80

    private enum CodingKeys: String, CodingKey { case id, name, since, acceptWithoutAsking, key }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = SuperDropID.parse(try c.decode(String.self, forKey: .id)) else { throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "not an ID") }
        self.id = id
        name = Self.stored((try? c.decodeIfPresent(String.self, forKey: .name)) ?? "")
        since = Date(timeIntervalSince1970: (try? c.decodeIfPresent(Double.self, forKey: .since)) ?? 0)
        // a file written before NB9 has no such key: off
        acceptWithoutAsking = ((try? c.decodeIfPresent(Bool.self, forKey: .acceptWithoutAsking)) ?? false) ?? false
        // a file written before NB16 has no key; a key that does not hash to the ID is dropped, never trusted
        let text = (try? c.decodeIfPresent(String.self, forKey: .key)) ?? nil
        key = Self.checked(text.flatMap { SuperDropHex.decode($0) }, for: id)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id.string, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(since.timeIntervalSince1970.rounded(), forKey: .since)
        if acceptWithoutAsking { try c.encode(true, forKey: .acceptWithoutAsking) }
        if let key { try c.encode(SuperDropHex.encode(key), forKey: .key) }
    }
}

/// The two lists (§14.8). A computer is in at most one of them, and each list holds at most `maxEntries`. Decoding is lossy: a damaged entry is
/// dropped, a damaged file is two empty lists — it never crashes and never makes anybody trusted. **A file that lost something is reported**
/// (`SuperDropTrustStore.read()`: `lostEntries` / `isUnreadable`), kept as a copy before the app writes over it, and the person is told (§14.10).
public struct SuperDropTrustBook: Codable, Equatable, Sendable {
    public var trusted: [SuperDropTrustEntry] = []
    public var blocked: [SuperDropTrustEntry] = []

    public init(trusted: [SuperDropTrustEntry] = [], blocked: [SuperDropTrustEntry] = []) {
        self.trusted = trusted
        self.blocked = blocked
        normalize()
    }

    private enum CodingKeys: String, CodingKey { case trusted, blocked }
    private struct Lossy: Decodable {
        let entry: SuperDropTrustEntry?
        init(from decoder: Decoder) throws { entry = try? SuperDropTrustEntry(from: decoder) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        trusted = ((try? c.decodeIfPresent([Lossy].self, forKey: .trusted)) ?? []).compactMap(\.entry)
        blocked = ((try? c.decodeIfPresent([Lossy].self, forKey: .blocked)) ?? []).compactMap(\.entry)
        normalize()
    }

    /// No computer twice; a computer that is on both lists is blocked (the safer reading).
    private mutating func normalize() {
        var seen = Set<SuperDropID>()
        blocked = Array(blocked.filter { seen.insert($0.id).inserted }.prefix(Self.maxEntries))
        trusted = Array(trusted.filter { seen.insert($0.id).inserted }.prefix(Self.maxEntries))
    }

    /// The most computers either list keeps (the file is read at every question: it stays small whatever is put in it).
    public static let maxEntries = 2000

    public func isTrusted(_ id: SuperDropID) -> Bool { trusted.contains { $0.id == id } }
    public func isBlocked(_ id: SuperDropID) -> Bool { blocked.contains { $0.id == id } }
    public func trustedEntry(_ id: SuperDropID) -> SuperDropTrustEntry? { trusted.first { $0.id == id } }

    /// Both pressed "They match" (§14.5). Keeps the date of an earlier trust; a blocked computer is unblocked by it.
    public mutating func trust(_ id: SuperDropID, name: String, now: Date, key: [UInt8]? = nil) {
        // a key kept on the blocked entry goes with the computer when it is trusted again
        let earlier = blocked.first { $0.id == id }?.key
        blocked.removeAll { $0.id == id }
        if let index = trusted.firstIndex(where: { $0.id == id }) {
            trusted[index].name = SuperDropTrustEntry.stored(name)
            if let key { trusted[index].setKey(key) }
        } else if trusted.count < Self.maxEntries {
            trusted.append(SuperDropTrustEntry(id: id, name: name, since: now, key: key ?? earlier))
        }
    }

    /// NB16 (§23.9): a key proved on an authenticated line for a computer that is trusted (or blocked, which keeps it for a later trust). `true` when the book changed.
    @discardableResult
    public mutating func noteKey(_ id: SuperDropID, key: [UInt8]) -> Bool {
        if let index = trusted.firstIndex(where: { $0.id == id }), trusted[index].key != key { return trusted[index].setKey(key) }
        if let index = blocked.firstIndex(where: { $0.id == id }), blocked[index].key != key { return blocked[index].setKey(key) }
        return false
    }

    public mutating func stopTrusting(_ id: SuperDropID) { trusted.removeAll { $0.id == id } }

    /// NB9: "Accept without asking" for a trusted computer. Nothing happens for a computer that is not trusted (the switch lives in its entry).
    public mutating func setAcceptWithoutAsking(_ id: SuperDropID, _ on: Bool) {
        guard let index = trusted.firstIndex(where: { $0.id == id }) else { return }
        trusted[index].acceptWithoutAsking = on
    }

    public mutating func block(_ id: SuperDropID, name: String, now: Date) {
        let key = trusted.first { $0.id == id }?.key
        trusted.removeAll { $0.id == id }
        if !isBlocked(id), blocked.count < Self.maxEntries { blocked.append(SuperDropTrustEntry(id: id, name: name, since: now, key: key)) }
    }

    public mutating func unblock(_ id: SuperDropID) { blocked.removeAll { $0.id == id } }

    /// A trusted computer that renames itself keeps its place and shows its new name (§14.5). `true` when something changed.
    @discardableResult
    public mutating func noteName(_ id: SuperDropID, name: String) -> Bool {
        let name = SuperDropTrustEntry.stored(name)
        guard let index = trusted.firstIndex(where: { $0.id == id }), trusted[index].name != name, !name.isEmpty else { return false }
        trusted[index].name = name
        return true
    }

    /// §14.9: a computer that is NOT trusted but calls itself what a trusted one is called. Returns that trusted entry (the name the person trusts),
    /// or nil. Names are compared the way §11.5 compares two names (one key for both systems) after the white space is trimmed.
    public func lookalike(of id: SuperDropID, name: String) -> SuperDropTrustEntry? {
        guard !isTrusted(id) else { return nil }
        let key = Self.nameKey(name)
        guard !key.isEmpty else { return nil }
        return trusted.first { Self.nameKey($0.name) == key }
    }

    public static func nameKey(_ name: String) -> String { SuperDropNameRules.collisionKey(SuperDropName.clean(name)) }
}

/// What reading the file found (§14.10).
public struct SuperDropTrustReading: Equatable, Sendable {
    public var book: SuperDropTrustBook
    /// The file exists but is not the two lists at all (not JSON, not an object, a list that is not a list).
    public var isUnreadable = false
    /// Entries of a readable file that could not be read (a bad ID, not an object): each is a computer that may have been trusted or blocked.
    public var lostEntries = 0
    /// Something the person has to be told: the lists are not what was saved.
    public var isDamaged: Bool { isUnreadable || lostEntries > 0 }
}

/// Where the lists live: settings namespace `superdrop-trust`, one file (0600 in the 0700 settings folder, replaced atomically by `SettingsStore`).
/// **The app writes it; the login helper only reads** (`readOnly`). The file is read at every look (it is small) so a change of the app reaches the helper without a signal.
///
/// **A damaged file fails safe and never silently (§14.10).** Nobody is trusted from what could not be read, and the file is not thrown away: the first write over a
/// damaged file keeps it as `superdrop-trust.damaged.json` beside it (never overwritten, so the first evidence stays), and `read()` says the file was damaged so the app
/// shows a line in Settings ▸ Super Drop ("a computer you blocked may be allowed to ask again"). What could not be read is not guessed.
public struct SuperDropTrustStore: Sendable {
    public static let namespace = "superdrop-trust"
    public static let damagedCopyNamespace = "superdrop-trust.damaged"
    private let settings: SettingsStore
    public let readOnly: Bool

    public init(settings: SettingsStore, readOnly: Bool = false) {
        self.settings = settings
        self.readOnly = readOnly
    }

    private struct Raw: Decodable {
        struct Lossy: Decodable {
            let entry: SuperDropTrustEntry?
            init(from decoder: Decoder) throws { entry = try? SuperDropTrustEntry(from: decoder) }
        }
        let trusted: [Lossy]?
        let blocked: [Lossy]?
    }

    private var url: URL? { try? settings.fileURL(Self.namespace) }

    /// The lists and what reading them found. A missing file is two empty lists and nothing to report.
    public func read() -> SuperDropTrustReading {
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return SuperDropTrustReading(book: SuperDropTrustBook()) }
        guard let data = try? Data(contentsOf: url), let raw = try? JSONDecoder().decode(Raw.self, from: data),
            let book = try? JSONDecoder().decode(SuperDropTrustBook.self, from: data)
        else {
            var reading = SuperDropTrustReading(book: SuperDropTrustBook())
            reading.isUnreadable = true
            return reading
        }
        var reading = SuperDropTrustReading(book: book)
        reading.lostEntries = ((raw.trusted ?? []) + (raw.blocked ?? [])).filter { $0.entry == nil }.count
        return reading
    }

    public func book() -> SuperDropTrustBook { read().book }

    /// Change the lists and write them. Returns the new book; a read-only store (the helper) changes and writes nothing.
    /// A file that was damaged is copied aside once before it is written over.
    @discardableResult
    public func update(_ change: (inout SuperDropTrustBook) -> Void) -> SuperDropTrustBook {
        let reading = read()
        var book = reading.book
        guard !readOnly else { return book }
        let before = book
        change(&book)
        guard book != before else { return book }
        if reading.isDamaged, let url, let copy = try? settings.fileURL(Self.damagedCopyNamespace), !FileManager.default.fileExists(atPath: copy.path) {
            try? FileManager.default.copyItem(at: url, to: copy)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path)
        }
        try? settings.set(Self.namespace, book)
        return book
    }
}

/// What a computer is allowed to do when it asks (§14.10–§14.11).
public enum SuperDropAdmission: Equatable, Sendable {
    /// Show the question (or the pairing request).
    case show
    /// The person blocked this computer: no card, no notification, no badge, no sound.
    case blocked
    /// A stranger asked too often (or all strangers together did): not now, try again in `waitSeconds`.
    case limited(waitSeconds: Int)
}

/// How often strangers may ask (§14.10). Computers the person trusts are never limited. The clock is handed in.
public final class SuperDropStrangerLimits: Sendable {
    public static let perComputer = 3
    public static let allStrangers = 12
    public static let windowSeconds = 600

    private struct State {
        var each: [SuperDropID: [Date]] = [:]
        var all: [Date] = []
    }
    private let state = Mutex(State())
    private let perComputerMax: Int
    private let allMax: Int
    private let window: TimeInterval

    public init(perComputer: Int = perComputer, allStrangers: Int = allStrangers, windowSeconds: Int = windowSeconds) {
        perComputerMax = perComputer
        allMax = allStrangers
        window = TimeInterval(windowSeconds)
    }

    /// A question from a stranger: records it and answers `nil`, or says how many seconds until it may be asked (nothing is recorded then).
    public func admit(_ id: SuperDropID, now: Date) -> Int? {
        state.withLock { state in
            let cutoff = now.addingTimeInterval(-window)
            state.all.removeAll { $0 <= cutoff }
            for key in Array(state.each.keys) {
                state.each[key]?.removeAll { $0 <= cutoff }
                if state.each[key]?.isEmpty == true { state.each[key] = nil }
            }
            var waits: [TimeInterval] = []
            if let mine = state.each[id], mine.count >= perComputerMax, let oldest = mine.first { waits.append(oldest.addingTimeInterval(window).timeIntervalSince(now)) }
            if state.all.count >= allMax, let oldest = state.all.first { waits.append(oldest.addingTimeInterval(window).timeIntervalSince(now)) }
            if let wait = waits.max() { return max(1, Int(wait.rounded(.up))) }
            state.each[id, default: []].append(now)
            state.all.append(now)
            return nil
        }
    }
}

/// The one decision both the app and the helper take before a question or a pairing request is shown (§14.10): blocked first, a trusted
/// computer is let through, a stranger is counted.
public final class SuperDropAdmitter: Sendable {
    public let store: SuperDropTrustStore
    public let limits: SuperDropStrangerLimits
    private let clock: @Sendable () -> Date
    /// NB9 (§16.4): the mode this Mac shows itself in, asked at every question. Default: everyone (as before NB9).
    private let mode: @Sendable () -> SuperDropVisibility

    public init(
        store: SuperDropTrustStore, limits: SuperDropStrangerLimits = SuperDropStrangerLimits(), clock: @escaping @Sendable () -> Date = { Date() },
        mode: @escaping @Sendable () -> SuperDropVisibility = { .everyone }
    ) {
        self.store = store
        self.limits = limits
        self.clock = clock
        self.mode = mode
    }

    /// NB12 (§19.4): asked when a line comes up, **before this computer says anything of itself**: is this caller one this computer must tell nothing — because it shows itself
    /// to nobody it does not trust (§16), or because the person blocked it (§14)? Not the stranger limit: that counts questions, and a transfer's extra lines and a resume are no questions.
    /// Nothing is counted here. `.show` = go on.
    public func peek(_ id: SuperDropID) -> SuperDropAdmission {
        let book = store.book()
        if !SuperDropVisibilityGate.allows(mode(), peer: id, trust: book) { return .limited(waitSeconds: SuperDropVisibilityGate.refusalWaitSeconds) }
        if book.isBlocked(id) { return .blocked }
        return .show
    }

    public func admit(_ id: SuperDropID) -> SuperDropAdmission {
        let book = store.book()
        // §16.4: a computer this Mac does not show itself to gets the stranger limit's answer, whoever it is told to be; nothing of it is counted or shown
        if !SuperDropVisibilityGate.allows(mode(), peer: id, trust: book) { return .limited(waitSeconds: SuperDropVisibilityGate.refusalWaitSeconds) }
        if book.isBlocked(id) { return .blocked }
        if book.isTrusted(id) { return .show }
        if let wait = limits.admit(id, now: clock()) { return .limited(waitSeconds: wait) }
        return .show
    }
}
