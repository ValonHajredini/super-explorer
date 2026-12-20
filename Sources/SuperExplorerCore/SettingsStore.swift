import Foundation

/// JSON settings, one file per namespace: `<root>/settings/<ns>.json` (Hap's `settings.get/set`).
/// A stateless value: every call reads / writes the file, so two windows (or two processes) never hold stale copies.
/// The files name the user's folders (session, Favorites, history), so only their owner can read them (H5).
public struct SettingsStore: Sendable {
    public let directory: URL

    /// `root` is the app's `userData` folder.
    public init(userData root: URL) {
        self.directory = root.appendingPathComponent("settings", isDirectory: true)
    }

    public enum SettingsError: Error { case badNamespace(String) }

    /// The file a namespace lives in (for a store that has to look at the bytes itself, e.g. to tell a damaged file from a missing one).
    public func fileURL(_ ns: String) throws -> URL { try file(ns) }

    func file(_ ns: String) throws -> URL {
        // a namespace is a plain file stem: no slashes, no dots at the start, never empty
        guard !ns.isEmpty, !ns.contains("/"), !ns.hasPrefix("."), !ns.contains("\0") else {
            throw SettingsError.badNamespace(ns)
        }
        return directory.appendingPathComponent("\(ns).json")
    }

    /// At launch: the settings folder's parent, the folder and the files already in it (an earlier version left them readable
    /// by others) are closed to everybody but their owner. A missing folder is made that way by the first `set`.
    public func closeToOthers() {
        let files = FileManager.default
        func restrict(_ url: URL, _ mode: Int) {
            // never through a link: what it points at is not ours to change
            guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false else { return }
            try? files.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        }
        restrict(directory.deletingLastPathComponent(), 0o700)
        restrict(directory, 0o700)
        for url in (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] { restrict(url, 0o600) }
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
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
        // a volume without permissions (a network home) must not turn a saved setting into a failure
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public func remove(_ ns: String) throws {
        let url = try file(ns)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}
