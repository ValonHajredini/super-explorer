import Foundation

extension FileEntry {
    /// The same entry with another size. (A `FileEntry` is immutable; the sort below needs folders that carry a number.)
    func withSize(_ size: Int64?) -> FileEntry {
        FileEntry(
            url: url, name: name, isDirectory: isDirectory, isPackage: isPackage, isSymlink: isSymlink, isHidden: isHidden, size: size,
            modified: modified, created: created, lastOpened: lastOpened, dateAdded: dateAdded, kind: kind,
            contentTypeIdentifier: contentTypeIdentifier)
    }
}

/// Sorting a list by Size with View ▸ Show Folder Sizes on: folders take their place by what FS1 measured, not by the nothing a listing
/// knows about them.
///
/// The entries that come back are the ones that went in — a folder keeps the `nil` size the listing gave it, so no other view (the icon
/// grid's info line, the gallery's caption) ever sees a made-up number. Only the sort sees the measured sizes; a folder nobody has
/// measured yet counts as −1, which `FinderOrder` puts after every measured entry in both directions.
public enum FolderSizeRanking {
    /// - Parameter sizes: the bytes of every measured folder (a folder that is missing is "not measured yet").
    public static func sorted(_ entries: [FileEntry], by spec: SortSpec, sizes: [URL: Int64]) -> [FileEntry] {
        var originals: [URL: FileEntry] = [:]
        let measured = entries.map { entry -> FileEntry in
            guard entry.isDirectoryOnDisk else { return entry }
            originals[entry.url] = entry
            return entry.withSize(sizes[entry.url] ?? -1)
        }
        if originals.isEmpty { return FinderOrder.sorted(entries, by: spec) }
        return FinderOrder.sorted(measured, by: spec).map { entry in entry.isDirectoryOnDisk ? (originals[entry.url] ?? entry) : entry }
    }
}
