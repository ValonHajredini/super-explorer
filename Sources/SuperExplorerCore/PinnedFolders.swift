import Foundation

/// One folder the user pinned to the sidebar's Favorites (Finder's "Add to Sidebar"; Hap's E15.1).
/// `path` is where it was last seen; `bookmark` is what finds it again after it moved or was renamed.
public struct PinnedFolder: Codable, Sendable, Equatable {
    public var path: String
    /// A name of the user's own (reserved; the sidebar shows the folder's name when nil).
    public var label: String?
    /// A file-ID bookmark (`URL.bookmarkData`): follows the folder to wherever it is moved on its volume.
    public var bookmark: Data?

    public init(path: String, label: String? = nil, bookmark: Data? = nil) {
        self.path = path
        self.label = label
        self.bookmark = bookmark
    }

    public var key: String { PinnedFolders.key(path) }
    public var url: URL { PathUtil.url(path) }

    /// The name the sidebar shows.
    public var title: String {
        if let label = label?.trimmingCharacters(in: .whitespaces), !label.isEmpty { return label }
        return PathUtil.folderTitle(url)
    }
}

/// What `favorites.json` holds. A file that is missing or unreadable is "never changed": the defaults show.
public struct FavoritesFile: Codable, Sendable, Equatable {
    public var items: [PinnedFolder]
    public init(items: [PinnedFolder]) { self.items = items }
}

/// What looking for a pinned folder again found.
public enum PinResolution: Sendable, Equatable {
    /// It is at `path` (maybe not where it was). `bookmark` is a fresh bookmark to store — nil = keep the old one.
    case found(path: String, bookmark: Data?)
    /// It cannot be found: deleted, in the Trash, or its disk is not there. The pin stays, dimmed.
    case missing
}

/// The pure rules of the Favorites list: defaults, pinning at a position, removing, reordering, following moves.
/// No file system, no UI — `FavoriteBookmarks` does the looking, the store keeps one of these.
public struct PinnedFolders: Sendable, Equatable {
    public private(set) var items: [PinnedFolder]

    public init(_ items: [PinnedFolder] = []) { self.items = items }

    // MARK: identity

    /// Trailing slashes and Unicode form must not make one folder look like two.
    public static func key(_ path: String) -> String {
        PathUtil.normalize(path).precomposedStringWithCanonicalMapping
    }

    /// Anything inside a Trash folder (`~/.Trash`, `/Volumes/X/.Trashes/501`). A pinned folder that goes there is gone.
    public static func isInTrash(_ path: String) -> Bool {
        PathUtil.normalize(path).split(separator: "/").contains { $0 == ".Trash" || $0 == ".Trashes" }
    }

    // MARK: defaults and saved lists

    /// Home, Desktop, Documents, Downloads, Applications — what Finder's sidebar starts with. Shown, not saved:
    /// only a change the user makes writes the file.
    public static func defaults(home: URL, applications: URL = URL(fileURLWithPath: "/Applications")) -> PinnedFolders {
        PinnedFolders(FavoriteSpec.defaults(home: home, applications: applications).map { PinnedFolder(path: $0.url.path) })
    }

    /// The saved list, cleaned (absolute paths only, no duplicates), or nil when nothing usable was saved — the
    /// caller shows the defaults. An empty list IS an answer: somebody removed every favourite.
    public static func restored(from file: FavoritesFile?) -> PinnedFolders? {
        guard let file else { return nil }
        var seen = Set<String>()
        var items: [PinnedFolder] = []
        for item in file.items {
            guard item.path.hasPrefix("/") else { continue }
            let normalized = PathUtil.normalize(item.path)
            guard seen.insert(key(normalized)).inserted else { continue }
            items.append(PinnedFolder(path: normalized, label: item.label, bookmark: item.bookmark))
        }
        return PinnedFolders(items)
    }

    public var file: FavoritesFile { FavoritesFile(items: items) }

    // MARK: asking

    public func contains(_ path: String) -> Bool {
        let k = Self.key(path)
        return items.contains { $0.key == k }
    }

    /// The paths of `candidates` that are not pinned yet (first occurrence only), in their order.
    public func unpinned(_ candidates: [String]) -> [String] {
        var seen = Set(items.map(\.key))
        return candidates.filter { $0.hasPrefix("/") && seen.insert(Self.key($0)).inserted }
    }

    // MARK: changing

