import Foundation

/// A computer the person added by typing its address (NB12, rule book §19.4). **Kept on this computer only, never sent anywhere.**
public struct SuperDropTypedEntry: Codable, Equatable, Sendable {
    public var id: SuperDropID
    public var name: String
    public var os: String
    public var model: String?
    /// The address as it was typed (`host` or `host:port`), parsed again whenever it is used.
    public var address: String
    /// The last time the computer answered.
    public var lastSeen: Date
    public var appVersion: String?
    /// The fingerprints of the networks this computer answered on when it was added or last answered (never shown, never sent). A quiet retry runs only on one of them (§19.4);
    /// none (the network could not be told) = never retried by itself.
    public var networks: [String]

    public init(id: SuperDropID, name: String, os: String, model: String? = nil, address: String, lastSeen: Date, appVersion: String? = nil, networks: [String] = []) {
        self.id = id
        self.name = name
        self.os = os
        self.model = model
        self.address = address
        self.lastSeen = lastSeen
        self.appVersion = appVersion
        self.networks = Self.cleaned(networks)
    }

    /// Only fingerprints this version makes, no repeats, at most 8 (a settings file may hold anything).
    static func cleaned(_ networks: [String]) -> [String] {
        var seen = Set<String>()
        return Array(networks.filter { SuperDropNetworkFingerprint.isFingerprint($0) && seen.insert($0).inserted }.prefix(8))
    }

    private enum CodingKeys: String, CodingKey { case id, name, os, model, address, lastSeen, appVersion, networks }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = SuperDropID.parse(try c.decode(String.self, forKey: .id)) else { throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "not an ID") }
        let address = try c.decode(String.self, forKey: .address)
        guard SuperDropTypedAddress.parse(address) != nil else { throw DecodingError.dataCorruptedError(forKey: .address, in: c, debugDescription: "not an address") }
        self.id = id
        self.address = address
        let name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil
        self.name = SuperDropName.clean(name ?? "")
        os = ((try? c.decodeIfPresent(String.self, forKey: .os)) ?? nil).flatMap { $0.utf8.count <= 16 && !$0.isEmpty ? $0 : nil } ?? "mac"
        model = SuperDropName.model((try? c.decodeIfPresent(String.self, forKey: .model)) ?? nil)
        let seen = (try? c.decodeIfPresent(Double.self, forKey: .lastSeen)) ?? 0
        lastSeen = Date(timeIntervalSince1970: seen.isFinite ? seen : 0)
        appVersion = ((try? c.decodeIfPresent(String.self, forKey: .appVersion)) ?? nil).flatMap { SuperDropAppVersion.valid($0) }
        networks = Self.cleaned(((try? c.decodeIfPresent([String].self, forKey: .networks)) ?? nil) ?? [])
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id.string, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(os, forKey: .os)
        try c.encodeIfPresent(model, forKey: .model)
        try c.encode(address, forKey: .address)
        try c.encode(lastSeen.timeIntervalSince1970.isFinite ? lastSeen.timeIntervalSince1970.rounded() : 0, forKey: .lastSeen)
        try c.encodeIfPresent(appVersion, forKey: .appVersion)
        if !networks.isEmpty { try c.encode(networks, forKey: .networks) }
    }
}

/// The remembered computers, by ID (rule book §19.4): at most 32; the one heard from longest ago goes first.
public struct SuperDropTypedBook: Codable, Equatable, Sendable {
    public static let maxEntries = 32
    public var entries: [SuperDropTypedEntry] = []

    public init(entries: [SuperDropTypedEntry] = []) { self.entries = Self.bounded(entries) }

    /// A damaged entry is dropped, never the whole file; a damaged file is no computers at all.
    public init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? container?.decodeIfPresent([Lossy<SuperDropTypedEntry>].self, forKey: .entries)) ?? []
        var seen = Set<SuperDropID>()
        entries = Self.bounded(raw.compactMap(\.value).filter { seen.insert($0.id).inserted })
    }

    private struct Lossy<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    public func entry(_ id: SuperDropID) -> SuperDropTypedEntry? { entries.first { $0.id == id } }

    /// The computer answered at `address`: it is remembered (or updated, keeping the newer `lastSeen`).
    public mutating func remember(_ entry: SuperDropTypedEntry) {
        if let index = entries.firstIndex(where: { $0.id == entry.id }) {
            var merged = entry
            if entries[index].lastSeen > merged.lastSeen { merged.lastSeen = entries[index].lastSeen }
            entries[index] = merged
        } else {
            entries.append(entry)
        }
        entries = Self.bounded(entries)
    }

    /// A computer found by browsing answered: its `lastSeen` is brought up to date (only a remembered one).
    public mutating func noteSeen(_ id: SuperDropID, at date: Date) {
        guard let index = entries.firstIndex(where: { $0.id == id }), date > entries[index].lastSeen else { return }
        entries[index].lastSeen = date
    }

    public mutating func forget(_ id: SuperDropID) { entries.removeAll { $0.id == id } }

    static func bounded(_ entries: [SuperDropTypedEntry]) -> [SuperDropTypedEntry] {
        guard entries.count > maxEntries else { return entries }
        let keep = entries.enumerated().sorted { ($0.element.lastSeen, $0.offset) > ($1.element.lastSeen, $1.offset) }.prefix(maxEntries).map(\.offset)
        return keep.sorted().map { entries[$0] }
    }
}

/// Where the list lives: settings namespace `superdrop-typed`. Only the app writes it.
public struct SuperDropTypedStore: Sendable {
    public static let namespace = "superdrop-typed"
    private let settings: SettingsStore

    public init(settings: SettingsStore) { self.settings = settings }

    public func book() -> SuperDropTypedBook { settings.get(Self.namespace, fallback: SuperDropTypedBook()) }

    @discardableResult
    public func update(_ change: (inout SuperDropTypedBook) -> Void) -> SuperDropTypedBook {
        var book = book()
        let before = book
        change(&book)
        if book != before { try? settings.set(Self.namespace, book) }
        return book
    }
}

/// NB12 (rule book §19.4): whether a remembered computer may be tried again quietly now. Pure. **A retry is an outgoing line that shows this Mac's certificate (its ID) to whatever
/// answers at that address**, so it follows what this Mac shows of itself on the network it is on:
/// * Nobody here: no retry at all (this Mac does not show itself on this network).
/// * Only trusted computers: only a computer that is trusted.
/// * Only on a network the computer answered on (its fingerprint is in `entry.networks`): a café or a hotspot never gets a line meant for the office. A network that cannot be told
///   (no fingerprint, or still being read) retries nothing.
public enum SuperDropTypedRetry {
    public static func mayRetry(entry: SuperDropTypedEntry, mode: SuperDropVisibility, entryIsTrusted: Bool, currentNetworks: [String]) -> Bool {
        switch mode {
        case .nobody: return false
        case .trusted: if !entryIsTrusted { return false }
        case .everyone: break
        }
        return !Set(entry.networks).isDisjoint(with: currentNetworks)
    }
}
