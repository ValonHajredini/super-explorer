import Foundation

/// An item that was moved or renamed: everything at or under `from` is now at or under `to`.
public struct PathMove: Sendable, Equatable, Hashable {
    public var from: URL
    public var to: URL

    public init(from: URL, to: URL) {
        self.from = from.fileNormalized
        self.to = to.fileNormalized
    }
}

/// The pure rules of "everything that remembers a path follows a moved, renamed or trashed folder" (Hap's `rebaseAll`,
/// `movesOf`, `trashedOf`, `trashLandings`). The stores that keep paths (panes and their history, the per-folder view and
/// sort memory, Favorites, groups, the Drop Stack, launcher sets) call `rebase` from the `FollowMoves` seam.
public enum PathRebase {
    /// Is `path` the folder itself or something inside it? (by path components, never by a prefix of a name)
    public static func isSameOrInside(_ path: String, of folder: String) -> Bool {
        path == folder || (folder == "/" ? path.hasPrefix("/") : path.hasPrefix(folder + "/"))
    }

    /// Where `url` is after `moves` happened together. **One move applies, never a chain**: when several contain the path the
    /// innermost (longest `from`) wins — `/a` → `/b` together with `/a/c` → `/x` leave `/a/c/d` at `/x/d` — and a path that was
    /// just moved *to* `/b` is not moved again by a `/b` → `/c` that belongs to another item. A move of `/` or onto itself is ignored.
    /// (For one path. Whoever has several makes ONE `PathMoveTable` and asks that.)
    public static func rebase(_ url: URL, _ moves: [PathMove]) -> URL { PathMoveTable(moves).rebase(url) }

    /// `rebase` over a list, leaving what no move touches alone.
    public static func rebase(_ urls: [URL], _ moves: [PathMove]) -> [URL] {
        let table = PathMoveTable(moves)
        return urls.map(table.rebase)
    }

    /// `path` (normalised) itself, then each folder it is in, the innermost first. Never `/` above something else.
    static func upwards(from path: String) -> some Sequence<Substring> {
        sequence(first: path[...]) { inner in
            guard let slash = inner.utf8.lastIndex(of: UInt8(ascii: "/")), slash != inner.startIndex else { return nil }
            return inner[..<slash]
        }
    }

    // MARK: what a journal entry means for paths

    /// The path moves an entry made: what a `move` or `rename` carried from `from` to `to`. Copies, duplicates and new items put
    /// new things in place and move nothing; a trash is not a move (see `trashed`).
    public static func moves(of entry: JournalEntry) -> [PathMove] { moves(op: entry.op, items: entry.items) }

    public static func moves(op: JournalOp, items: [JournalItem]) -> [PathMove] {
        guard op == .move || op == .rename else { return [] }
        return items.compactMap { item in
            guard let from = item.from, let to = item.to, from.fileNormalized != to.fileNormalized else { return nil }
            return PathMove(from: from, to: to)
        }
    }

    /// The paths an entry sent to the Trash (where they were).
    public static func trashed(of entry: JournalEntry) -> [URL] { trashed(op: entry.op, items: entry.items) }

    public static func trashed(op: JournalOp, items: [JournalItem]) -> [URL] {
        guard op == .trash else { return [] }
        return items.compactMap { $0.from?.fileNormalized }
    }

    /// Where a folder that is `path` (or has `path` inside it) goes when `trashed` went to the Trash: the folder that held the
    /// OUTERMOST trashed item on the way — that one certainly still exists. `nil` when `path` is not affected.
    public static func landing(of path: URL, trashed: [URL]) -> URL? { TrashedPathTable(trashed).landing(of: path) }

    /// `selection` without the trashed items and whatever was inside them.
    public static func withoutTrashed(_ selection: [URL], trashed: [URL]) -> [URL] {
        let table = TrashedPathTable(trashed)
        return selection.filter { !table.holds($0.path) }
    }
}

/// Moves made together, looked up by where they came from. After every move or rename the app asks it for each path it remembers: what is
/// selected in every tab, a history of 200 folders, the views of 2,000 — and a path only walks up its own folders to find out. Compared with
/// the moves one by one, 1,000 selected files moved to another folder held the main thread for ten seconds (X28).
public struct PathMoveTable: Sendable {
    private let destinations: [Substring: String]
    /// The folders something was moved out of.
    private let left: Set<Substring>

    public init(_ moves: [PathMove]) { self.init(moves.lazy.map { ($0.from.path, $0.to.path) }) }

    public init(_ moves: some Collection<(from: String, to: String)>) {
        var destinations: [Substring: String] = [:]
        var left: Set<Substring> = []
        destinations.reserveCapacity(moves.count)
        for move in moves {
            let from = PathUtil.normalize(move.from), to = PathUtil.normalize(move.to)
            if from == "/" || from == to || destinations[from[...]] != nil { continue }
            destinations[from[...]] = to
            left.insert(PathRebase.upwards(from: from).dropFirst().first { _ in true } ?? "/")
        }
        self.destinations = destinations
        self.left = left
    }

    public var isEmpty: Bool { destinations.isEmpty }

    /// Did `folder` move, or something that was in it?
    public func touches(folder: String) -> Bool { left.contains(PathUtil.normalize(folder)[...]) || destination(of: folder) != nil }

    /// Where the item at `path` is now (the rules of `PathRebase.rebase`); `nil` when no move touches it.
    public func destination(of path: String) -> String? {
        guard !destinations.isEmpty else { return nil }
        let path = PathUtil.normalize(path)
        for folder in PathRebase.upwards(from: path) {
            if let to = destinations[folder] { return PathUtil.normalize(to + path[folder.endIndex...]) }
        }
        return nil
    }

    public func rebase(_ url: URL) -> URL { destination(of: url.path).map(PathUtil.url) ?? url }
}

/// What went to the Trash together, looked up the same way.
public struct TrashedPathTable: Sendable {
    private let gone: Set<Substring>

    public init(_ trashed: [URL]) { gone = Set(trashed.map { PathUtil.normalize($0.path)[...] }) }

    /// Is this one of the trashed items, or was it in one?
    public func holds(_ path: String) -> Bool { PathRebase.upwards(from: PathUtil.normalize(path)).contains(where: gone.contains) }

    /// `PathRebase.landing`.
    public func landing(of url: URL) -> URL? {
        var outermost: Substring?
        for folder in PathRebase.upwards(from: PathUtil.normalize(url.path)) where folder != "/" && gone.contains(folder) { outermost = folder }
        return outermost.map { PathUtil.url(String($0)).parentFolder }
    }
}
