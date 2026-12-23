import Foundation

/// **One finished transfer in the history (NB11, rule book §18.4).** Paths and words only — never file contents. Local to this computer: never sent.
public struct SuperDropHistoryEntry: Codable, Equatable, Sendable, Identifiable {
    public enum Direction: String, Codable, Sendable { case sent, received }
    public enum Outcome: String, Codable, Sendable { case sent, received, declined, noAnswer, cancelled, failed }

    /// The transfer's own ID (a second record of the same transfer replaces the first).
    public var id: String
    public var date: Date
    public var direction: Direction
    public var outcome: Outcome
    /// The other computer's ID text (`nil` when it did not say) and its name as it was when the transfer ended.
    public var peerID: String?
    public var peerName: String
    /// The top-level names the transfer held (≤ 50).
    public var names: [String]
    public var size: Int64
    /// Failed: the reason in the words the transfer's row used.
    public var reason: String?
    /// Where the top-level items are: a received item where it landed, a sent item where it was sent from (≤ 50).
    public var paths: [String]

    public static let maxNames = 50

    public init(
        id: String, date: Date, direction: Direction, outcome: Outcome, peerID: String? = nil, peerName: String, names: [String],
        size: Int64 = 0, reason: String? = nil, paths: [String] = []
    ) {
        self.id = id
        self.date = date
        self.direction = direction
        self.outcome = outcome
        self.peerID = peerID
        self.peerName = SuperDropHistoryText.plain(peerName)
        self.names = Array(names.prefix(Self.maxNames).map { SuperDropHistoryText.plain($0) })
        self.size = max(0, size)
        self.reason = reason.map { SuperDropHistoryText.plain($0) }
        self.paths = Array(paths.prefix(Self.maxNames))
    }

    /// 2000-01-01 … 2200-01-01: anything else (NaN and infinity cannot be in JSON, but 1e300 can) is refused.
    static func isSaneDate(_ seconds: Double) -> Bool { seconds.isFinite && seconds >= 946_684_800 && seconds <= 7_258_118_400 }

    private enum CodingKeys: String, CodingKey { case id, date, direction, outcome, peerID, peerName, names, size, reason, paths }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        guard !id.isEmpty, id.utf8.count <= 64 else { throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "bad id") }
        // a hostile or damaged number (1e300, a date before 2000 or after 2200) is no date: the entry is dropped, never drawn
        let seconds = try c.decode(Double.self, forKey: .date)
        guard Self.isSaneDate(seconds) else { throw DecodingError.dataCorruptedError(forKey: .date, in: c, debugDescription: "bad date") }
        self.init(
            id: id, date: Date(timeIntervalSince1970: seconds),
            direction: try c.decode(Direction.self, forKey: .direction), outcome: try c.decode(Outcome.self, forKey: .outcome),
            peerID: try? c.decodeIfPresent(String.self, forKey: .peerID), peerName: (try? c.decodeIfPresent(String.self, forKey: .peerName)) ?? "",
            names: (try? c.decodeIfPresent([String].self, forKey: .names)) ?? [], size: (try? c.decodeIfPresent(Int64.self, forKey: .size)) ?? 0,
            reason: (try? c.decodeIfPresent(String.self, forKey: .reason)) ?? nil, paths: (try? c.decodeIfPresent([String].self, forKey: .paths)) ?? [])
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(date.timeIntervalSince1970, forKey: .date)
        try c.encode(direction, forKey: .direction)
        try c.encode(outcome, forKey: .outcome)
        try c.encodeIfPresent(peerID, forKey: .peerID)
        try c.encode(peerName, forKey: .peerName)
        try c.encode(names, forKey: .names)
        try c.encode(size, forKey: .size)
        try c.encodeIfPresent(reason, forKey: .reason)
        try c.encode(paths, forKey: .paths)
    }
}

/// The history one program writes (the app, or the login helper): settings namespace per writer, bounded to the last 100, oldest first in the file.
public struct SuperDropHistoryFile: Codable, Equatable, Sendable {
    public static let maxEntries = 100
    public var entries: [SuperDropHistoryEntry] = []
    /// Clear History: everything of either program dated at or before this is not shown (the app writes only its own file, so it cannot empty the helper's).
    public var clearedAt: Date?

    public init(entries: [SuperDropHistoryEntry] = [], clearedAt: Date? = nil) {
        self.entries = Self.bounded(entries)
        self.clearedAt = clearedAt
    }

    /// A damaged entry is dropped, never the whole file; a damaged file is an empty history.
    public init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? container?.decodeIfPresent([Lossy<SuperDropHistoryEntry>].self, forKey: .entries)) ?? []
        var seen = Set<String>()
        entries = Self.bounded(raw.compactMap(\.value).filter { seen.insert($0.id).inserted })
        if let seconds = (try? container?.decodeIfPresent(Double.self, forKey: .clearedAt)) ?? nil, SuperDropHistoryEntry.isSaneDate(seconds) {
            clearedAt = Date(timeIntervalSince1970: seconds)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(entries, forKey: .entries)
        try c.encodeIfPresent(clearedAt?.timeIntervalSince1970, forKey: .clearedAt)
    }

    private enum CodingKeys: String, CodingKey { case entries, clearedAt }

    private struct Lossy<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    /// Adds (or replaces, by transfer ID) an entry; keeps the newest `maxEntries`.
    public mutating func record(_ entry: SuperDropHistoryEntry) {
        entries.removeAll { $0.id == entry.id }
        entries.append(entry)
        entries = Self.bounded(entries)
    }

    static func bounded(_ entries: [SuperDropHistoryEntry]) -> [SuperDropHistoryEntry] {
        guard entries.count > maxEntries else { return entries }
        let keep = entries.enumerated().sorted { ($0.element.date, $0.offset) > ($1.element.date, $1.offset) }.prefix(maxEntries).map(\.offset)
        return keep.sorted().map { entries[$0] }
    }
}

