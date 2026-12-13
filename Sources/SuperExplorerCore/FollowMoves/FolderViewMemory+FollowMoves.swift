import Foundation

extension FolderViewMemory {
    /// A folder that was renamed or moved (and everything remembered inside it) keeps its view under the new path. Uses only the public
    /// surface: a rebased entry is forgotten under the old path and remembered under the new one, which makes it the newest.
    public mutating func followMoves(_ moves: [PathMove]) {
        guard !moves.isEmpty else { return }
        var moved: [(old: URL, new: URL, mode: String)] = []
        for (path, mode) in modes.sorted(by: { $0.key < $1.key }) {
            let old = URL(fileURLWithPath: path, isDirectory: true)
            let new = PathRebase.rebase(old, moves)
            guard new.fileNormalized.path != old.fileNormalized.path else { continue }
            moved.append((old, new, mode))
        }
        // every old path first: folders that swapped names (a batch rename) must not forget what was just remembered
        for entry in moved { forget(entry.old) }
        for entry in moved { remember(entry.mode, for: entry.new) }
    }
}
