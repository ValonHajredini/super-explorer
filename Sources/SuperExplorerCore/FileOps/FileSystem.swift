import Foundation

/// The few system calls the file operations are built from. What they have in common: **a name is never overwritten**, and
/// there is no gap between "is this name free?" and "take it" — the system says no (`EEXIST`) atomically, and the caller tries the
/// next name. (Hap reserved names with an empty placeholder; macOS has `renamex_np(RENAME_EXCL)`, which does it in one call.)
enum FileSystem {
    /// `renamex_np` flag: fail with `EEXIST` instead of replacing the destination (`RENAME_EXCL` in `<stdio.h>`).
    private static let renameExclusive: UInt32 = 0x0000_0004

    static func posixError(_ code: Int32 = errno) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    // MARK: looking

    /// `lstat` (a symlink is itself, not what it points at); `nil` when nothing is there.
    static func linkInfo(_ url: URL) -> stat? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info : nil
    }

    /// `stat` (a symlink is what it points at); `nil` when nothing is there.
    static func info(_ url: URL) -> stat? {
        var info = stat()
        return stat(url.path, &info) == 0 ? info : nil
    }

    /// Does anything — even a broken symlink — occupy this name?
    static func exists(_ url: URL) -> Bool { linkInfo(url) != nil }

    static func isDirectory(_ info: stat) -> Bool { (info.st_mode & S_IFMT) == S_IFDIR }
    static func isSymlink(_ info: stat) -> Bool { (info.st_mode & S_IFMT) == S_IFLNK }
    static func isRegular(_ info: stat) -> Bool { (info.st_mode & S_IFMT) == S_IFREG }

    static func sameNode(_ a: stat, _ b: stat) -> Bool { a.st_dev == b.st_dev && a.st_ino == b.st_ino }

    /// Is `folder` (a directory) `inside` or the same item as `ancestor`? Compared by inode while walking up, so it holds however
    /// the paths are spelled (another case on a case-insensitive volume, another Unicode form, `/var` for `/private/var`).
    static func isSameOrInside(_ folder: URL, of ancestor: stat) -> Bool {
        var current = URL(fileURLWithPath: folder.realPath)
        while true {
            if let found = info(current), sameNode(found, ancestor) { return true }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path || current.path == "/" { return false }
            current = parent
        }
    }

    // MARK: creating without replacing

    static func makeDirectoryExclusively(_ url: URL) throws {
        if mkdir(url.path, 0o777) != 0 { throw posixError() }
    }

    static func makeFileExclusively(_ url: URL) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o666)
        if fd < 0 { throw posixError() }
        close(fd)
    }

    /// Move `source` to the name `destination` — a rename, so it must be on the same volume (`EXDEV` otherwise) — and fail with
    /// `EEXIST` when ANYTHING has that name (a file, a folder, a broken link, the same name in another case). On a volume that
    /// cannot do an exclusive rename (some network and FAT volumes) the name is reserved with an empty placeholder first and the
    /// source is renamed onto that, so the guarantee holds there too.
    static func moveWithoutReplacing(_ source: URL, to destination: URL) throws {
        if renamex_np(source.path, destination.path, renameExclusive) == 0 { return }
        let code = errno
        guard code == ENOTSUP || code == ENOSYS || code == EINVAL else { throw posixError(code) }
        guard let sourceInfo = linkInfo(source) else { throw posixError(ENOENT) }
        let isDir = isDirectory(sourceInfo)
        if isDir { try makeDirectoryExclusively(destination) } else { try makeFileExclusively(destination) }
        if rename(source.path, destination.path) != 0 {
            let failure = errno
            if isDir { rmdir(destination.path) } else { unlink(destination.path) }  // our own, still-empty placeholder
            throw posixError(failure)
        }
    }

    // MARK: claiming a name

    /// Try `nameAt(1)`, `nameAt(2)`, … in `folder` until `create` succeeds (it throws `EEXIST` for a taken name); returns the
    /// URL that was created. Any other error ends the search.
    static func claimName(in folder: URL, nameAt: (Int) -> String, create: (URL) throws -> Void) throws -> URL {
        for n in 1...10_000 {
            let candidate = folder.appendingPathComponent(nameAt(n)).fileNormalized
            do {
                try create(candidate)
                return candidate
            } catch let error as POSIXError where error.code == .EEXIST {
                continue
            }
        }
        throw posixError(EEXIST)
    }
}
