import Foundation

extension FolderViewMemory {
    /// A folder that was renamed or moved (and everything remembered inside it) keeps its view under the new path. Uses only the public
    /// surface: a rebased entry is forgotten under the old path and remembered under the new one, which makes it the newest.
    public mutating func followMoves(_ moves: [PathMove]) {
        let table = PathMoveTable(moves)
        guard !table.isEmpty else { return }
        let moved = modes
            .compactMap { path, mode in table.destination(of: path).map { (old: PathUtil.url(path), new: PathUtil.url($0), mode: mode) } }
            .sorted { $0.old.path < $1.old.path }
        // every old path first: folders that swapped names (a batch rename) must not forget what was just remembered
        for entry in moved { forget(entry.old) }
        for entry in moved { remember(entry.mode, for: entry.new) }
    }
}
