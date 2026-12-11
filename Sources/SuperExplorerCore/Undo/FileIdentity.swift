import CryptoKit
import Foundation

/// The identity of a file-system item: device + inode. It survives renames and moves on one volume (a trashed item keeps its
/// inode, it is only renamed into the Trash), so an undo can be sure it deals with the SAME item whatever the path says now —
/// and refuses when the item was replaced (Hap's `Node`).
public struct FileNode: Sendable, Equatable, Hashable {
    public var device: Int32
    public var inode: UInt64

    public init(device: Int32, inode: UInt64) {
        self.device = device
        self.inode = inode
    }

    init(_ info: stat) {
        self.init(device: info.st_dev, inode: UInt64(info.st_ino))
    }

    /// The node at `url` (`lstat`: a link is itself, never what it points at); `nil` when nothing is there.
    public static func of(_ url: URL) -> FileNode? {
        FileSystem.linkInfo(url).map(FileNode.init)
    }
}

/// A stamp of what an item holds: for a file its size and modification time, for a folder the names of everything in it (level
/// by level) plus the size and modification time of every file. Two equal stamps mean "nothing was added, removed, renamed or
/// edited in between" (Hap's `stampOf`).
///
/// An undo that would send something to the Trash on the user's behalf — the copy a paste made, a duplicate, a new folder — only
/// does so while the item's stamp is the one taken when the operation finished: a duplicated folder the user has since worked in
/// is left alone. `.DS_Store` is ignored (Finder writes it when a folder is merely looked at), and so are the modification times
/// of folders (they change with it). A folder tree is read level by level and the walk ends after the folder that takes it past
/// `limit` items, so a huge copy costs a bounded time; what lies deeper than that is not compared.
public enum FileStamp {
    public static let limit = 20_000
    static let ignored: Set<String> = [".DS_Store"]

    /// The stamp of the item at `url`, or `nil` when it cannot be read at all. Blocking: call it off the main thread.
    public static func of(_ url: URL, limit: Int = FileStamp.limit) -> String? {
        guard let top = FileSystem.linkInfo(url) else { return nil }
        guard FileSystem.isDirectory(top) else { return leaf(top) }

        var hasher = SHA256()
        func add(_ text: String) { hasher.update(data: Data(text.utf8)) }
        var seen = 0
        var level = [url]
        walk: while !level.isEmpty {
            var next: [URL] = []
            for directory in level {
                let relative = relativePath(of: directory, in: url)
                guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
                    add("!\(relative)\n")  // unreadable: stays part of the stamp, so "readable now" differs
                    continue
                }
                let entries = names.filter { !ignored.contains($0) }.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
                add(">\(relative):\(entries.count)\n")
                var lines: [String] = []
                for name in entries {
                    let child = directory.appendingPathComponent(name)
                    guard let info = FileSystem.linkInfo(child) else {
                        lines.append("\(name):?")
                        continue
                    }
                    if FileSystem.isDirectory(info) {
                        lines.append("\(name)/")
                        next.append(child)
                    } else {
                        lines.append("\(name):\(leaf(info))")
                    }
                }
                add(lines.joined(separator: "\n") + "\n")
                seen += entries.count
                if seen >= limit {
                    add("…\n")
                    break walk
                }
            }
            level = next
        }
        return "d:" + hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func leaf(_ info: stat) -> String {
        let kind = FileSystem.isDirectory(info) ? "d" : FileSystem.isSymlink(info) ? "l" : FileSystem.isRegular(info) ? "f" : "o"
        let mtime = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
        return "\(kind):\(info.st_size):\(mtime)"
    }

    private static func relativePath(of directory: URL, in root: URL) -> String {
        let a = directory.path, b = root.path
        return a == b ? "" : String(a.dropFirst(b.count + 1))
    }
}
