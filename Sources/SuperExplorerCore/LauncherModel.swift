import Foundation

// The launcher's data (LB1, Hap's E6.1 – E6.3): which apps (and commands) the "Open here" bar offers for a folder, and when.
// A pure value model with the on-disk JSON shape — settings namespace `launcher` = `{ sets: { "<folder path>": { items, inherit } } }`.
// The default set is derived from the apps that are installed, never saved.

/// When an item is offered in the bar (Hap's E6.3 "Show when").
public enum LauncherShowWhen: Sendable, Equatable {
    /// Everywhere.
    case always
    /// Only where the target folder holds a file or folder (top level, hidden ones too) whose name matches one of these simple globs
    /// (`*` = any run of characters, `?` = one character; the whole name, case-insensitive).
    case has([String])
}

extension LauncherShowWhen: Codable {
    private enum Keys: String, CodingKey { case type, pattern, patterns }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let type = (try? c.decode(String.self, forKey: .type)) ?? "always"
        guard type == "has" else {
            self = .always
            return
        }
        // Hap wrote one `pattern`; a list of alternatives is `patterns`
        if let list = try? c.decode([String].self, forKey: .patterns) {
            self = .has(list)
        } else if let single = try? c.decode(String.self, forKey: .pattern) {
            self = .has([single])
        } else {
            self = .has([])
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .always:
            try c.encode("always", forKey: .type)
        case .has(let patterns):
            try c.encode("has", forKey: .type)
            try c.encode(patterns, forKey: .patterns)
            if let first = patterns.first { try c.encode(first, forKey: .pattern) }  // readable by Hap's own settings reader
        }
    }
}

/// One entry of a launcher set: an app that opens the folder, or a command run in it.
public struct LauncherItem: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        /// `path` is the `.app` bundle; `bundleID` finds the app again when it was moved or updated in place.
        case app(path: String, bundleID: String?)
        /// A shell command line (the user's own text); `label` is the chip's text (blank = the command itself).
        case command(label: String, command: String)
    }

    /// Unique within its set; stable while the item is edited or reordered.
    public var id: String
    public var kind: Kind
    public var showWhen: LauncherShowWhen

    public init(id: String = LauncherItem.newID(), kind: Kind, showWhen: LauncherShowWhen = .always) {
        self.id = id
        self.kind = kind
        self.showWhen = showWhen
    }

    public static func app(path: String, bundleID: String? = nil, showWhen: LauncherShowWhen = .always, id: String = LauncherItem.newID()) -> LauncherItem {
        LauncherItem(id: id, kind: .app(path: path, bundleID: bundleID), showWhen: showWhen)
    }

    public static func command(label: String = "", _ command: String, showWhen: LauncherShowWhen = .always, id: String = LauncherItem.newID()) -> LauncherItem {
        LauncherItem(id: id, kind: .command(label: label, command: command), showWhen: showWhen)
    }

    public static func newID() -> String { UUID().uuidString.lowercased() }

    public var isCommand: Bool {
        if case .command = kind { return true }
        return false
    }

    /// The `.app` path of an app item.
    public var appPath: String? {
        if case .app(let path, _) = kind { return path }
        return nil
    }

    /// The chip text of a command: its label, else the command itself.
    public var commandTitle: String? {
        guard case .command(let label, let command) = kind else { return nil }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? command.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
    }

    /// The same item with a fresh id (a sheet's "Custom" starts from a copy of what the folder used before).
    public func cloned() -> LauncherItem {
        var copy = self
        copy.id = Self.newID()
        return copy
    }
}

extension LauncherItem: Codable {
    private enum Keys: String, CodingKey { case id, kind, appPath, bundleID, label, command, showWhen }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let id = (try? c.decode(String.self, forKey: .id)).flatMap { $0.isEmpty ? nil : $0 } ?? Self.newID()
        let showWhen = (try? c.decode(LauncherShowWhen.self, forKey: .showWhen)) ?? .always
        switch try c.decode(String.self, forKey: .kind) {
        case "app":
            let path = try c.decode(String.self, forKey: .appPath)
            guard !path.isEmpty else { throw DecodingError.dataCorruptedError(forKey: .appPath, in: c, debugDescription: "empty app path") }
            self.init(id: id, kind: .app(path: path, bundleID: try? c.decode(String.self, forKey: .bundleID)), showWhen: showWhen)
        case "command":
            let command = try c.decode(String.self, forKey: .command)
            guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw DecodingError.dataCorruptedError(forKey: .command, in: c, debugDescription: "empty command")
            }
            self.init(id: id, kind: .command(label: (try? c.decode(String.self, forKey: .label)) ?? "", command: command), showWhen: showWhen)
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "unknown kind")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(id, forKey: .id)
        switch kind {
        case .app(let path, let bundleID):
            try c.encode("app", forKey: .kind)
            try c.encode(path, forKey: .appPath)
            try c.encodeIfPresent(bundleID, forKey: .bundleID)
        case .command(let label, let command):
            try c.encode("command", forKey: .kind)
            try c.encode(label, forKey: .label)
            try c.encode(command, forKey: .command)
        }
        try c.encode(showWhen, forKey: .showWhen)
    }
}

/// One folder's own set of items, in display order (⌥1 is the first shown).
public struct LauncherSet: Sendable, Equatable, Codable {
    public var items: [LauncherItem]
    /// `true`: all subfolders that have no set of their own use it too; `false`: this folder only.
    public var inherit: Bool

    public init(items: [LauncherItem], inherit: Bool = true) {
        self.items = items
        self.inherit = inherit
    }

    private enum Keys: String, CodingKey { case items, inherit }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        // a damaged item (a hand-edited file) is dropped, the rest of the set stays; ids are made unique
        let lossy = (try? c.decode([Lossy<LauncherItem>].self, forKey: .items)) ?? []
        var seen = Set<String>()
        var items: [LauncherItem] = []
        for case let item? in lossy.map(\.value) {
            var item = item
            var id = item.id
            var n = 2
            while !seen.insert(id).inserted {
                id = "\(item.id)-\(n)"
                n += 1
            }
            item.id = id
            items.append(item)
        }
        self.items = items
        self.inherit = (try? c.decode(Bool.self, forKey: .inherit)) ?? true
    }
}

/// `userData/settings/launcher.json`. Keyed by the folder's normalised absolute path. The default set is not in here.
public struct LauncherSettings: Sendable, Equatable, Codable {
    public var sets: [String: LauncherSet]

    public init(sets: [String: LauncherSet] = [:]) { self.sets = sets }

    private enum Keys: String, CodingKey { case sets }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let lossy = (try? c.decode([String: Lossy<LauncherSet>].self, forKey: .sets)) ?? [:]
        var sets: [String: LauncherSet] = [:]
        for (folder, value) in lossy {
            guard let set = value.value, folder.hasPrefix("/") else { continue }
            sets[LauncherKey.normalize(folder)] = set
        }
        self.sets = sets
    }
}

/// Decodes to `nil` instead of failing, so one damaged entry never loses the others.
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

public enum LauncherKey {
    /// The key a folder's set is stored under: the normalised absolute path (no trailing slash; `/` stays `/`).
    public static func normalize(_ path: String) -> String { PathUtil.normalize(path) }
}
