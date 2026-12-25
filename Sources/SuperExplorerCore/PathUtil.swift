import Foundation

extension URL {
    /// A file URL in canonical form: `.` / `..` resolved, no trailing slash, NOT symlink-resolved (the user's `/tmp`
    /// stays `/tmp`; compare on-disk identity with `realPath`). Every path stored in a model goes through this.
    public var fileNormalized: URL {
        // `isDirectory:` is given explicitly so no stat happens and `file:///x/` never differs from `file:///x`.
        URL(fileURLWithPath: PathUtil.normalize(path), isDirectory: false)
    }

    /// The path with symlinks resolved (`/tmp/x` → `/private/tmp/x`): what FSEvents reports. POSIX `realpath`, because
    /// `resolvingSymlinksInPath()` strips a leading `/private` again (`/private/tmp/x` → `/tmp/x`) and would never equal
    /// the paths the file system reports.
    public var realPath: String {
        guard let resolved = realpath(path, nil) else { return PathUtil.normalize(path) }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// `/` — there is no folder above it.
    public var isFilesystemRoot: Bool { PathUtil.normalize(path) == "/" }

    /// The folder this one sits in (`/` stays `/`).
    public var parentFolder: URL {
        URL(fileURLWithPath: PathUtil.folder(of: PathUtil.normalize(path)), isDirectory: false)
    }
}

public enum PathUtil {
    /// Resolves `.`, `..` and repeated slashes WITHOUT touching the file system. Deliberately not
    /// `standardizedFileURL` / `NSString.standardizingPath`: those strip a leading `/private` when the shorter path exists
    /// (`/private/tmp/x` → `/tmp/x`), so a path would no longer equal what FSEvents, the user or a test said.
    public static func normalize(_ path: String) -> String {
        var path = path
        if path.withUTF8(isNormal) { return path }
        var parts: [Substring] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(part)
        }
        return "/" + parts.joined(separator: "/")
    }

    /// Absolute, and no part of it is empty, `.` or `..`. Nearly every path the app asks about is so already, and it asks tens of thousands of
    /// times when many files move: taking the path apart letter by letter cost thirty times this look (X28).
    private static func isNormal(_ path: UnsafeBufferPointer<UInt8>) -> Bool {
        let slash = UInt8(ascii: "/"), dot = UInt8(ascii: ".")
        guard path.first == slash else { return false }
        if path.count == 1 { return true }
        var start = 1
        for end in 1...path.count where end == path.count || path[end] == slash {
            let length = end - start
            if length == 0 || length <= 2 && path[start] == dot && path[end - 1] == dot { return false }
            start = end + 1
        }
        return true
    }

    /// The folder a normalised path lies in (`/` lies in `/`).
    public static func folder(of path: String) -> String {
        guard let slash = path.utf8.lastIndex(of: UInt8(ascii: "/")), slash != path.startIndex else { return "/" }
        return String(path[..<slash])
    }

    /// A file URL from a path string, normalised.
    public static func url(_ path: String) -> URL {
        URL(fileURLWithPath: path, isDirectory: false).fileNormalized
    }

    /// Is `child` strictly inside `ancestor`? (by path components, never by prefix of a name)
    public static func isInside(_ child: URL, of ancestor: URL) -> Bool {
        let c = child.fileNormalized.pathComponents
        let a = ancestor.fileNormalized.pathComponents
        return c.count > a.count && Array(c.prefix(a.count)) == a
    }

    /// The name a folder is shown under: `/` is "Macintosh HD"-like (the caller passes the volume name), else the last component.
    public static func folderTitle(_ url: URL, rootName: String = "Macintosh HD") -> String {
        url.isFilesystemRoot ? rootName : url.lastPathComponent
    }
}
