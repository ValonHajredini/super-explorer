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
        case .copy, .duplicate, .newFolder, .newFile, .extract, .compress, .trim, .saveAs, .receive:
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

/// The mounted volume an item is on: THIS mount, not one that looks like it. `device` (`st_dev`) tells the volumes mounted right
/// now apart — two copies of one disk image included, which share a UUID — and `uuid` tells a volume from the next one that is given
/// its device number after it was ejected (a volume without a UUID — a FAT card without a serial number, `devfs` — has `nil`).
public struct GetInfoVolume: Sendable, Equatable {
    public var device: Int32
    public var uuid: String?

    public init(device: Int32, uuid: String?) {
        self.device = device
        self.uuid = uuid
    }

    /// The volume `url` is on (a link is on the volume that holds the link, not on the one it points into); `nil` when nothing is there.
    /// Blocking; off the main thread.
    public static func of(_ url: URL) -> GetInfoVolume? {
        let path = PathUtil.normalize(url.path)
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        // a URL of our own: resource values are cached on the URL they were asked of
        let uuid = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        return GetInfoVolume(device: info.st_dev, uuid: uuid)
    }
}

/// Finds an item again when it has been moved behind our back (Finder, a shell): by its file identity, as Favorites do with
/// bookmarks. Blocking; off the main thread.
public enum GetInfoLocator {
    public enum Result: Sendable, Equatable {
        /// Still at its path, or found elsewhere.
        case found(URL)
        /// Not there any more — or in a Trash, or only on another volume.
        case gone
    }

    /// The same item (a file-ID bookmark follows renames and moves on one volume) — `.gone` when it was deleted or trashed.
    ///
    /// `volume` is the one the item was on when the window opened, and the answer never leaves it. **A bookmark does**: with its
    /// volume ejected it resolves to the same place on a volume that looks like it (measured on macOS 27 with two disk images made
    /// the same way — same volume name, same file IDs, different UUIDs: the bookmark of `A/report.txt` answers `B/report.txt`,
    /// "stale"), and a path answers whatever is mounted there now. An item is never on two volumes — a move across disks is a copy —
    /// so anything found on another volume is somebody else's file, and ours is gone.
    public static func locate(_ url: URL, bookmark: Data?, volume: GetInfoVolume? = nil) -> Result {
        let answer = whereItIs(url, bookmark: bookmark)
        if case .found(let found) = answer, let volume, GetInfoVolume.of(found) != volume { return .gone }
        return answer
    }

    private static func whereItIs(_ url: URL, bookmark: Data?) -> Result {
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
