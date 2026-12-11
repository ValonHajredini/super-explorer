import Foundation

/// JSON settings, one file per namespace: `<root>/settings/<ns>.json` (Hap's `settings.get/set`).
/// A stateless value: every call reads / writes the file, so two windows (or two processes) never hold stale copies.
public struct SettingsStore: Sendable {
    public let directory: URL

    /// `root` is the app's `userData` folder.
    public init(userData root: URL) {
        self.directory = root.appendingPathComponent("settings", isDirectory: true)
    }

    public enum SettingsError: Error { case badNamespace(String) }

    func file(_ ns: String) throws -> URL {
        // a namespace is a plain file stem: no slashes, no dots at the start, never empty
        guard !ns.isEmpty, !ns.contains("/"), !ns.hasPrefix("."), !ns.contains("\0") else {
            throw SettingsError.badNamespace(ns)
        }
        return directory.appendingPathComponent("\(ns).json")
    }

    /// The stored value, or `fallback` when the file is missing or unreadable.
    public func get<T: Decodable>(_ ns: String, as type: T.Type = T.self, fallback: T) -> T {
        guard let url = try? file(ns), let data = try? Data(contentsOf: url),
            let value = try? JSONDecoder().decode(T.self, from: data)
        else { return fallback }
        return value
    }

    public func get<T: Decodable>(_ ns: String, as type: T.Type = T.self) -> T? {
        guard let url = try? file(ns), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    /// Atomically replaces the namespace's file (creates the folder on first use).
    public func set<T: Encodable>(_ ns: String, _ value: T) throws {
        let url = try file(ns)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    public func remove(_ ns: String) throws {
        let url = try file(ns)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}
