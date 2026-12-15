import Foundation

/// One row of the archive's tree: a folder (explicit or implied by a path) or a file.
public struct ZipNode: Sendable, Equatable, Identifiable {
    /// The full path inside the archive, without a trailing slash: unique, and what the outline view keys its rows by.
    public var id: String
    public var name: String
    public var isFolder: Bool
    /// A file's size; a folder's is the sum of what it holds.
    public var size: UInt64
    public var packedSize: UInt64
    public var modified: Date?
    /// A folder's direct children, folders first, then by name the way Finder orders (`localizedStandardCompare`).
    public var children: [ZipNode]
    /// How many items sit below this folder, at any depth (0 for a file).
    public var descendantCount: Int
}

/// The listing as a tree: built from the flat table of contents, value-type and `Sendable`, so it is made off the main thread.
public struct ZipTree: Sendable, Equatable {
    public var roots: [ZipNode]
    /// Rows to open when the preview first shows: a lone top-level folder (an archive that holds just `fonts/`) is shown open.
    public var initiallyExpanded: [String]
    /// Entries the archive has, and how many of them the tree was built from (they differ for a big archive).
    public var total: Int
    public var shown: Int

    public var isEmpty: Bool { roots.isEmpty }

    /// What the line over the list counts: every row the tree has — files and folders, also a folder the archive only implies by a
    /// path (`docs/guide.md` without a `docs/` entry), so the same content counts the same however it was packed — plus the entries
    /// that were left out of a cut list.
    public var itemCount: Int {
        let rows = roots.reduce(0) { $0 + 1 + $1.descendantCount }
        let (sum, overflow) = rows.addingReportingOverflow(max(0, total - shown))  // `total` is partly the archive's own claim
        return overflow ? .max : sum
    }

    /// The deepest the tree goes: what lies deeper is one row named by the rest of its path (the tree is built and walked by
    /// recursion, and a name in a ZIP can have 30,000 folders in it).
    public static let depthLimit = 32

    public init(_ directory: ZipDirectory) {
        total = directory.total
        shown = directory.entries.count

        final class Draft {
            let name: String
            let path: String
            var isFolder: Bool
            var size: UInt64 = 0
            var packedSize: UInt64 = 0
            var modified: Date?
            var children: [String: Draft] = [:]
            var order: [Draft] = []
            init(name: String, path: String, isFolder: Bool) {
                self.name = name
                self.path = path
                self.isFolder = isFolder
            }
        }
        let root = Draft(name: "", path: "", isFolder: true)
        for entry in directory.entries {
            var parts = entry.name.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard !parts.isEmpty else { continue }
            // every row keeps its whole path, so folders are only made while the path is one a disk could hold: a long name
            // under many folders would else be stored once per folder
            var folders = 0, length = 0
            while folders < min(parts.count, Self.depthLimit) - 1 {
                length += parts[folders].utf8.count + 1
                if length > ZipPaths.lengthLimit { break }
                folders += 1
            }
            if folders < parts.count - 1 { parts = Array(parts[..<folders]) + [parts[folders...].joined(separator: "/")] }
            var node = root
            var path = ""
            for (index, part) in parts.enumerated() {
                path = path.isEmpty ? part : path + "/" + part
                let last = index == parts.count - 1
                if let existing = node.children[part] {
                    node = existing
                    if !last, !existing.isFolder {  // a name that is a file and also the folder of later entries: the folder wins
                        existing.isFolder = true
                        existing.size = 0
                        existing.packedSize = 0
                    }
                } else {
                    let made = Draft(name: part, path: path, isFolder: !last || entry.isDirectory)
                    node.children[part] = made
                    node.order.append(made)
                    node = made
                }
                if last {
                    if entry.isDirectory { node.isFolder = true }
                    if !node.isFolder {
                        node.size = entry.size
                        node.packedSize = entry.packedSize
                    }
                    node.modified = entry.modified ?? node.modified
                }
            }
        }

        func freeze(_ draft: Draft) -> ZipNode {
            let kids = draft.order.map(freeze).sorted { a, b in
                if a.isFolder != b.isFolder { return a.isFolder }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
            var size = draft.size, packed = draft.packedSize, count = 0
            for kid in kids {
                size = ZipSizes.add(size, kid.size)
                packed = ZipSizes.add(packed, kid.packedSize)
                count += 1 + kid.descendantCount
            }
            return ZipNode(
                id: draft.path, name: draft.name, isFolder: draft.isFolder, size: size, packedSize: packed, modified: draft.modified,
                children: kids, descendantCount: count)
        }
        roots = freeze(root).children
        // a lone top-level folder opens, and so does what it holds if that is again a lone folder (`a/b/` + files)
        var open: [String] = []
        var level = roots
        while level.count == 1, let only = level.first, only.isFolder {
            open.append(only.id)
            level = only.children
        }
        initiallyExpanded = open
    }

    /// The node with this path, if any.
    public func node(_ id: String) -> ZipNode? {
        var level = roots
        var found: ZipNode?
        var path = ""
        for part in id.split(separator: "/") {
            path = path.isEmpty ? String(part) : path + "/" + part
            guard let next = level.first(where: { $0.id == path }) else { return nil }
            found = next
            level = next.children
        }
        return found
    }
}

/// What the preview does with an archive file: reads its table of contents (never its data) and makes the tree.
public enum ZipPreviewLoader {
    /// The most entries the preview lists; the rest is "and N more".
    public static let entryCap = 10_000

    /// Blocking: call it off the main thread. Throws `ZipError` (the words are `ArchiveText.previewMessage`) or `CancellationError`.
    public static func load(_ url: URL, isCancelled: () -> Bool = { false }) throws -> ZipTree {
        do {
            return ZipTree(try ZipReader.list(url: url, limit: entryCap, isCancelled: isCancelled))
        } catch let error as ZipError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ZipError.unreadable(error.localizedDescription)
        }
    }
}
