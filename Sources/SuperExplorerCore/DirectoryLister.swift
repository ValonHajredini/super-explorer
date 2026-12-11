import Foundation
import UniformTypeIdentifiers

/// Lists a folder into `FileEntry` values. Runs off the main thread (`@concurrent`); prefetches every key a row needs
/// so building an entry never touches the disk again. Lists EVERYTHING (hidden entries carry `isHidden`) — the cache is
/// shared by panes with different "show hidden" flags, so hiding is a display filter, not a listing option.
public enum DirectoryLister {
    public static let resourceKeys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey, .contentModificationDateKey,
        .creationDateKey, .contentAccessDateKey, .addedToDirectoryDateKey, .fileSizeKey, .localizedTypeDescriptionKey,
        .contentTypeKey, .nameKey, .isAliasFileKey,
    ]

    /// List `url` (not recursive). Throws the underlying Cocoa error (permission, vanished…).
    @concurrent
    public static func list(_ url: URL) async throws -> [FileEntry] {
        try listSync(url)
    }

    /// A listing together with the folder's modification time read just BEFORE the folder was read: anything that changes the
    /// folder afterwards has a later stamp, so `DirectoryVerify.shouldRelist` can tell "the listing is stale" from a stat alone.
    public struct Stamped: Sendable {
        public var entries: [FileEntry]
        public var stamp: Date?
    }

    @concurrent
    public static func listStamped(_ url: URL) async throws -> Stamped {
        let stamp = modificationStamp(of: url)
        return Stamped(entries: try listSync(url), stamp: stamp)
    }

    /// The folder's own modification time (a create / rename / delete inside it moves it); `nil` when it cannot be read.
    /// `stat(2)`, never `URL.resourceValues`: a URL object caches the values it has read, so asking the same URL twice would
    /// answer with the first (stale) time and the check would never notice anything.
    public static func modificationStamp(of url: URL) -> Date? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        let t = info.st_mtimespec
        return Date(timeIntervalSince1970: TimeInterval(t.tv_sec) + TimeInterval(t.tv_nsec) / 1_000_000_000)
    }

    @concurrent
    public static func stampOf(_ url: URL) async -> Date? { modificationStamp(of: url) }

    /// Lists with `getattrlistbulk` (see `BulkListing`) and, when that cannot (a volume that does not support it, a folder that
    /// cannot be opened — then `FileManager` says why), with `FileManager`.
    public static func listSync(_ url: URL) throws -> [FileEntry] {
        if let raws = BulkListing.read(url.fileNormalized.path) { return entries(from: raws, in: url.fileNormalized) }
        return try listWithFileManager(url)
    }

    /// The slower, per-URL route: what `listSync` did before the bulk reader, and what it still falls back to. (The bulk
    /// reader `open`s the folder, which follows a folder that IS a link by itself.)
    static func listWithFileManager(_ url: URL) throws -> [FileEntry] {
        let folder = url.fileNormalized
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: resourceKeys, options: [])
        } catch {
            // Foundation follows a link on the way to a folder, but not a folder that IS a link ("Not a directory"): list what
            // it points to. The entries are named under the folder that was asked for, like any other (below).
            let real = url.realPath
            guard real != folder.path else { throw error }
            urls = try FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: real, isDirectory: true), includingPropertiesForKeys: resourceKeys, options: [])
        }
        return urls.compactMap { entry(for: $0, listedIn: folder) }
    }

    /// Turn what the kernel said into entries. Every field `entry(for:listedIn:)` sets must be set here too (BulkListingTests compare
    /// the two routes field for field — add a new field there as well). Per entry this does no system call except for the rare ones: a symbolic link (is
    /// its target a folder?), a folder whose name looks like a package, and — once per extension — the Kind words.
    static func entries(from raws: [BulkListing.Raw], in directory: URL) -> [FileEntry] {
        var kinds = KindResolver.Session()
        // the folder path is normalised and a child name has no slash, so "<folder>/<name>" is already in normal form
        let prefix = directory.path == "/" ? "" : directory.path
        // LaunchServices decides "is this folder a package?" by the extension (or by the bundle bit, which the kernel already told us):
        // one question per extension, and a budget so that 100,000 folders named `log.<number>` are not 100,000 questions
        var packageQuestions = 200
        var packageByExtension: [String: Bool] = [:]
        var out: [FileEntry] = []
        out.reserveCapacity(raws.count)
        for raw in raws {
            let name = raw.name
            let path = prefix + "/" + name
            let url = URL(fileURLWithPath: path, isDirectory: false)
            let isSymlink = raw.objectType == BulkListing.symlink
            var isDir = raw.objectType == BulkListing.directory
            if isSymlink {
                // a link to a folder is entered like a folder (Finder's alias behaviour)
                var info = stat()
                isDir = stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
            }
            var isPackage = false
            if isDir {
                isPackage = Packages.isPackageName(name) || (!isSymlink && raw.finderFlags & BulkListing.bundleFinderFlag != 0)
                if !isPackage, !isSymlink, name.utf8.contains(0x2E) {
                    // a folder LaunchServices calls a package although we do not list its extension
                    let ext = Kinds.ext(of: name)
                    if let known = packageByExtension[ext] {
                        isPackage = known
                    } else if packageQuestions > 0 {
                        packageQuestions -= 1
                        isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false
                        packageByExtension[ext] = isPackage
                    }
                }
            }
            let isFolder = isDir && !isPackage
            // a Finder alias file: the `kIsAlias` Finder flag the kernel already handed over (a symbolic link is `isSymlink`) — C1
            let isAlias = !isSymlink && raw.finderFlags & BulkListing.aliasFinderFlag != 0
            let kind: String
            var contentType: String?
            if isSymlink || isAlias {
                // C1's rule, as in `entry(for:listedIn:)`: a link or a Finder alias says "Alias" — also one to a folder or an app, and
                // whatever extension its name ends in
                let asked = KindResolver.ask(url)
                kind = asked?.kind ?? "Alias"
                contentType = asked?.contentType
            } else if isPackage {
                kind = Packages.kind(forName: name) ?? "Package"
                contentType = nil
            } else if isFolder {
                kind = "Folder"
                contentType = "public.folder"
            } else {
                let resolved = kinds.resolve(name: name, directory: directory)
                kind = resolved.kind
                contentType = resolved.contentType
            }
            out.append(
                FileEntry(
                    url: url, name: name, isDirectory: isFolder, isPackage: isPackage, isSymlink: isSymlink,
                    isHidden: raw.flags & BulkListing.hiddenFlag != 0 || name.hasPrefix("."),
                    size: (isFolder || isPackage) ? nil : raw.size, modified: raw.modified, created: raw.created,
                    lastOpened: raw.accessed, dateAdded: raw.added, kind: kind, contentTypeIdentifier: contentType, isAlias: isAlias))
        }
        return out
    }

    /// Build the entry for one URL (`nil` when it cannot even be read — it vanished between listing and reading).
    ///
    /// `folder` is the folder that was ASKED for. Foundation answers with resolved paths when the folder was reached through
    /// a symlink (`/tmp/x` lists as `/private/tmp/x/…`, `~/Projects` → `/Volumes/Work/Projects/…`), and then nothing agrees any
    /// more: the pane is at one path, its rows, its selection and its `entry:` identifiers at another. So an entry's URL is
    /// always `<the folder as asked>/<name>` — `entry.url.parentFolder` IS the pane's path.
    public static func entry(for url: URL, listedIn folder: URL? = nil) -> FileEntry? {
        guard let v = try? url.resourceValues(forKeys: Set(resourceKeys)) else { return nil }
        let name = v.name ?? url.lastPathComponent
        let entryURL = folder.map { $0.appendingPathComponent(url.lastPathComponent, isDirectory: false).fileNormalized } ?? url.fileNormalized
        let isSymlink = v.isSymbolicLink ?? false
        // `isAliasFile` is true for symbolic links too on this macOS: a Finder alias is the one that is not a symlink
        let isAlias = !isSymlink && (v.isAliasFile ?? false)
        var isDir = v.isDirectory ?? false
        if isSymlink && !isDir {
            // a link to a folder is entered like a folder (Finder's alias behaviour)
            isDir = (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
        }
        // Packages are files: told by the OS flag first, the extension list second (a bare `Foo.app` folder is no
        // bundle to LaunchServices but is one to the user).
        let isPackage = isDir && ((v.isPackage ?? false) || Packages.isPackageName(name))
        let isFolder = isDir && !isPackage
        let hidden = (v.isHidden ?? false) || name.hasPrefix(".")
        let size: Int64? = (isFolder || isPackage) ? nil : v.fileSize.map(Int64.init)
        let kind: String
        if isSymlink || isAlias {
            // Finder says "Alias" for both — also for a link to a folder or to an app
            kind = v.localizedTypeDescription.flatMap { $0.isEmpty ? nil : $0 } ?? "Alias"
        } else if isPackage {
            kind = Packages.kind(forName: name) ?? "Package"
        } else if isFolder {
            kind = "Folder"
        } else if let system = v.localizedTypeDescription, !system.isEmpty {
            kind = system
        } else {
            kind = Kinds.kind(forName: name, isDirectory: false)
        }
        return FileEntry(
            url: entryURL, name: name, isDirectory: isFolder, isPackage: isPackage, isSymlink: isSymlink,
            isHidden: hidden, size: size, modified: v.contentModificationDate, created: v.creationDate,
            lastOpened: v.contentAccessDate, dateAdded: v.addedToDirectoryDate, kind: kind,
            contentTypeIdentifier: v.contentType?.identifier, isAlias: isAlias)
    }
}

/// A brand-new FSEvents stream is blind until it is live, so a change made while it started produces no event. The listing
/// therefore checks the folder's modification time once, shortly after its watch began, and lists again if it moved
/// (Hap's `lib/directoryVerify.ts`).
public enum DirectoryVerify {
    /// How long after the first finished listing the stamp is checked.
    public static let delayMilliseconds = 500

    /// `listed` = the stamp taken just before the listing read the folder, `current` = the stamp now.
    public static func shouldRelist(listed: Date?, current: Date?) -> Bool {
        guard let current else { return false }  // the folder cannot be read now: nothing to compare (a failed listing shows its own error)
        guard let listed else { return true }  // it could not be stamped then and can now: list again
        return current != listed
    }
}
