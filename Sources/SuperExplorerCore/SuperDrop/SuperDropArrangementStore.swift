import Foundation

/// What this Mac remembers about one computer's place on its own map (NB10, rule book §17.4). **Never sent anywhere.**
public struct SuperDropArrangementEntry: Codable, Equatable, Sendable {
    public var id: SuperDropID
    /// Where the person put it by hand; `nil` = automatic.
    public var placement: SuperDropPlacement?
    /// The last time it was seen announcing (or placed): what "Last seen 2 hours ago" counts from, and what orders the entries when there are too many.
    public var seen: Date
    /// The system token (`mac`, `win`) and model hint it announced last, so a trusted computer that is gone can still be drawn as what it is.
    public var os: String?
    public var model: String?

    public init(id: SuperDropID, placement: SuperDropPlacement? = nil, seen: Date, os: String? = nil, model: String? = nil) {
        self.id = id
        self.placement = placement
        self.seen = seen
        self.os = os
        self.model = model
    }

    private enum CodingKeys: String, CodingKey { case id, placement, seen, os, model }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = SuperDropID.parse(try c.decode(String.self, forKey: .id)) else { throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "not an ID") }
        self.id = id
        // a place that is not a pair of finite numbers is no place; the entry stays (it may still be a grey computer)
        if let place = (try? c.decodeIfPresent(SuperDropPlacement.self, forKey: .placement)) ?? nil, place.angle.isFinite, place.distance.isFinite {
            placement = SuperDropArrangement().clamped(place)
        } else {
            placement = nil
        }
        seen = Date(timeIntervalSince1970: (try? c.decodeIfPresent(Double.self, forKey: .seen)) ?? 0)
        os = ((try? c.decodeIfPresent(String.self, forKey: .os)) ?? nil).flatMap { $0.utf8.count <= 16 ? $0 : nil }
        model = SuperDropName.model((try? c.decodeIfPresent(String.self, forKey: .model)) ?? nil)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id.string, forKey: .id)
        try c.encodeIfPresent(placement, forKey: .placement)
        try c.encode(seen.timeIntervalSince1970.rounded(), forKey: .seen)
        try c.encodeIfPresent(os, forKey: .os)
        try c.encodeIfPresent(model, forKey: .model)
    }
}

/// The remembered places, by ID (rule book §17.4). A value type; the store below keeps it in a file.
public struct SuperDropArrangementBook: Codable, Equatable, Sendable {
    /// The most computers remembered; the one unseen longest goes first (a computer placed by hand is seen when it is placed).
    public static let maxEntries = 500
    public var entries: [SuperDropArrangementEntry] = []

    public init(entries: [SuperDropArrangementEntry] = []) { self.entries = entries }

    /// A damaged entry is dropped, never the whole file; a damaged file is no entries at all.
    public init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? container?.decodeIfPresent([Lossy<SuperDropArrangementEntry>].self, forKey: .entries)) ?? []
        var seen = Set<SuperDropID>()
        entries = raw.compactMap(\.value).filter { seen.insert($0.id).inserted }
        entries = Self.bounded(entries)
    }

    private struct Lossy<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    public func entry(_ id: SuperDropID) -> SuperDropArrangementEntry? { entries.first { $0.id == id } }
    public func placement(of id: SuperDropID) -> SuperDropPlacement? { entry(id)?.placement }

    /// Hand-placed places by ID, for the map.
    public var placements: [SuperDropID: SuperDropPlacement] {
        Dictionary(entries.compactMap { entry in entry.placement.map { (entry.id, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    /// `seen` (and what it announced) is noted for a computer. A newer date wins; the entry keeps its place.
    public mutating func noteSeen(_ id: SuperDropID, at date: Date, os: String?, model: String?) {
        if let index = entries.firstIndex(where: { $0.id == id }) {
            if date > entries[index].seen { entries[index].seen = date }
            entries[index].os = os
            entries[index].model = model
        } else {
            entries.append(SuperDropArrangementEntry(id: id, seen: date, os: os, model: model))
        }
        entries = Self.bounded(entries)
    }

    /// The person put a computer at a place (or took the place away with `nil`).
    public mutating func setPlacement(_ placement: SuperDropPlacement?, for id: SuperDropID, at date: Date) {
        if let index = entries.firstIndex(where: { $0.id == id }) {
            entries[index].placement = placement
            if placement != nil, date > entries[index].seen { entries[index].seen = date }
        } else if placement != nil {
            entries.append(SuperDropArrangementEntry(id: id, placement: placement, seen: date))
        }
        entries = Self.bounded(entries)
    }

    /// Reset Arrangement: every hand-placed place goes; what was seen stays (a grey computer keeps its "last seen").
    public mutating func resetPlacements() {
        for index in entries.indices { entries[index].placement = nil }
    }

    /// Forget a computer (it was un-trusted and is gone).
    public mutating func forget(_ id: SuperDropID) { entries.removeAll { $0.id == id } }

    /// At most `maxEntries`: the ones unseen longest go first; ties go by position in the file (the later one stays).
    static func bounded(_ entries: [SuperDropArrangementEntry]) -> [SuperDropArrangementEntry] {
        guard entries.count > maxEntries else { return entries }
        let keep = entries.enumerated().sorted { ($0.element.seen, $0.offset) > ($1.element.seen, $1.offset) }.prefix(maxEntries).map(\.offset)
        return keep.sorted().map { entries[$0] }
    }
}

/// Where the list lives: settings namespace `superdrop-arrangement`. Only the app writes it.
public struct SuperDropArrangementStore: Sendable {
    public static let namespace = "superdrop-arrangement"
    private let settings: SettingsStore

    public init(settings: SettingsStore) { self.settings = settings }

    public func book() -> SuperDropArrangementBook { settings.get(Self.namespace, fallback: SuperDropArrangementBook()) }

    @discardableResult
    public func update(_ change: (inout SuperDropArrangementBook) -> Void) -> SuperDropArrangementBook {
        var book = book()
        let before = book
        change(&book)
        if book != before { try? settings.set(Self.namespace, book) }
        return book
    }
}
