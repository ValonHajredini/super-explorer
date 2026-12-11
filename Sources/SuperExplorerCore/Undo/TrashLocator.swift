import Foundation

/// Where the Trash is, and how to find a trashed item in it by identity (Hap's `defaultTrashDirs` / `findInTrash`).
public enum TrashLocator {
    /// The Trash folders an item that was on `url`'s volume may be in: `~/.Trash`, and `<volume>/.Trashes/<uid>` for an item on
    /// another volume. `override` (`SE_TRASH_DIR`, set only under e2e) replaces both — a test never looks in the real Trash.
    public static func folders(for url: URL, override: URL?, homeTrash: URL = homeTrashFolder) -> [URL] {
        if let override { return [override] }
        var folders = [homeTrash]
        if let mount = mountPoint(of: url), mount != "/" {
            folders.append(URL(fileURLWithPath: mount).appendingPathComponent(".Trashes/\(getuid())", isDirectory: true))
        }
        return folders
    }

    /// `~/.Trash` of the REAL home (not `SE_HOME`: that is what Favorites mean by home, the Trash is the user's own).
    public static var homeTrashFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
    }

    /// The mount point of the volume `url` (or its nearest existing ancestor) lives on.
    static func mountPoint(of url: URL) -> String? {
        var current = url.deletingLastPathComponent()
        while !FileSystem.exists(current), !current.isFilesystemRoot { current = current.deletingLastPathComponent() }
        var info = statfs()
        guard statfs(current.path, &info) == 0 else { return nil }
        return withUnsafePointer(to: &info.f_mntonname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
    }

    public enum Search: Equatable {
        case found(URL)
        /// A Trash could not be listed (macOS privacy) and the item was not in the others.
        case unreadable
        case notThere
    }

    /// The top-level item of one of `folders` that is `node` (same inode on the same device — a trashed item keeps its inode, it is
    /// only renamed into the Trash).
    public static func find(_ node: FileNode, in folders: [URL]) -> Search {
        var unreadable = false
        for folder in folders {
            switch FileSystem.listNames(folder) {
            case .failure(let failure):
                if failure.code == EPERM || failure.code == EACCES { unreadable = true }  // no Trash there (ENOENT) is just no Trash
            case .success(let names):
                for name in names {
                    let candidate = folder.appendingPathComponent(name)
                    if FileNode.of(candidate) == node { return .found(candidate) }
                }
            }
        }
        return unreadable ? .unreadable : .notThere
    }
}

extension FileSystem {
    /// The names in a folder, or the `errno` that kept us from listing it (`EPERM` / `EACCES` is macOS privacy).
    static func listNames(_ url: URL) -> Result<[String], ErrnoFailure> {
        guard let dir = opendir(url.path) else { return .failure(ErrnoFailure(code: errno)) }
        defer { closedir(dir) }
        var names: [String] = []
        while let entry = readdir(dir) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            if name != "." && name != ".." { names.append(name) }
        }
        return .success(names)
    }
}

/// An `errno` as an `Error`.
struct ErrnoFailure: Error, Equatable { let code: Int32 }
