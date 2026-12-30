import CoreServices
import Foundation
import SuperExplorerCore

/// Reads the Favorites of Finder's sidebar. Blocking (it looks at every folder), so never on the main thread. `nil` = the list cannot be read.
nonisolated protocol FinderFavoritesReading: Sendable {
    func read() -> [FinderFavorite]?
}

extension FinderFavoritesReading {
    /// `read`, off the main thread.
    @concurrent nonisolated func favorites() async -> [FinderFavorite]? { read() }
}

/// The real list, through Launch Services' shared file lists. They are deprecated, but nothing replaces them: the file behind the list
/// (`~/Library/Application Support/com.apple.sharedfilelist`) is closed to apps without Full Disk Access, while this call is answered by
/// the system's own service — measured on macOS 27.2: 10 items in 10 ms, no question to the user.
nonisolated struct SystemFinderFavorites: FinderFavoritesReading {
    func read() -> [FinderFavorite]? {
        // the value of `kLSSharedFileListFavoriteItems` (a global C variable, which Swift 6 will not let another thread read)
        let favorites = "com.apple.LSSharedFileList.FavoriteItems" as CFString
        guard let list = LSSharedFileListCreate(nil, favorites, nil)?.takeRetainedValue() else { return nil }
        var seed: UInt32 = 0
        guard let items = LSSharedFileListCopySnapshot(list, &seed)?.takeRetainedValue() as? [LSSharedFileListItem] else { return nil }
        // never a password question and never a disk mounted for this: what is not there now is left out
        let flags = LSSharedFileListResolutionFlags(kLSSharedFileListNoUserInteraction | kLSSharedFileListDoNotMountVolumes)
        return items.compactMap { item in
            guard let url = LSSharedFileListItemCopyResolvedURL(item, flags, nil)?.takeRetainedValue() as URL?, url.isFileURL,
                FavoriteBookmarks.isFolder(url.path)
            else { return nil }
            return FinderFavorite(name: LSSharedFileListItemCopyDisplayName(item).takeRetainedValue() as String, path: url.path)
        }
    }
}

/// Under `SE_E2E=1`: `<SE_USER_DATA>/e2e-finder-favorites.json` (`[{"name": "Work", "path": "/…"}]`) stands in for Finder's list, so a test never
/// shows the developer's folders. No file = the list cannot be read, and the app asks nothing.
nonisolated struct FakeFinderFavorites: FinderFavoritesReading {
    let file: URL

    init(userData: URL) { file = userData.appendingPathComponent("e2e-finder-favorites.json") }

    func read() -> [FinderFavorite]? {
        guard let data = try? Data(contentsOf: file), let items = try? JSONDecoder().decode([FinderFavorite].self, from: data) else { return nil }
        return items.filter { FavoriteBookmarks.isFolder($0.path) }
    }
}
