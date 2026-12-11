import Foundation

/// Aliases and symbolic links — to the user both are an "Alias": a small arrow on the icon, Kind "Alias", and opening one opens what
/// it points at. A Finder alias is a file carrying a bookmark; a symbolic link is a path the file system follows. Everything here
/// blocks on the disk (a link into a slow or offline volume can take a while): call it off the main thread (`resolveAsync`).
public enum FileLinks {
    /// What a link points at.
    public enum Resolution: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case folder, package, file }
        /// The original exists: its URL (symlinks resolved, so it is the path the file system reports) and what it is.
        case target(URL, Kind)
        /// The link points at nothing (the original was moved, deleted, or its volume is not there).
        case broken
        /// Not a link at all.
        case notALink
    }

    /// Is `path` an alias or a symbolic link (what `lstat` / the Finder flag say — the original is not looked at)?
    public static func isLink(atPath path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        if (info.st_mode & S_IFMT) == S_IFLNK { return true }
        return (info.st_mode & S_IFMT) == S_IFREG && hasAliasFlag(atPath: path)
    }

    /// The Finder "alias" flag (`kIsAlias`, 0x8000, in the flags of `com.apple.FinderInfo`): what makes a plain file an alias file.
    /// One small `getxattr`; a file with no extended attributes answers at once.
    public static func hasAliasFlag(atPath path: String) -> Bool {
        var info = [UInt8](repeating: 0, count: 32)
        let n = getxattr(path, "com.apple.FinderInfo", &info, 32, 0, XATTR_NOFOLLOW)
        guard n >= 10 else { return false }
        // FinderInfo: fileType(4) creator(4) finderFlags(2, big endian)
        let flags = (UInt16(info[8]) << 8) | UInt16(info[9])
        return flags & 0x8000 != 0
    }

    /// Where the link at `url` leads. Follows a chain of links (an alias to a symlink to an alias…) up to 16 steps.
    public static func resolve(_ url: URL) -> Resolution {
        guard isLink(atPath: url.path) else { return .notALink }
        var current = url
        for _ in 0..<16 {
            guard let next = step(from: current) else { return .broken }
            if let kind = describe(next) {
                // an original that is itself a link is followed on
                if kind == .file, isLink(atPath: next.path) {
                    current = next
                    continue
                }
                return .target(next, kind)
            }
            return .broken
        }
        return .broken
    }

    /// The same, off the main thread.
    @concurrent
    public static func resolveAsync(_ url: URL) async -> Resolution { resolve(url) }

    /// One hop: the symlink's destination, or the alias's original. `nil` when it cannot be found.
    private static func step(from link: URL) -> URL? {
        var info = stat()
        guard lstat(link.path, &info) == 0 else { return nil }
        if (info.st_mode & S_IFMT) == S_IFLNK {
            // `realpath` follows the whole chain of symlinks and fails when the end is missing
            guard let resolved = realpath(link.path, nil) else { return nil }
            defer { free(resolved) }
            return URL(fileURLWithPath: String(cString: resolved), isDirectory: false)
        }
        // never a login prompt or a volume mount just because a folder was double-clicked
        guard let original = try? URL(resolvingAliasFileAt: link, options: [.withoutUI, .withoutMounting]) else { return nil }
        guard FileManager.default.fileExists(atPath: original.path) else { return nil }
        var resolvedInfo = stat()
        guard stat(original.path, &resolvedInfo) == 0 else { return nil }
        guard let real = realpath(original.path, nil) else { return original }
        defer { free(real) }
        return URL(fileURLWithPath: String(cString: real), isDirectory: false)
    }

    /// What kind of thing is at `url` (following links), `nil` when there is nothing.
    private static func describe(_ url: URL) -> Resolution.Kind? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        if (info.st_mode & S_IFMT) == S_IFDIR {
            return Packages.isPackageName(url.lastPathComponent) ? .package : .folder
        }
        return .file
    }
}

/// What "Open" does for a selection once links are resolved: the one rule the double-click, ⌘O, ⌘↓ and the menu share.
public enum OpenStep: Equatable, Sendable {
    /// Go into this folder in the pane.
    case enter(URL)
    /// Hand this file or package to the system (its default app).
    case open(URL)
    /// A link whose original is gone: say so.
    case broken(name: String, url: URL)
}

public enum OpenPlan {
    /// `entries` are what is selected. A link opens what it points at. Exactly one folder is entered; otherwise every file and
    /// package is opened and folders are left out (several folders open in tabs once there are tabs).
    public static func steps(for entries: [FileEntry], resolve: (FileEntry) -> FileLinks.Resolution) -> [OpenStep] {
        enum Item {
            case folder(URL)
            case file(URL)
            case broken(String, URL)
        }
        let items: [Item] = entries.map { entry in
            if entry.isLink {
                switch resolve(entry) {
                case .target(let url, .folder): return .folder(url)
                case .target(let url, _): return .file(url)
                case .broken: return .broken(entry.name, entry.url)
                case .notALink: break  // a stale flag: treat it as the plain entry it is
                }
            }
            return entry.isDirectory ? .folder(entry.url) : .file(entry.url)
        }
        if items.count == 1, case .folder(let url) = items[0] { return [.enter(url)] }
        return items.compactMap { item in
            switch item {
            case .file(let url): return .open(url)
            case .broken(let name, let url): return .broken(name: name, url: url)
            case .folder: return nil
            }
        }
    }
}
