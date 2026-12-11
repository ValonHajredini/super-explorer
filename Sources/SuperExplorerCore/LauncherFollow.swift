import Foundation

// A renamed or moved folder keeps its launcher set (LB1; Hap's E2.5 "launcher apps follow a moved folder"): the set follows its
// folder to the new path, and an app item follows its `.app` bundle.

/// One folder or file that changed place: `from` → `to`, both normalised absolute paths.
public struct LauncherMove: Sendable, Equatable {
    public var from: String
    public var to: String

    public init(from: String, to: String) {
        self.from = LauncherKey.normalize(from)
        self.to = LauncherKey.normalize(to)
    }
}

public enum LauncherFollow {
    /// `path` after the moves: a path equal to a `from`, or inside it, goes with it. One move applies, the innermost wins; a name
    /// that merely starts the same (`/a/Proj` vs `/a/Project`) is not inside.
    public static func rebase(_ path: String, _ moves: [LauncherMove]) -> String {
        let key = LauncherKey.normalize(path)
        var best: LauncherMove?
        for move in moves where key == move.from || key.hasPrefix(move.from == "/" ? "/" : move.from + "/") {
            if best == nil || move.from.count > best!.from.count { best = move }
        }
        guard let move = best else { return path }
        return move.to + key.dropFirst(move.from.count)
    }

    /// The sets after the moves; nil when nothing moved. A set whose new key is taken by another (a folder renamed onto a name that
    /// has a set) keeps the moved folder's set: the folder that is there now is the one that moved.
    public static func rebased(_ sets: [String: LauncherSet], _ moves: [LauncherMove]) -> [String: LauncherSet]? {
        guard !moves.isEmpty else { return nil }
        var changed = false
        var out: [String: LauncherSet] = [:]
        // unmoved keys first, so a moved set wins over a stale one that used to live at its new path
        let moved = sets.filter { rebase($0.key, moves) != $0.key }
        for (folder, set) in sets where moved[folder] == nil { out[folder] = remapApps(set, moves, &changed) }
        for (folder, set) in moved {
            changed = true
            out[rebase(folder, moves)] = remapApps(set, moves, &changed)
        }
        return changed ? out : nil
    }

    private static func remapApps(_ set: LauncherSet, _ moves: [LauncherMove], _ changed: inout Bool) -> LauncherSet {
        var copy = set
        for index in copy.items.indices {
            guard case .app(let path, let bundleID) = copy.items[index].kind else { continue }
            let next = rebase(path, moves)
            if next != path {
                copy.items[index].kind = .app(path: next, bundleID: bundleID)
                changed = true
            }
        }
        return copy
    }
}
