import Foundation

/// The "12 items" Finder shows under a folder in the icon view: the entries the folder holds that a listing shows
/// (hidden files — dot-files and flagged ones — never count). Foundation-only; the view asks off the main thread.
public enum FolderItemCounter {
    /// The count, or `nil` when the folder cannot be read (no permission, vanished): the tile then says nothing — never "0 items".
    public static func count(in folder: URL) -> Int? {
        guard
            let names = try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return nil }
        return names.count
    }

    @concurrent
    public static func countAsync(in folder: URL) async -> Int? { count(in: folder) }
}

/// Reads an FSEvents batch for the folder an icon view shows and says which child folders' CONTENTS changed (so their
/// "N items" is stale). FSEvents is recursive and reports real paths.
public enum ChildFolderChanges {
    /// - Parameters:
    ///   - folder: the watched folder's real path.
    ///   - paths: the paths of one event batch (real paths).
    ///   - mustScanEverything: the batch lost detail (`MustScanSubDirs`, a changed root): every child may be stale.
    /// - Returns: the names of the children of `folder` in which something directly inside changed (`folder/X/f`) — and of
    ///   a child that itself appeared, changed or went (`folder/X`) — or `nil` when everything must be rechecked.
    public static func staleChildren(folder: String, paths: [String], mustScanEverything: Bool) -> Set<String>? {
        if mustScanEverything { return nil }
        let prefix = folder.hasSuffix("/") ? folder : folder + "/"
        var names: Set<String> = []
        for path in paths where path.hasPrefix(prefix) {
            let rest = path.dropFirst(prefix.count)
            let parts = rest.split(separator: "/", omittingEmptySubsequences: true)
            // `X` (the child itself) or `X/f` (something directly inside it); anything deeper changes a deeper folder
            if parts.count == 1 || parts.count == 2 { names.insert(String(parts[0])) }
        }
        return names
    }
}
