import Foundation
import Synchronization

/// Remembers, on disk, which folders have a copy in progress — so the hidden working folders (`.se-copy-<id>-…`) of a copy that
/// never finished (the app was killed, the Mac lost power) are found and removed at the next launch instead of staying in the
/// user's folders for ever, invisible and as big as what was being copied.
///
/// One entry per operation (a paste of 10,000 files is ONE entry: two small writes, not 20,000): `begin` writes it before the
/// first working folder is made, `end` removes it when the operation returned — whatever it returned, because an operation that
/// returns has already removed its working folders itself. What is still listed when the app starts belongs to a run that died.
/// `sweepLeftovers()` removes exactly those: only directories, only in the folders the entry names, only with that operation's own
/// id in the name, and never those of a process that is still alive (a second copy of the app using the same settings folder).
public final class StagingLedger: Sendable {
    struct Entry: Codable, Equatable {
        var pid: Int32
        var folders: [String]
    }

    public static let prefix = ".se-copy-"

    private let file: URL
    private let processID: Int32
    private let isAlive: @Sendable (Int32) -> Bool
    /// What the file held when this run started: the candidates of `sweepLeftovers` (never an operation of this run).
    private let inherited: [String: Entry]
    private let live: Mutex<[String: Entry]>

    public init(
        file: URL, processID: Int32 = getpid(),
        isAlive: @escaping @Sendable (Int32) -> Bool = { kill($0, 0) == 0 || errno == EPERM }
    ) {
        self.file = file
        self.processID = processID
        self.isAlive = isAlive
        let found = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        inherited = found
        live = Mutex(found)
    }

    /// The name of a working folder of operation `id` (unique per item).
    public static func holderName(operation id: String) -> String { "\(prefix)\(id)-\(UUID().uuidString.prefix(8))" }

    /// Is `name` the name of a working folder (`.se-copy-<operation uuid>-…`)? A list never shows one, hidden files or not.
    public static func isHolderName(_ name: String) -> Bool {
        guard name.hasPrefix(prefix) else { return false }
        let rest = name.dropFirst(prefix.count)
        return rest.count > 37 && UUID(uuidString: String(rest.prefix(36))) != nil && rest.dropFirst(36).first == "-"
    }

    /// An operation is about to make working folders in `folders`; returns its id (part of every working folder's name).
    public func begin(in folders: [URL]) -> String {
        let id = UUID().uuidString
        live.withLock {
            $0[id] = Entry(pid: processID, folders: Array(Set(folders.map(\.fileNormalized.path))).sorted())
            save($0)
        }
        return id
    }

    /// The operation returned: its working folders are gone.
    public func end(_ id: String) {
        live.withLock {
            guard $0.removeValue(forKey: id) != nil else { return }
            save($0)
        }
    }

    /// An earlier run's working folder is taken up again by this run (a Super Drop transfer that goes on, NB6): it is this process's now, so no other
    /// launch sweeps it while it is in use. `folder` is the working folder; the operation is the id in its name.
    public func adopt(holder folder: URL) {
        guard let operation = SuperDropResumeFiles.operation(ofHolderNamed: folder.lastPathComponent) else { return }
        live.withLock {
            $0[operation] = Entry(pid: processID, folders: [folder.deletingLastPathComponent().fileNormalized.path])
            save($0)
        }
    }

    /// Remove what earlier runs left behind; answers what was removed. Blocking — call it off the main thread, once, at launch.
    @discardableResult
    public func sweepLeftovers() -> [URL] { sweep(keeping: { _ in false }).removed }

    /// As `sweepLeftovers`, except that a working folder `keeping` says belongs to a transfer that may still go on (a paused Super Drop transfer, NB6) stays,
    /// with its entry, and is answered in `kept`. Anything `keeping` does not claim is removed as always.
    public func sweep(keeping: (URL) -> Bool) -> (removed: [URL], kept: [URL]) {
        var removed: [URL] = []
        var kept: [URL] = []
        for (id, entry) in inherited.sorted(by: { $0.key < $1.key }) {
            // a live process other than us still owns it (pid reuse aside: then it waits for the next launch)
            if entry.pid != processID, isAlive(entry.pid) { continue }
            guard UUID(uuidString: id) != nil else {
                forget(id)
                continue
            }
            var keptHere = false
            for folder in entry.folders {
                let directory = URL(fileURLWithPath: folder, isDirectory: true)
                let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
                for name in names where name.hasPrefix("\(Self.prefix)\(id)-") {
                    let holder = directory.appendingPathComponent(name)
                    // our own working folder is a real directory; anything else under that name is not ours to remove
                    guard let info = FileSystem.linkInfo(holder), FileSystem.isDirectory(info) else { continue }
                    if keeping(holder) {
                        kept.append(holder.fileNormalized)
                        keptHere = true
                        continue
                    }
                    FileOperations.removeTree(holder)
                    if !FileSystem.exists(holder) { removed.append(holder.fileNormalized) }
                }
            }
            if !keptHere { forget(id) }
        }
        return (removed, kept)
    }

    private func forget(_ id: String) {
        live.withLock {
            guard $0.removeValue(forKey: id) != nil else { return }
            save($0)
        }
    }

    /// Best effort: a ledger that cannot be written only means a crash leaves its working folder behind, as before.
    private func save(_ entries: [String: Entry]) {
        if entries.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return
        }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(entries) { try? data.write(to: file, options: .atomic) }
    }
}
