import Foundation

// NB15 (rule book §20.3.1): what the login helper is allowed to know of the Bluetooth keys. **The helper never opens `signal.json`**: that file holds this computer's
// secret S and the keys other computers handed over (`SuperDropSignalStore`, app only). The app derives the 12-byte tokens those keys will produce for the next three
// days and writes ONLY those here. A leak of this file lets someone follow the computers in it for at most three days; it never lets anyone make a token after that.
//
// Written by the app, only while the Bluetooth switch AND the background switch are both on; deleted the moment either goes off or the service stops for good;
// a computer's row is gone within a second of Stop Trusting or Block. The helper treats a damaged file, another version or a used-up window as "no Bluetooth":
// it never invents a token.

public struct SuperDropSignalWindow: Equatable, Sendable {
    public static let currentVersion = 1
    public static let fileName = "signal-window.json"
    /// Epochs of the window: from the one before now to 287 after it = 289 epochs, a little over three days of 15 minutes.
    public static let epochsBefore = 1
    public static let epochCount = 289
    /// Own row + trusted rows.
    public static let maxComputers = 64
    public static let maxBytes = 1_048_576

    public enum Unusable: String, Sendable, Equatable {
        case missing, damaged, wrongVersion, usedUp, notYet, wrongFile, noOwnRow
        public var words: String {
            switch self {
            case .missing: "No Bluetooth window"
            case .damaged: "The Bluetooth window is damaged"
            case .wrongVersion: "The Bluetooth window is from another version"
            case .usedUp: "The Bluetooth window is used up: open Super Explorer"
            case .notYet: "The Bluetooth window starts later than now"
            case .wrongFile: "Not a Bluetooth window file"
            case .noOwnRow: "The Bluetooth window has no row for this computer"
            }
        }
    }

    /// The first epoch of every row.
    public var from: UInt64
    public var written: Double
    /// This computer's tokens, one per epoch from `from`, 12 bytes each.
    public var own: [[UInt8]]
    /// ID text → that computer's tokens.
    public var computers: [String: [[UInt8]]]

    public init(from: UInt64, written: Double, own: [[UInt8]], computers: [String: [[UInt8]]]) {
        self.from = from
        self.written = written
        self.own = own
        self.computers = computers
    }

    public static func url(userData: URL) -> URL { userData.appendingPathComponent("superdrop/\(fileName)") }

    // MARK: making it (the app)

    /// Derived tokens for the horizon. `held` may hold more IDs than `trusted`: only trusted ones get a row (at most 63, the first by ID text). **Nothing of the keys is kept.**
    public static func make(ownKey: Data, held: [String: Data], trusted: Set<String>, now: Double) -> SuperDropSignalWindow {
        let nowEpoch = SuperDropSignal.epoch(of: now)
        let first = nowEpoch >= UInt64(epochsBefore) ? nowEpoch - UInt64(epochsBefore) : 0
        func row(_ key: Data) -> [[UInt8]] {
            (0..<UInt64(epochCount)).map { Array(SuperDropSignal.token(key: key, epoch: first + $0).prefix(SuperDropSignal.advertisedTokenBytes)) }
        }
        var computers: [String: [[UInt8]]] = [:]
        for id in trusted.sorted() where computers.count < maxComputers - 1 {
            guard let key = held[id], SuperDropID.parse(id) != nil else { continue }
            computers[id] = row(key)
        }
        return SuperDropSignalWindow(from: first, written: now, own: row(ownKey), computers: computers)
    }

    // MARK: using it (the helper)

    private func index(unix: Double, offset: Int) -> Int? {
        let epoch = Int64(SuperDropSignal.epoch(of: unix)) + Int64(offset)
        let i = epoch - Int64(from)
        return i >= 0 && i < Int64(Self.epochCount) ? Int(i) : nil
    }

    /// Whether the window covers `unix` (the epoch before, this one and the next must exist for the helper to resolve safely).
    public func state(at unix: Double) -> Unusable? {
        let epoch = Int64(SuperDropSignal.epoch(of: unix))
        if epoch < Int64(from) + Int64(Self.epochsBefore) - 1 { return .notYet }
        if epoch > Int64(from) + Int64(Self.epochCount) - 1 { return .usedUp }
        return nil
    }