    /// Pin `paths` at `slot` (0 = before the first favourite, `items.count` = after the last; nil = the end). Folders that
    /// are pinned already and repeats are skipped. Returns the paths that went in.
    @discardableResult
    public mutating func add(_ paths: [String], at slot: Int? = nil) -> [String] {
        let fresh = unpinned(paths).map { PathUtil.normalize($0) }
        guard !fresh.isEmpty else { return [] }
        let at = max(0, min(slot ?? items.count, items.count))
        items.insert(contentsOf: fresh.map { PinnedFolder(path: $0) }, at: at)
        return fresh
    }

    /// Pin `folders` after the last favourite with the names they carry. The ones that are pinned already and repeats are skipped.
    @discardableResult
    public mutating func append(_ folders: [PinnedFolder]) -> [PinnedFolder] {
        let fresh = Set(unpinned(folders.map(\.path)))
        var seen = Set<String>()
        let added = folders.filter { fresh.contains($0.path) && seen.insert($0.key).inserted }
        items.append(contentsOf: added)
        return added
    }

    @discardableResult
    public mutating func remove(_ path: String) -> Bool {
        let k = Self.key(path)
        let before = items.count
        items.removeAll { $0.key == k }
        return items.count != before
    }

    /// `List`'s `onMove` semantics: the items at `offsets` go before the item that is at `destination` in the list as
    /// it is now (`destination == count` = the end). Returns whether the order changed.
    @discardableResult
    public mutating func move(fromOffsets offsets: IndexSet, toOffset destination: Int) -> Bool {
        let valid = offsets.filter { $0 >= 0 && $0 < items.count }
        guard !valid.isEmpty else { return false }
        let moving = valid.sorted().map { items[$0] }
        let before = valid.filter { $0 < destination }.count
        var rest = items.enumerated().filter { !valid.contains($0.offset) }.map(\.element)
        rest.insert(contentsOf: moving, at: max(0, min(destination - before, rest.count)))
        guard rest != items else { return false }
        items = rest
        return true
    }

    /// Fold what `FavoriteBookmarks` found back in: a folder that moved is pinned at its new path, a stale bookmark is
    /// replaced, two pins that now name the same folder become one (the first stays). `missing` holds the keys of the
    /// pins that cannot be found. `changed` says whether anything worth saving differs.
    public func applying(_ resolutions: [String: PinResolution]) -> (folders: PinnedFolders, missing: Set<String>, changed: Bool) {
        var out: [PinnedFolder] = []
        var missing = Set<String>()
        var seen = Set<String>()
        var changed = false
        for item in items {
            var next = item
            var isMissing = false
            switch resolutions[item.key] {
            case .found(let path, let bookmark)?:
                if Self.key(path) != item.key { next.path = PathUtil.normalize(path) }
                if let bookmark, bookmark != item.bookmark { next.bookmark = bookmark }
            case .missing?:
                isMissing = true
            case nil:
                break
            }
            guard seen.insert(next.key).inserted else { changed = true; continue }
            if next != item { changed = true }
            if isMissing { missing.insert(next.key) }
            out.append(next)
        }
        return (PinnedFolders(out), missing, changed)
    }
}

/// Which folders File ▸ Add to Sidebar (⌃⌘T) and the list's "Add to Sidebar" mean.
public enum PinTargets {
    /// The selected folders (a package is a file, not a folder); with nothing selected, the folder the pane shows.
    /// Empty when files are selected too — Finder dims the item then.
    public static func folders(selection: [FileEntry], current: URL) -> [URL] {
        if selection.isEmpty { return [current.fileNormalized] }
        let folders = selection.filter { $0.isDirectory && !$0.isPackage }
        return folders.count == selection.count ? folders.map { $0.url.fileNormalized } : []
    }
}

/// The SF Symbol Finder's sidebar draws for a folder: the standard places have their own, any other folder a folder.
public enum SidebarSymbols {
    public static func folder(_ path: String, home: URL) -> String {
        let p = PathUtil.normalize(path)
        let h = PathUtil.normalize(home.path)
        if p == h { return "house" }
        if p == "/Applications" { return "square.grid.2x2" }
        if PathUtil.normalize((p as NSString).deletingLastPathComponent) == h {
            switch (p as NSString).lastPathComponent {
            case "Desktop": return "menubar.dock.rectangle"
            case "Documents": return "doc"
            case "Downloads": return "arrow.down.circle"
            case "Movies": return "film"
            case "Music": return "music.note"
            case "Pictures": return "photo"
            default: break
            }
        }
        return "folder"
    }
}
