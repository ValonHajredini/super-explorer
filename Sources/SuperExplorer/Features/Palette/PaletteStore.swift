import Foundation
import SuperExplorerCore

/// The palette's "recently used" commands and folders (settings namespace `palette`), one store for the app.
final class PaletteStore {
    static let shared = PaletteStore()
    private static let namespace = "palette"

    private(set) var recents: PaletteRecents

    private init() {
        recents = AppServices.shared.settings.get(Self.namespace, fallback: PaletteRecents())
    }

    func note(command: String) { change { $0.note(command: command) } }

    /// `paths` were visited, oldest first.
    func note(folders paths: [String]) {
        change { recents in paths.forEach { recents.note(folder: $0) } }
    }

    func follow(_ moves: [PathMove]) { change { $0.follow(moves) } }

    /// What went to the Trash (and everything inside it) is not a place to go back to.
    func forget(trashed: [URL]) {
        let gone = trashed.map { PathUtil.normalize($0.path) }
        let inside = recents.folders.filter { folder in
            gone.contains { PathRebase.isSameOrInside(PathUtil.normalize(folder), of: $0) }
        }
        change { $0.forget(Set(inside)) }
    }

    /// Forget the remembered folders that are gone (deleted, or a file took the name). Returns whether any were.
    /// The disk is asked off the main thread: a folder on a network volume can make that wait.
    func dropMissing() async -> Bool {
        let gone = await Self.missing(recents.folders)
        guard !gone.isEmpty else { return false }
        change { $0.forget(gone) }
        return true
    }

    @concurrent
    private nonisolated static func missing(_ paths: [String]) async -> Set<String> {
        var gone = Set<String>()
        for path in paths {
            var info = stat()
            if stat(path, &info) == 0 {
                if info.st_mode & S_IFMT != S_IFDIR { gone.insert(path) }
            } else if errno == ENOENT || errno == ENOTDIR {
                gone.insert(path)  // a folder that is there but may not be read stays
            }
        }
        return gone
    }

    private func change(_ edit: (inout PaletteRecents) -> Void) {
        var next = recents
        edit(&next)
        guard next != recents else { return }
        recents = next
        do {
            try AppServices.shared.settings.set(Self.namespace, next)
        } catch {
            NSLog("palette: could not save: \(error)")
        }
    }
}
