import Foundation

// NB15 (rule book §22.4): what the login helper saw while the app was closed. The helper writes this file (it is the only writer: two processes never write
// one JSON file); the app reads it once at start, before its own discovery has answered, so the map has the computers near the Mac at once.
// **It never holds a stranger**: a Bluetooth advertisement nobody trusted is counted and dropped, and a computer on the network is kept only when the person trusts it.
//
// A cached computer is for DRAWING only. Nothing is ever sent to one: sending needs a live, TLS-checked line (§22.5).

public struct SuperDropHelperCacheEntry: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable { case network, bluetooth }

    /// ID text (`SuperDropID.string`).
    public var id: String
    public var name: String
    /// `SuperDropOS.token`.
    public var os: String
    public var model: String?
    public var colour: String?
    public var source: Source
    /// Unix seconds: the last time the helper saw it (the clock the file was written by).
    public var seen: Double
    /// `SuperDropRoadKind.token` ("cable", "wifi", "other") when the network said, else nil.
    public var road: String?
    /// The last distance Bluetooth measured, in metres, when it was known.
    public var metres: Double?
    /// How many samples that distance rests on (NB13's filter).
    public var samples: Int
    public var trusted: Bool

    public init(
        id: String, name: String, os: String, model: String? = nil, colour: String? = nil, source: Source, seen: Double, road: String? = nil,
        metres: Double? = nil, samples: Int = 0, trusted: Bool
    ) {
        self.id = id
        self.name = name
        self.os = os
        self.model = model
        self.colour = colour
        self.source = source
        self.seen = seen
        self.road = road
        self.metres = metres
        self.samples = samples
        self.trusted = trusted
    }
}

/// How the app treats a cached entry (§22.5).
public enum SuperDropCachedDrawing: Equatable, Sendable {
    /// Seen within a minute: drawn at once, as if the network had just said so (`fromHelper` in the test state) until the app's own discovery confirms or greys it.
    case live
    /// Older, and the person trusts it: drawn grey with "last seen" (NB10).
    case grey
    /// Older and nobody trusts it: not drawn (a stranger who left is gone, as on the app's own map).
    case gone
}

