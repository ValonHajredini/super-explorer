import Foundation

extension FolderViewMemory {
    /// A folder that was renamed or moved (and everything remembered inside it) keeps its view under the new path. Uses only the public
    /// surface: a rebased entry is forgotten under the old path and remembered under the new one, which makes it the newest.
    public mutating func followMoves(_ moves: [PathMove]) {
        guard !moves.isEmpty else { return }
        for (path, mode) in modes.sorted(by: { $0.key < $1.key }) {
            let old = URL(fileURLWithPath: path, isDirectory: true)
            let new = PathRebase.rebase(old, moves)
            guard new.fileNormalized.path != old.fileNormalized.path else { continue }
            forget(old)
            remember(mode, for: new)
        }
    }
}
