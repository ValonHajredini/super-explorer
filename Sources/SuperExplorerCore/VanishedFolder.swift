import Foundation

/// A folder a pane shows was deleted, or renamed / moved, by something other than Super Explorer (R1; Hap's `features/vanished`).
/// The pane steps to where the folder went — a rename: the same place, a new name — or else to the nearest folder above it that still
/// exists. These are the rules; the app side (`Features/Vanished`) watches the panes, waits, asks the disk and moves them.
///
/// Super Explorer's OWN moves, renames and trashes are not this feature's business: the file journal tells the panes first (U1's
/// follow-moves), and after the settle a pane that is no longer on the dead path is left alone.
public enum VanishedFolder {
    /// How long a vanished folder is left alone before its panes move: the app's own moves and trashes tell their panes first and
    /// must win.
    public static let settleMilliseconds = 600
    /// A folder that came back is re-read at most this often (it may list as gone again and again).
    public static let reviveAgainMilliseconds = 10_000
    /// The most children of the surviving folder looked at when a renamed folder is searched for.
    public static let maxScanned = 50_000

    /// Where the panes on a dead folder go.
    public struct Resolution: Equatable, Sendable {
        /// The nearest folder above the dead one that still exists.
        public var ancestor: URL
        /// Where the folder itself went, when it was renamed in place (same inode, in `ancestor`); `nil` = deleted or moved elsewhere.
        public var moved: URL?

        public init(ancestor: URL, moved: URL? = nil) {
            self.ancestor = ancestor
            self.moved = moved
        }

        /// The folder the pane goes to.
        public var target: URL { moved ?? ancestor }
    }

    /// What the notice says: where a renamed folder went, or that it is gone (the pane stepped up).
    public static func message(for path: URL, moved: URL?) -> String {
        let name = path.lastPathComponent
        guard let moved else { return String(localized: "“\(name)” was moved or deleted") }
        return String(localized: "Followed “\(name)” to “\(moved.lastPathComponent)”")
    }

    /// The folder that actually went: the first one below `ancestor` on the way to `path`. A pane that sits deep inside a deleted tree
    /// says the tree's name ("“api-server” was moved or deleted"), not its own. A path that is not below `ancestor` (the pane went home
    /// because its whole disk is gone) is its own.
    public static func goneFolder(_ path: URL, above ancestor: URL) -> URL {
        let path = path.fileNormalized
        let ancestor = ancestor.fileNormalized
        guard PathUtil.isInside(path, of: ancestor), let next = path.pathComponents.dropFirst(ancestor.pathComponents.count).first else { return path }
        return ancestor.appendingPathComponent(next, isDirectory: false).fileNormalized
    }

    /// Who the folder at `path` is, and each folder above it, by path: any of them may be the one that gets another name (X28 — with only its own, a
    /// pane in `app/src` was thrown out to the folder above `app`, and its history with it). The way up ends below the root of a disk: every
    /// disk's root has the same inode, and the next disk may get the device number of the one before. Blocking file system work: off the main thread.
    public static func identities(
        of path: URL, identity: (String) -> FileIdentity? = { FileIdentity.of(at: URL(fileURLWithPath: $0, isDirectory: true)) }
    ) -> [String: FileIdentity] {
        var known: [(path: String, identity: FileIdentity)] = []
        for folder in PathRebase.upwards(from: path.fileNormalized.path) {
            guard let next = identity(String(folder)) else { break }
            if let below = known.last, below.identity.device != next.device {
                if known.count > 1 { known.removeLast() }  // (the pane's own folder may be a disk)
                break
            }
            known.append((String(folder), next))
        }
        return Dictionary(uniqueKeysWithValues: known.map { ($0.path, $0.identity) })
    }

    /// Where did the folder that disappeared from `path` go? `identity` = who it was while it was there (`FileIdentity.of(at:)`);
    /// without it a rename cannot be told from a delete. Blocking file system work: off the main thread.
    ///
    /// `home` / `mountRoots` as in `SessionSanitizer.reopenFolder`: when the only thing left above the folder is where disks are
    /// mounted (or `/`), the whole disk is gone and that says nothing about where the user was — the pane goes home.
    public static func resolve(
        _ path: URL, identity: FileIdentity?, home: URL? = nil, mountRoots: [URL] = SessionSanitizer.mountRoots,
        isFolder: (URL) -> Bool = isFolderOnDisk
    ) -> Resolution {
        let dead = path.fileNormalized
        let ancestor = SessionSanitizer.nearestExistingFolder(dead.parentFolder, isFolder: isFolder)
        if let identity, let moved = renamedFolder(identity, in: ancestor) { return Resolution(ancestor: ancestor, moved: moved) }
        let lostItsDisk = ancestor.isFilesystemRoot || mountRoots.contains { $0.fileNormalized == ancestor }
        if lostItsDisk, let home = home?.fileNormalized, isFolder(home) { return Resolution(ancestor: home) }
        return Resolution(ancestor: ancestor)
    }

    /// The sub-folder of `ancestor` whose identity is `identity` (a rename keeps the inode; a delete, or a move to another folder,
    /// leaves no such child). Real folders only: a link that points at it is not it.
    public static func renamedFolder(_ identity: FileIdentity, in ancestor: URL) -> URL? {
        guard let dir = opendir(ancestor.path) else { return nil }
        defer { closedir(dir) }
        let prefix = ancestor.isFilesystemRoot ? "" : ancestor.path
        var scanned = 0
        while let entry = readdir(dir) {
            // only folders can be the one (the type comes free with the entry; DT_UNKNOWN = the file system does not say: ask)
            let type = entry.pointee.d_type
            guard type == UInt8(DT_DIR) || type == UInt8(DT_UNKNOWN) else { continue }
            scanned += 1
            if scanned > maxScanned { return nil }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            let child = URL(fileURLWithPath: prefix + "/" + name, isDirectory: false)
            var info = stat()
            guard lstat(child.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { continue }
            if FileIdentity(device: info.st_dev, inode: UInt64(info.st_ino)) == identity { return child }
        }
        return nil
    }

    public static func isFolderOnDisk(_ url: URL) -> Bool {
        var info = stat()
        return stat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }
}