public struct SuperDropHelperCache: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let maxEntries = 64
    public static let maxBytes = 64 * 1024
    public static let fileName = "helper-cache.json"
    public static let maxName = 80
    public static let maxModel = 31

    public var version = SuperDropHelperCache.currentVersion
    public var written: Double
    public var entries: [SuperDropHelperCacheEntry]
    /// Why the helper has no Bluetooth (`SuperDropSignalWindow.Unusable` raw value: the window was damaged, from another version or used up), else `nil`. The helper
    /// never invents a token; this is how it says so.
    public var noBluetooth: String?

    public init(written: Double = 0, entries: [SuperDropHelperCacheEntry] = [], noBluetooth: String? = nil) {
        self.written = written
        self.entries = entries
        self.noBluetooth = noBluetooth
    }

    public static func url(userData: URL) -> URL { userData.appendingPathComponent("superdrop/\(fileName)") }

    /// The rule of §22.5, pure.
    public static func drawing(of entry: SuperDropHelperCacheEntry, now: Double) -> SuperDropCachedDrawing {
        let age = now - entry.seen
        if age <= SuperDropBackgroundWatch.freshSeconds { return .live }
        return entry.trusted ? .grey : .gone
    }

    // MARK: normal form

    /// Cut to the limits: valid IDs only, one entry per ID (the newest), clean strings, a sane clock, at most 64 entries (the most recently seen) that fit 64 KiB.
    public func normalized(now: Double) -> SuperDropHelperCache {
        var newest: [String: SuperDropHelperCacheEntry] = [:]
        for var entry in entries {
            guard SuperDropID.parse(entry.id) != nil else { continue }
            guard Self.isRealTime(entry.seen, now: now) else { continue }
            entry.name = Self.clean(entry.name, limit: Self.maxName)
            entry.model = entry.model.map { Self.clean($0, limit: Self.maxModel) }.flatMap { $0.isEmpty ? nil : $0 }
            entry.os = Self.token(entry.os)
            entry.colour = entry.colour.flatMap { SuperDropIdenticon.hueName(chosen: $0) }
            entry.road = entry.road.flatMap { SuperDropRoadKind(token: $0) }?.token
            if let metres = entry.metres, !(metres.isFinite && metres >= 0 && metres <= SuperDropRanging.maxDistance * 2) { entry.metres = nil }
            if entry.metres == nil { entry.samples = 0 }
            entry.samples = min(max(entry.samples, 0), 1_000_000)
            if let known = newest[entry.id], known.seen >= entry.seen { continue }
            newest[entry.id] = entry
        }
        var kept = newest.values.sorted { ($0.seen, $1.id) > ($1.seen, $0.id) }
        if kept.count > Self.maxEntries { kept = Array(kept.prefix(Self.maxEntries)) }
        var result = SuperDropHelperCache(written: now, entries: kept, noBluetooth: noBluetooth.map { String($0.filter { $0.isLetter }.prefix(24)) })
        // names are cut to 80 bytes of text and 64 entries are well under 64 KiB, but the byte limit is a promise, so keep it
        while result.entries.count > 0, ((try? Self.encode(result).count) ?? Int.max) > Self.maxBytes { result.entries.removeLast() }
        return result
    }

    private static func isRealTime(_ t: Double, now: Double) -> Bool {
        t.isFinite && t > 946_684_800 /* 2000-01-01 */ && t < now + 86_400
    }

    private static func clean(_ text: String, limit: Int) -> String {
        var out = ""
        for scalar in SuperDropName.clean(text).unicodeScalars {
            if out.utf8.count + String(scalar).utf8.count > limit { break }
            out.unicodeScalars.append(scalar)
        }
        return out
    }

    private static func token(_ text: String) -> String {
        let kept = String(text.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(16))
        return kept.isEmpty ? "other" : kept
    }

    static func encode(_ cache: SuperDropHelperCache) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(cache)
    }

    // MARK: the file

    /// Write atomically at 0600 in a 0700 folder. The helper is the only caller.
    public static func write(_ cache: SuperDropHelperCache, to url: URL, now: Double = Date().timeIntervalSince1970) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try encode(cache.normalized(now: now))
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Read what is there. **A damaged file, another version, a file over the limit, a link or a file somebody else owns is nothing.**
    public static func read(from url: URL, now: Double = Date().timeIntervalSince1970) -> SuperDropHelperCache {
        let empty = SuperDropHelperCache(written: 0, entries: [])
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(), info.st_size <= Int64(maxBytes) + 1024 else { return empty }
        guard let data = try? Data(contentsOf: url), data.count <= maxBytes + 1024, let decoded = try? JSONDecoder().decode(SuperDropHelperCache.self, from: data),
            decoded.version == currentVersion
        else { return empty }
        return decoded.normalized(now: now)
    }

    public func remove(at url: URL) { try? FileManager.default.removeItem(at: url) }

    // MARK: lenient decoding of one entry (a damaged entry does not cost the others)

    private enum CodingKeys: String, CodingKey { case version, written, entries, noBluetooth }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        written = (try? c.decodeIfPresent(Double.self, forKey: .written)) ?? 0
        noBluetooth = try? c.decodeIfPresent(String.self, forKey: .noBluetooth)
        var list = try c.nestedUnkeyedContainer(forKey: .entries)
        var found: [SuperDropHelperCacheEntry] = []
        while !list.isAtEnd, found.count < Self.maxEntries * 4 {
            if let entry = try? list.decode(SuperDropHelperCacheEntry.self) { found.append(entry) } else { _ = try? list.decode(DiscardedEntry.self) }
        }
        entries = found
    }

    private struct DiscardedEntry: Decodable {}
}
