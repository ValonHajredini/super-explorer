import Foundation

// The Drop Stack (DS1; Hap's E8): a card at the top of the sidebar that COLLECTS files from many folders — references only, nothing
// is moved by collecting — and then moves, copies or drags them out together. The rules live here, pure and unit-tested; the app side
// (`Features/DropStack`) draws them and keeps them in settings namespace `dropstack`.

/// `<userData>/settings/dropstack.json`. Written leniently: a file from another build, a hand-edited one or a damaged item must never
/// cost the user the stack (an unknown field is ignored, a missing one takes its default, a bad item is dropped).
public struct DropStackFile: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        public var path: String
        public init(path: String) { self.path = path }
    }

    public var version: Int
    public var items: [Item]
    /// "Keep the stack after moving": after a move the items stay in the stack (now at their new place) instead of leaving it.
    public var keepAfterMove: Bool
    /// The card's item list is open (it shows the items one by one) or closed (fan, count and the buttons only).
    public var expanded: Bool

    public static let currentVersion = 1

    public init(items: [Item] = [], keepAfterMove: Bool = false, expanded: Bool = true) {
        version = Self.currentVersion
        self.items = items
        self.keepAfterMove = keepAfterMove
        self.expanded = expanded
    }

    private enum CodingKeys: String, CodingKey { case version, items, keepAfterMove, expanded }

    /// One damaged item never costs the user the others.
    private struct Lenient: Decodable {
        let item: Item?
        init(from decoder: Decoder) throws { item = try? Item(from: decoder) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? Self.currentVersion
        items = ((try? c.decode([Lenient].self, forKey: .items)) ?? []).compactMap(\.item)
        keepAfterMove = ((try? c.decodeIfPresent(Bool.self, forKey: .keepAfterMove)) ?? nil) ?? false
        expanded = ((try? c.decodeIfPresent(Bool.self, forKey: .expanded)) ?? nil) ?? true
    }
}

/// What is known of one item of the stack without opening it (read off the main thread by the app): what its size is and whether it is
/// a directory on disk (a folder or a package, whose size is not known without a walk).
public struct DropStackFacts: Equatable, Sendable {
    public var isDirectoryOnDisk: Bool
    public var size: Int64?

    public init(isDirectoryOnDisk: Bool, size: Int64?) {
        self.isDirectoryOnDisk = isDirectoryOnDisk
        self.size = size
    }
}

/// The paths in the stack, in the order they were collected, and the rules that change them. A plain value: the store holds one,
/// every change goes through a `mutating` function that says whether anything changed (so nothing is saved for nothing).
///
/// A path is **absolute and normalised** (`PathUtil.normalize`, never symlink-resolved: what the user dragged is what the card shows) and an
/// item is told apart from another by `key` (the same path in NFC), so `/a/b/` and `/a/b`, or a name typed decomposed, are one item.
public struct DropStack: Equatable, Sendable {
    /// A stack holds this many items at most (a 100,000-file selection dropped by mistake must not make the card, the file watch and the
    /// settings file huge). What does not fit is left out and the card says so.
    public static let maxItems = 10_000

    public private(set) var paths: [String]
    private var keys: Set<String>

    public init(_ paths: [String] = []) {
        self.paths = []
        keys = []
        _ = add(paths)
    }

    public init(restoring file: DropStackFile?) {
        self.init((file?.items ?? []).map(\.path))
    }

    public var file: DropStackFile { DropStackFile(items: paths.map(DropStackFile.Item.init(path:))) }

    public var count: Int { paths.count }
    public var isEmpty: Bool { paths.isEmpty }

    // MARK: spelling

    /// The path as the stack keeps it, or `nil` for something that is no absolute path (and for `/`, which cannot be collected).
    public static func clean(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        let normal = PathUtil.normalize(path)
        return normal == "/" ? nil : normal
    }

    /// What tells two spellings of one path apart: the normalised path in NFC (a name dragged from Finder is NFD, ours may be NFC).
    public static func key(_ path: String) -> String { PathUtil.normalize(path).precomposedStringWithCanonicalMapping }

    public func contains(_ path: String) -> Bool { keys.contains(Self.key(path)) }

    /// The nearest folder ABOVE `key` (a `key` spelling, never `key` itself) that is in `set`, walking up one component at a time — so a
    /// question about a whole stack costs its items × their depth, never items × items (10,000 items must stay instant).
    static func nearestAncestor(of key: String, in set: Set<String>) -> String? {
        guard !set.isEmpty else { return nil }
        var end = key.endIndex
        while let slash = key[..<end].lastIndex(of: "/"), slash > key.startIndex {
            let parent = String(key[..<slash])
            if set.contains(parent) { return parent }
            end = slash
        }
        return nil
    }

