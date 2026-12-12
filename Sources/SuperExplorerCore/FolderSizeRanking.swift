import Foundation

extension FileEntry {
    /// A folder or package whose size FS1 measures. Not a symbolic link to one: the link weighs nothing like its target (Finder and
    /// Get Info show the link itself), and measuring through it would count the target twice.
    public var hasMeasurableSize: Bool { isDirectoryOnDisk && !isSymlink }

    /// The same entry with another size. (A `FileEntry` is immutable; the sort below needs folders that carry a number.)
    func withSize(_ size: Int64?) -> FileEntry {
        FileEntry(
            url: url, name: name, isDirectory: isDirectory, isPackage: isPackage, isSymlink: isSymlink, isHidden: isHidden, size: size,
            modified: modified, created: created, lastOpened: lastOpened, dateAdded: dateAdded, kind: kind,
            contentTypeIdentifier: contentTypeIdentifier, isAlias: isAlias)
    }
}

/// Sorting a list by Size with View ▸ Show Folder Sizes on: folders take their place by what FS1 measured, not by the nothing a listing
/// knows about them.
///
/// The entries that come back are the ones that went in — a folder keeps the `nil` size the listing gave it, so no other view (the icon
/// grid's info line, the gallery's caption) ever sees a made-up number. Only the sort sees the measured sizes; a folder nobody has
/// measured yet counts as −1, which `FinderOrder` puts after every measured entry in both directions.
public enum FolderSizeRanking {
    /// Every folder FS1 may measure, in the entries' order, with the row of each — without the volumes' roots when `mounts` is given.
    /// (A pass over 100,000 entries: here, in the optimised Core module, not in a loop of the app's.)
    public static func measurableFolders(in entries: [FileEntry], skippingRootsOf mounts: [String]? = nil) -> (urls: [URL], rows: [Int]) {
        var urls: [URL] = []
        var rows: [Int] = []
        for (row, entry) in entries.enumerated() where entry.hasMeasurableSize {
            if let mounts, FolderSizePolicy.isManualOnly(entry.url, mounts: mounts) { continue }
            urls.append(entry.url)
            rows.append(row)
        }
        return (urls, rows)
    }

    /// - Parameter sizes: the bytes of every measured folder (a folder that is missing is "not measured yet").
    public static func sorted(_ entries: [FileEntry], by spec: SortSpec, sizes: [URL: Int64]) -> [FileEntry] {
        var originals: [URL: FileEntry] = [:]
        let measured = entries.map { entry -> FileEntry in
            guard entry.hasMeasurableSize else { return entry }
            originals[entry.url] = entry
            return entry.withSize(sizes[entry.url] ?? -1)
        }
        if originals.isEmpty { return FinderOrder.sorted(entries, by: spec) }
        return FinderOrder.sorted(measured, by: spec).map { entry in entry.hasMeasurableSize ? (originals[entry.url] ?? entry) : entry }
    }
}
