import Foundation

/// Where an open Get Info window's item went when a file operation of this app moved, renamed or trashed it (or a folder above it).
/// Operations by other apps are found by file identity instead (`GetInfoLocator`).
public enum GetInfoFollow {
    public enum Outcome: Sendable, Equatable {
        /// The operation did not touch the item.
        case unchanged
        /// The item (or a folder above it) was renamed or moved: it is here now.
        case movedTo(URL)
        /// The item (or a folder above it) went to the Trash.
        case gone
    }

    /// What an entry of the file journal did to `url`.
    public static func apply(op: JournalOp, items: [JournalItem], to url: URL) -> Outcome {
        let here = url.fileNormalized
        switch op {
        case .rename, .move:
            for item in items {
                guard let from = item.from?.fileNormalized, let to = item.to?.fileNormalized else { continue }
                if let moved = rebased(here, from: from, to: to) { return .movedTo(moved) }
            }
            return .unchanged
        case .trash:
            for item in items {
                guard let from = item.from?.fileNormalized else { continue }
                if here == from || PathUtil.isInside(here, of: from) { return .gone }
            }
            return .unchanged
        case .copy, .duplicate, .newFolder, .newFile:
            return .unchanged
        }
    }

    /// `url` when `from` moved to `to`: the item itself, or something inside it (`/a/b/c.txt` after `/a/b` → `/a/x` is `/a/x/c.txt`).
    static func rebased(_ url: URL, from: URL, to: URL) -> URL? {
        if url == from { return to }
        guard PathUtil.isInside(url, of: from) else { return nil }
        let relative = url.pathComponents.dropFirst(from.pathComponents.count)
        return relative.reduce(to) { $0.appendingPathComponent($1) }.fileNormalized
    }
}

/// Finds an item again when it has been moved behind our back (Finder, a shell): by its file identity, as Favorites do with
/// bookmarks. Blocking; off the main thread.
public enum GetInfoLocator {
    public enum Result: Sendable, Equatable {
        /// Still at its path, or found elsewhere.
        case found(URL)
        /// Not there any more — or in a Trash.
        case gone
    }

    /// The same item (a file-ID bookmark follows renames and moves on one volume) — `.gone` when it was deleted or trashed.
    public static func locate(_ url: URL, bookmark: Data?) -> Result {
        let path = PathUtil.normalize(url.path)
        if let bookmark {
            var stale = false
            if let resolved = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale) {
                let resolvedPath = PathUtil.normalize(resolved.path)
                if PinnedFolders.isInTrash(resolvedPath) { return .gone }
                // `/var/x` and `/private/var/x` are one place: keep the spelling we had
                if resolved.realPath == URL(fileURLWithPath: path).realPath { return FileManager.default.fileExists(atPath: path) ? .found(url) : .gone }
                return FileManager.default.fileExists(atPath: resolvedPath) ? .found(PathUtil.url(resolvedPath)) : .gone
            }
        }
        var info = stat()
        return lstat(path, &info) == 0 && !PinnedFolders.isInTrash(path) ? .found(url) : .gone
    }

    /// A bookmark of the item (nil when it cannot be made).
    public static func bookmark(for url: URL) -> Data? {
        try? URL(fileURLWithPath: url.path).bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }
}