    // MARK: changing

    public struct Added: Equatable, Sendable {
        /// The paths that are new to the stack (in order).
        public var added: [String]
        /// How many new ones did not fit (`maxItems`).
        public var leftOut: Int
    }

    /// Append `candidates` (anything that is no absolute path, `/`, or already in the stack is skipped).
    @discardableResult
    public mutating func add(_ candidates: [String]) -> Added {
        var added: [String] = []
        var leftOut = 0
        for candidate in candidates {
            guard let path = Self.clean(candidate), !keys.contains(Self.key(path)) else { continue }
            guard paths.count < Self.maxItems else {
                leftOut += 1
                continue
            }
            keys.insert(Self.key(path))
            paths.append(path)
            added.append(path)
        }
        return Added(added: added, leftOut: leftOut)
    }

    /// Take one item out. `false` when it is not in the stack.
    @discardableResult
    public mutating func remove(_ path: String) -> Bool { remove(keys: [Self.key(path)]) }

    /// Take every item whose `key` is in `dropped` out.
    @discardableResult
    public mutating func remove(keys dropped: Set<String>) -> Bool {
        guard !dropped.isDisjoint(with: keys) else { return false }
        paths.removeAll { dropped.contains(Self.key($0)) }
        keys.subtract(dropped)
        return true
    }

    /// Empty the stack. `false` when it already was.
    @discardableResult
    public mutating func clear() -> Bool {
        guard !paths.isEmpty else { return false }
        paths = []
        keys = []
        return true
    }

    /// Items inside — or being — one of `gone` (went to the Trash, or left the stack with a folder that was moved away by a drag).
    @discardableResult
    public mutating func forget(subtreesOf gone: [String]) -> Bool {
        guard !paths.isEmpty else { return false }  // a trash of 10,000 files costs an empty stack nothing
        let goneKeys = Set(gone.compactMap(Self.clean).map(Self.key))
        guard !goneKeys.isEmpty else { return false }
        let doomed = Set(
            paths.map(Self.key).filter { own in goneKeys.contains(own) || Self.nearestAncestor(of: own, in: goneKeys) != nil })
        return remove(keys: doomed)
    }

    /// Files went `from` → `to` (a move or a rename; everything under a moved folder goes with it). The innermost move wins, never a chain.
    /// Two items that end up at the same place become one.
    @discardableResult
    public mutating func rebase(_ moves: [(from: String, to: String)]) -> Bool {
        guard !moves.isEmpty, !paths.isEmpty else { return false }
        let table = DropStackMoves.Table(moves)
        let moved = paths.map { table.rebase($0) }
        guard moved != paths else { return false }
        paths = []
        keys = []
        _ = add(moved)
        return true
    }

    /// Put `new` in place of the items (the stack after a transfer; the same cleaning as `init`).
    @discardableResult
    public mutating func replace(with new: [String]) -> Bool {
        let next = DropStack(new)
        guard next != self else { return false }
        self = next
        return true
    }
}

public enum DropStackMoves {
    /// Where `path` is after `moves` (`from` → `to`, all made together). One move applies, never a chain: the innermost one that contains
    /// the path wins, and a name that merely starts the same is not inside. A move of `/` or onto itself is ignored.
    /// (U1's `PathRebase` is the same rule for every store that keeps paths.)
    public static func rebase(_ path: String, _ moves: [(from: String, to: String)]) -> String { Table(moves).rebase(path) }

    /// The moves looked up by where they came from (by `DropStack.key`, so an NFD path from Finder meets the NFC one of a file operation):
    /// rebasing a path walks up its own components, so a stack of n items and a move of m items cost n × depth, never n × m.
    struct Table {
        private var to: [String: String] = [:]
        private var froms: Set<String> = []

        init(_ moves: [(from: String, to: String)]) {
            for move in moves {
                let from = PathUtil.normalize(move.from)
                let destination = PathUtil.normalize(move.to)
                if from == "/" || from == destination { continue }
                to[DropStack.key(from)] = destination
            }
            froms = Set(to.keys)
        }