    /// The 16 bytes this computer advertises now (magic + token), `nil` when the window does not cover now.
    public func advertisement(unix: Double) -> [UInt8]? {
        guard state(at: unix) == nil, let i = index(unix: unix, offset: 0), own.indices.contains(i) else { return nil }
        return SuperDropSignal.magic + own[i]
    }

    /// NB16: this computer's own 12-byte tokens (hex) for the epoch before, this one and the next: what an envelope's recipient is compared with. The helper needs nothing else of itself.
    public func ownTokens(unix: Double) -> Set<String> {
        var out: Set<String> = []
        for offset in -1...1 {
            if let i = index(unix: unix, offset: offset), own.indices.contains(i) { out.insert(SuperDropSignal.hex(own[i])) }
        }
        return out
    }

    /// The trusted computer whose token for the epoch before, this one or the next is `heard`, else `nil` (a stranger: the caller counts it and drops it).
    public func resolve(unix: Double, heard: [UInt8]) -> String? {
        guard SuperDropSignal.isSignal(heard), state(at: unix) == nil else { return nil }
        let token = Array(heard.suffix(SuperDropSignal.advertisedTokenBytes))
        var found: String?
        for (id, tokens) in computers {
            for offset in -1...1 {
                guard let i = index(unix: unix, offset: offset), tokens.indices.contains(i) else { continue }
                if SuperDropSignal.equalInConstantTime(tokens[i], token) { found = id }
            }
        }
        return found
    }

    // MARK: the file

    private struct Wire: Codable {
        var version: Int
        var written: Double
        var from: UInt64
        var own: String
        var computers: [String: String]
    }

    private static func pack(_ tokens: [[UInt8]]) -> String { SuperDropSignal.hex(tokens.flatMap { $0 }) }

    private static func unpack(_ text: String) -> [[UInt8]]? {
        guard let bytes = SuperDropSignal.bytes(hex: text), bytes.count == epochCount * SuperDropSignal.advertisedTokenBytes else { return nil }
        return stride(from: 0, to: bytes.count, by: SuperDropSignal.advertisedTokenBytes).map { Array(bytes[$0..<$0 + SuperDropSignal.advertisedTokenBytes]) }
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(Wire(version: Self.currentVersion, written: written, from: from, own: Self.pack(own), computers: computers.mapValues(Self.pack)))
    }

    /// Atomic replace at 0600 in a 0700 folder. The app is the only caller.
    public func write(to url: URL) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try encoded().write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public static func remove(at url: URL) { try? FileManager.default.removeItem(at: url) }

    public enum ReadResult: Equatable, Sendable {
        case window(SuperDropSignalWindow)
        case unusable(Unusable)
        public var window: SuperDropSignalWindow? { if case .window(let w) = self { w } else { nil } }
    }

    /// **The only file the helper reads for Bluetooth.** A link, a file somebody else owns, a file over the limit, damage or another version is "no Bluetooth".
    /// A row of the wrong length is dropped (that computer is not resolved); an own row of the wrong length is no window at all.
    public static func read(from url: URL) -> ReadResult {
        guard url.lastPathComponent == fileName else { return .unusable(.wrongFile) }
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return .unusable(.missing) }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(), info.st_size <= Int64(maxBytes) else { return .unusable(.damaged) }
        guard let data = try? Data(contentsOf: url), data.count <= maxBytes, let wire = try? JSONDecoder().decode(Wire.self, from: data) else { return .unusable(.damaged) }
        guard wire.version == currentVersion else { return .unusable(.wrongVersion) }
        guard let own = unpack(wire.own) else { return .unusable(.noOwnRow) }
        var rows: [String: [[UInt8]]] = [:]
        for (id, text) in wire.computers.sorted(by: { $0.key < $1.key }) where rows.count < maxComputers - 1 {
            guard SuperDropID.parse(id) != nil, let tokens = unpack(text) else { continue }
            rows[id] = tokens
        }
        return .window(SuperDropSignalWindow(from: wire.from, written: wire.written, own: own, computers: rows))
    }
}
