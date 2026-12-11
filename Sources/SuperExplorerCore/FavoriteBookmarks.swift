import Foundation

/// Finds pinned folders again with file-ID bookmarks, so a folder that was renamed or moved (by Super Explorer, the
/// Finder or a shell) is still the same favourite. File system work: call it off the main thread.
public enum FavoriteBookmarks {
    /// A bookmark for the folder at `path` (nil when it cannot be made: gone, unreadable). The app is not sandboxed,
    /// so a plain bookmark is enough — no security scope.
    public static func makeBookmark(forPath path: String) -> Data? {
        try? URL(fileURLWithPath: path, isDirectory: true).bookmarkData(
            options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// Where is the pinned folder now? The bookmark answers first (it follows moves and renames); a folder that is
    /// still at its path counts as found; a folder that went to the Trash — which a bookmark follows into the Trash —
    /// or whose volume is not mounted is `.missing`. Never mounts a volume, never shows UI.
    public static func resolve(_ pin: PinnedFolder) -> PinResolution {
        if let data = pin.bookmark {
            var stale = false
            if let url = try? URL(
                resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale)
            {
                let path = PathUtil.normalize(url.path)
                if isFolder(path), !PinnedFolders.isInTrash(path) {
                    // `/var/x` and `/private/var/x` are one place: keep the string we already had
                    let samePlace = PathUtil.url(path).realPath == PathUtil.url(pin.path).realPath
                    let kept = samePlace ? PathUtil.normalize(pin.path) : path
                    return .found(path: kept, bookmark: stale ? makeBookmark(forPath: kept) : nil)
                }
            }
        }
        let path = PathUtil.normalize(pin.path)
        if isFolder(path), !PinnedFolders.isInTrash(path) {
            // no bookmark yet (a default, a freshly pinned folder) or the old one no longer resolves: make a new one
            return .found(path: path, bookmark: makeBookmark(forPath: path))
        }
        return .missing
    }

    /// Resolve every pin, keyed by the pin's own key (what `PinnedFolders.applying` wants).
    public static func resolveAll(_ pins: [PinnedFolder]) -> [String: PinResolution] {
        var out: [String: PinResolution] = [:]
        for pin in pins { out[pin.key] = resolve(pin) }
        return out
    }

    public static func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