        func rebase(_ path: String) -> String {
            guard !to.isEmpty else { return path }
            let p = PathUtil.normalize(path)
            let key = DropStack.key(p)
            // the path itself, then each folder above it: the first one that moved is the innermost move
            let from: String
            if to[key] != nil {
                from = key
            } else if let above = DropStack.nearestAncestor(of: key, in: froms) {
                from = above
            } else {
                return path
            }
            guard let destination = to[from] else { return path }
            // the rest of the path below the moved folder, by components (a key and its path have the same components)
            let depth = from.split(separator: "/", omittingEmptySubsequences: true).count
            let rest = p.split(separator: "/", omittingEmptySubsequences: true).dropFirst(depth)
            return PathUtil.normalize(([destination] + rest.map(String.init)).joined(separator: "/"))
        }
    }
}

// MARK: - the card's numbers

/// "4 items from 3 folders · 2.6 MB" — what the card says under its title.
public struct DropStackSummary: Equatable, Sendable {
    public var count: Int
    /// How many different folders the items come from.
    public var folders: Int
    /// Bytes of the files whose size is known.
    public var bytes: Int64
    /// At least one file's size is in `bytes`.
    public var hasSizes: Bool
    /// A folder or package is in the stack: its size is not in `bytes` (it would take a walk).
    public var hasFolders: Bool

    public init(paths: [String], facts: [String: DropStackFacts]) {
        count = paths.count
        var parents = Set<String>()
        var last = ""  // (items collected together lie in one folder; the card works this out each time it is drawn, X28)
        var bytes: Int64 = 0
        var hasSizes = false
        var hasFolders = false
        for path in paths {
            let parent = PathUtil.folder(of: PathUtil.normalize(path))
            if parent != last {
                parents.insert(DropStack.key(parent))
                last = parent
            }
            guard let known = facts[path] else { continue }
            if known.isDirectoryOnDisk {
                hasFolders = true
            } else if let size = known.size {
                bytes += size
                hasSizes = true
            }
        }
        folders = parents.count
        self.bytes = bytes
        self.hasSizes = hasSizes
        self.hasFolders = hasFolders
    }

    public static func folderCountText(_ n: Int) -> String { n == 1 ? String(localized: "1 folder") : String(localized: "\(n) folders") }

    public var text: String {
        let items = Formatting.itemCount(count)
        let places = Self.folderCountText(folders)
        var line = String(localized: "\(items) from \(places)")
        if hasSizes { line += " · " + Formatting.formatSize(bytes) }
        return line
    }

    /// The tooltip, when the total leaves something out.
    public var note: String? { hasFolders ? String(localized: "Folder sizes are not included.") : nil }
}

// MARK: - are the items still there?

/// Telling an item that is gone from one that is only out of reach.
public enum DropStackCheck {
    public enum Status: String, Equatable, Sendable {
        /// There (or cannot be told apart from there: an item the app may not look at is kept, never dropped on a guess).
        case present
        /// Deleted, renamed or moved by somebody else.
        case missing
        /// On a disk that is not connected: it looks deleted (ENOENT) but is only away, so it stays, dimmed.
        case offline
    }

    /// The mount point of the external volume a path lives on (`/Volumes/USB/a/b.txt` → `/Volumes/USB`), or nil for everything else.
    public static func volumeRoot(of path: String) -> String? {
        let parts = PathUtil.normalize(path).split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "Volumes" else { return nil }
        return "/Volumes/" + parts[1]
    }

    /// Is a disk mounted at `root` (`/Volumes/<name>`)? A folder left behind there by a disk that went away (or made by hand) is no disk:
    /// what is mounted lives on another device than the folder holding it (the startup disk's link in `/Volumes` leads to `/`, another
    /// device too). Unknown = not mounted, so an item is kept dimmed rather than dropped on a guess.
    public static func isMountPoint(_ root: String) -> Bool {
        var volume = stat()
        var parent = stat()
        guard stat(root, &volume) == 0, stat((root as NSString).deletingLastPathComponent, &parent) == 0 else { return false }
        return volume.st_dev != parent.st_dev
    }

    /// `errorNumber` is what `lstat` said (`nil` = it worked); `volumeMounted` answers "is the volume this path is on there?" (only asked
    /// for a path on `/Volumes`).
    public static func status(errorNumber: Int32?, volumeMounted: Bool) -> Status {
        guard let errorNumber else { return .present }
        switch errorNumber {
        case ENOENT, ENOTDIR: return volumeMounted ? .missing : .offline
        default: return .present  // permission or I/O trouble: we cannot say it is gone
        }
    }
}