/// Where the history lives. **Two programs, two files** — the app writes `superdrop-history`, the login helper `superdrop-history-helper`
/// — and both read both; the person sees `merged()` (§18.4).
public struct SuperDropHistoryStore: Sendable {
    public static let appNamespace = "superdrop-history"
    public static let helperNamespace = "superdrop-history-helper"

    public enum Writer: Sendable {
        case app, helper
        var namespace: String { self == .app ? SuperDropHistoryStore.appNamespace : SuperDropHistoryStore.helperNamespace }
    }

    private let settings: SettingsStore
    private let writer: Writer

    public init(settings: SettingsStore, writer: Writer) {
        self.settings = settings
        self.writer = writer
    }

    /// What this program wrote.
    public func own() -> SuperDropHistoryFile { settings.get(writer.namespace, fallback: SuperDropHistoryFile()) }

    public func record(_ entry: SuperDropHistoryEntry) {
        var file = own()
        file.record(entry)
        try? settings.set(writer.namespace, file)
    }

    /// Clear History: the app empties its own file and marks the moment in it; `merged()` then hides everything of the helper's file dated up to that
    /// moment. **A program never writes the other's file** (two processes, one file = lost entries); the helper's file is left as it is and
    /// its old entries are simply not shown. A helper's `clear()` (nobody calls it) only empties its own.
    public func clear(now: Date = Date()) {
        var file = SuperDropHistoryFile()
        if writer == .app { file.clearedAt = now }
        try? settings.set(writer.namespace, file)
    }

    /// Both files, newest first, at most 100 (§18.4). The same transfer ID in both is shown once (the newer record). What was cleared stays out.
    public func merged() -> [SuperDropHistoryEntry] {
        let app = settings.get(Self.appNamespace, fallback: SuperDropHistoryFile())
        let helper = settings.get(Self.helperNamespace, fallback: SuperDropHistoryFile())
        return Self.merge(app.entries, helper.entries, clearedAt: app.clearedAt)
    }

    public static func merge(_ a: [SuperDropHistoryEntry], _ b: [SuperDropHistoryEntry], clearedAt: Date? = nil) -> [SuperDropHistoryEntry] {
        var byID: [String: SuperDropHistoryEntry] = [:]
        for entry in a + b where byID[entry.id].map({ $0.date < entry.date }) ?? true { byID[entry.id] = entry }
        let sorted = byID.values.filter { entry in clearedAt.map { entry.date > $0 } ?? true }.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
        return Array(sorted.prefix(SuperDropHistoryFile.maxEntries))
    }
}

/// The words of the history (§18.4) and what "Show in Folder" can do for an entry.
public enum SuperDropHistoryText {
    /// One line of text: control and bidi characters out, at most 120 characters (a name comes from the other computer).
    public static func plain(_ text: String) -> String {
        let cleaned = SuperDropNotificationText.oneLine(text, limit: 120)
        return cleaned
    }

    public static func outcome(_ entry: SuperDropHistoryEntry) -> String {
        switch entry.outcome {
        case .sent: String(localized: "Sent")
        case .received: String(localized: "Received")
        case .declined: String(localized: "Declined")
        case .noAnswer: String(localized: "No answer")
        case .cancelled: String(localized: "Cancelled")
        case .failed:
            if let reason = entry.reason, !reason.isEmpty { String(localized: "Failed — \(reason)") } else { String(localized: "Failed") }
        }
    }

    /// "Report.pdf" / "Photos and 2 more".
    public static func what(_ entry: SuperDropHistoryEntry) -> String {
        guard let first = entry.names.first else { return String(localized: "Nothing") }
        let more = entry.names.count - 1
        return more > 0 ? String(localized: "\(first) and \(more) more") : first
    }

    /// "Report.pdf" or "Photos and 2 more · 1.2 GB".
    public static func summary(_ entry: SuperDropHistoryEntry) -> String {
        entry.size > 0 ? "\(what(entry)) · \(Formatting.formatSize(entry.size))" : what(entry)
    }

    /// "To ANNA-MBP" / "From ANNA-MBP".
    public static func peer(_ entry: SuperDropHistoryEntry) -> String {
        let name = entry.peerName.isEmpty ? String(localized: "another computer") : entry.peerName
        return entry.direction == .sent ? String(localized: "To \(name)") : String(localized: "From \(name)")
    }
}

/// What Show in Folder does for one entry (§18.4): the items that are still there, and where.
public struct SuperDropShowPlan: Equatable, Sendable {
    /// The folder to show: the folder of the first item that is still there.
    public var folder: URL?
    /// The items in that folder that are still there (these get selected).
    public var selected: [URL]
    /// Items that are gone (anywhere).
    public var missing: Int
    public var isPossible: Bool { folder != nil }
    public var allGone: Bool { folder == nil }

    public static func make(for entry: SuperDropHistoryEntry, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> SuperDropShowPlan {
        var there: [URL] = []
        var gone = 0
        for path in entry.paths {
            if exists(path) { there.append(URL(fileURLWithPath: path)) } else { gone += 1 }
        }
        guard let first = there.first else { return SuperDropShowPlan(folder: nil, selected: [], missing: gone) }
        let folder = first.deletingLastPathComponent()
        let inFolder = there.filter { $0.deletingLastPathComponent() == folder }
        return SuperDropShowPlan(folder: folder, selected: inFolder, missing: gone)
    }
}
