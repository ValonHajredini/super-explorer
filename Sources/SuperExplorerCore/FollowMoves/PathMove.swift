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
    public static func rebase(_ url: URL, _ moves: [PathMove]) -> URL {
        let path = PathUtil.normalize(url.path)
        guard let best = innermost(containing: path, in: moves) else { return url }
        let from = PathUtil.normalize(best.from.path)
        let tail = path.dropFirst(from.count)  // "" or "/inner/…"
        return PathUtil.url(PathUtil.normalize(best.to.path) + tail)
    }

    /// `rebase` over a list, leaving what no move touches alone; `nil` entries stay `nil`.
    public static func rebase(_ urls: [URL], _ moves: [PathMove]) -> [URL] { urls.map { rebase($0, moves) } }

    /// The move that applies to `path`, if any (the innermost one).
    static func innermost(containing path: String, in moves: [PathMove]) -> PathMove? {
        var best: PathMove?
        var bestLength = -1
        for move in moves {
            let from = PathUtil.normalize(move.from.path)
            if from == "/" || from == PathUtil.normalize(move.to.path) { continue }
            guard isSameOrInside(path, of: from), from.count > bestLength else { continue }
            best = move
            bestLength = from.count
        }
        return best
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
    public static func landing(of path: URL, trashed: [URL]) -> URL? {
        let here = PathUtil.normalize(path.path)
        var outermost: String?
        for gone in trashed {
            let g = PathUtil.normalize(gone.path)
            guard g != "/", isSameOrInside(here, of: g) else { continue }
            if outermost == nil || g.count < outermost!.count { outermost = g }
        }
        return outermost.map { PathUtil.url($0).parentFolder }
    }

    /// `selection` without the trashed items and whatever was inside them.
    public static func withoutTrashed(_ selection: [URL], trashed: [URL]) -> [URL] {
        let gone = trashed.map { PathUtil.normalize($0.path) }
        return selection.filter { url in
            let p = PathUtil.normalize(url.path)
            return !gone.contains { isSameOrInside(p, of: $0) }
        }
    }
}
