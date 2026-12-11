import Foundation

extension ListViewSettings {
    /// Folders that were renamed or moved together keep their sort and columns (L1's per-folder memory) under the new paths — and so
    /// do the folders inside them. Like `PathRebase.rebase`, one move applies per folder (the innermost), never a chain; a choice
    /// that lands on a path that already had one replaces it (the folder that is there now is the one that was moved).
    public mutating func followMoves(_ moves: [PathMove]) {
        guard !moves.isEmpty else { return }
        var kept: [String: Choice] = [:]
        var moved: [String: Choice] = [:]
        for (path, choice) in folders {
            let new = PathRebase.rebase(URL(fileURLWithPath: path, isDirectory: true), moves).path
            if new == path { kept[path] = choice } else { moved[new] = choice }
        }
        guard !moved.isEmpty else { return }
        folders = kept.merging(moved) { _, new in new }
    }
}
