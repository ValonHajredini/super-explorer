import Foundation

/// A throw-away folder tree under `/private/tmp/se-fixture-*`. Tests only ever look at fixtures — never at the
/// developer's real folders — so screenshots show fixture names and nothing private.
///
///     let fx = try Fixture.make(["Alpha": .folder, "a.txt": "text", "Beta/b.md": "# b", "Foo.app": .folder])
public struct Fixture: Sendable {
    public enum Node: Sendable, ExpressibleByStringLiteral {
        case folder
        case file(String)
        case data(Data)
        case sized(Int)  // a file of this many bytes

        public init(stringLiteral value: String) { self = .file(value) }
    }

    public let url: URL
    public var path: String { url.path }
    public var name: String { url.lastPathComponent }

    private static let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)

    /// Create the tree. Keys are paths relative to the fixture (`"Beta/b.md"` creates `Beta`). Sweeps stale fixtures first.
    public static func make(_ tree: [String: Node] = [:], prefix: String = "se-fixture") throws -> Fixture {
        Cleanup.sweepOnce()
        let suffix = String(UUID().uuidString.lowercased().prefix(8))
        let url = root.appendingPathComponent("\(prefix)-\(suffix)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let fixture = Fixture(url: url)
        // folders first, so "Beta/b.md" never races a "Beta" entry
        for (rel, node) in tree.sorted(by: { $0.key < $1.key }) { try fixture.create(rel, node) }
        return fixture
    }

    /// A home-folder fixture: Desktop, Documents, Downloads (plus anything in `extra`).
    public static func makeHome(_ extra: [String: Node] = [:]) throws -> Fixture {
        var tree: [String: Node] = ["Desktop": .folder, "Documents": .folder, "Downloads": .folder]
        for (k, v) in extra { tree[k] = v }
        return try make(tree, prefix: "se-home")
    }

    public func path(_ relative: String) -> String { url.appendingPathComponent(relative).path }

    public func create(_ relative: String, _ node: Node) throws {
        let target = url.appendingPathComponent(relative)
        let fm = FileManager.default
        switch node {
        case .folder:
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
        case .file(let text):
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: target)
        case .data(let data):
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target)
        case .sized(let bytes):
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 0x20, count: bytes).write(to: target)
        }
    }

    public func write(_ relative: String, _ text: String) throws { try create(relative, .file(text)) }
    public func mkdir(_ relative: String) throws { try create(relative, .folder) }
    public func remove(_ relative: String) throws { try FileManager.default.removeItem(at: url.appendingPathComponent(relative)) }
    public func rename(_ from: String, to: String) throws {
        try FileManager.default.moveItem(at: url.appendingPathComponent(from), to: url.appendingPathComponent(to))
    }

    public func delete() { try? FileManager.default.removeItem(at: url) }
}

/// Fixtures, profiles, sockets and logs the suites leave behind fill the disk (the Electron predecessor once filled
/// ~20 GB an hour): anything of ours in `/private/tmp` older than 30 minutes is removed, once per test process.
enum Cleanup {
    private static let done = LockedFlag()

    static func sweepOnce() {
        guard done.setOnce() else { return }
        let cutoff = Date().addingTimeInterval(-30 * 60)
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: "/private/tmp") else { return }
        // a drive fixture may still have its disk image mounted inside: removing the folder would empty the volume (and take a
        // live test's files with it). Those have their own, owner-aware sweep.
        DriveFixture.sweepStale()
        for name in names where isOurs(name) && !name.hasPrefix(DriveFixture.folderPrefix) {
            let path = "/private/tmp/\(name)"
            if let modified = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date, modified < cutoff {
                try? fm.removeItem(atPath: path)
            }
        }
    }

    private static func isOurs(_ name: String) -> Bool {
        ["se-fixture-", "se-home-", "se-ud-", "se-vol-", "se-e2e-run-", "se-core-", "se-settings-", "se-norm-"].contains { name.hasPrefix($0) }
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func setOnce() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if value { return false }
        value = true
        return true
    }
}
