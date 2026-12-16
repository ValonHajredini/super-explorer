import Foundation

// Groups of folders (G1; Hap's E7). A group is a named, coloured set of folders that the app shows as ONE tile above the list
// of the folder it was made in — nothing moves on disk, a group is never a folder. The rules live here, pure and unit-tested;
// the app side (`Features/Groups`) draws them and keeps them in settings namespace `groups`.

/// The colour of a group's dot: Finder's tag colours (the system's `systemRed` … `systemGray` on the app side).
public enum GroupColor: String, Codable, CaseIterable, Sendable {
    case red, orange, yellow, green, blue, purple, gray

    /// The order new groups pick their colour in: the first one the folder does not use yet (blue first, as the design's "Work").
    public static let pickOrder: [GroupColor] = [.blue, .orange, .green, .purple, .red, .yellow, .gray]

    /// What VoiceOver and the tooltip call it.
    public var title: String {
        switch self {
        case .red: String(localized: "Red")
        case .orange: String(localized: "Orange")
        case .yellow: String(localized: "Yellow")
        case .green: String(localized: "Green")
        case .blue: String(localized: "Blue")
        case .purple: String(localized: "Purple")
        case .gray: String(localized: "Gray")
        }
    }
}

/// One folder of a group: where it is, and a file-ID bookmark that finds it again after somebody renamed or moved it (Finder, a
/// shell, another app). The bookmark is made off the main thread after the folder joined (`GroupBookmarks`).
public struct GroupFolder: Codable, Equatable, Hashable, Sendable {
    public var path: String
    public var bookmark: Data?

    public init(path: String, bookmark: Data? = nil) {
        self.path = GroupBook.clean(path)
        self.bookmark = bookmark
    }
}

/// A named set of folders (Hap's `Group`; renamed because SwiftUI owns `Group`).
public struct FolderGroup: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var color: GroupColor
    /// The folder the group lives in: its tile shows above that folder's list and the folders it holds are hidden there.
    public var parent: String
    public var folders: [GroupFolder]
    /// Listed in the sidebar's Groups section (the popover's "Show in sidebar").
    public var showInSidebar: Bool

    public init(
        id: String, name: String, color: GroupColor, parent: String, folders: [GroupFolder] = [], showInSidebar: Bool = true
    ) {
        self.id = id
        self.name = name
        self.color = color
        self.parent = GroupBook.clean(parent)
        self.folders = folders
        self.showInSidebar = showInSidebar
    }

    public var paths: [String] { folders.map(\.path) }

    // Tolerant reading: an unknown colour is blue, a missing flag means "listed". A damaged group is dropped by `GroupFile`.
    private enum CodingKeys: String, CodingKey { case id, name, color, parent, folders, showInSidebar }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        parent = GroupBook.clean(try c.decode(String.self, forKey: .parent))
        color = ((try? c.decodeIfPresent(String.self, forKey: .color)) ?? nil).flatMap(GroupColor.init(rawValue:)) ?? .blue
        folders = (try? c.decodeIfPresent([GroupFolder].self, forKey: .folders)) ?? []
        showInSidebar = ((try? c.decodeIfPresent(Bool.self, forKey: .showInSidebar)) ?? nil) ?? true
    }
}

/// `<userData>/settings/groups.json`.
public struct GroupFile: Codable, Equatable, Sendable {
    public var version: Int
    public var groups: [FolderGroup]

    public static let currentVersion = 1

    public init(groups: [FolderGroup]) {
        version = Self.currentVersion
        self.groups = groups
    }

    private enum CodingKeys: String, CodingKey { case version, groups }

    /// One damaged group never costs the user the others.
    private struct Lenient: Decodable {
        let group: FolderGroup?
        init(from decoder: Decoder) throws { group = try? FolderGroup(from: decoder) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? Self.currentVersion
        groups = ((try? c.decode([Lenient].self, forKey: .groups)) ?? []).compactMap(\.group)
    }
}

/// What a lookup of one folder found (see `GroupBookmarks`).
public enum GroupFolderResolution: Equatable, Sendable {
    /// Where it is now (`path` may differ from the one we had: it was renamed or moved). `bookmark` is a fresh one when the old
    /// one was stale or missing, else nil.
    case found(path: String, bookmark: Data?)
    /// Deleted, or in the Trash: the group lets go of it.
    case gone
    /// Cannot tell (its disk is not mounted, its parent cannot be read): the group keeps it until the disk is back.
    case unreachable
}

/// All the groups and the rules that change them. A plain value: the store holds one, every change goes through a `mutating`
/// function that says whether anything changed (so nothing is saved for nothing).
public struct GroupBook: Equatable, Sendable {
    public private(set) var groups: [FolderGroup]

    public init(_ groups: [FolderGroup] = []) { self.groups = groups }

    // MARK: persistence

    public var file: GroupFile { GroupFile(groups: groups) }

    /// The saved groups, cleaned: unique ids, an absolute parent, a name, every folder once and in one group only.
    public init(restoring file: GroupFile?) {
        var out: [FolderGroup] = []
        var ids = Set<String>()
        var taken = Set<String>()
        for var group in file?.groups ?? [] {
            guard !group.id.isEmpty, group.parent.hasPrefix("/"), ids.insert(group.id).inserted else { continue }
            let name = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
            group.name = name.isEmpty ? Self.defaultName : name
            group.folders = group.folders.filter { $0.path.hasPrefix("/") && taken.insert(Self.key($0.path)).inserted }
            out.append(group)
        }
        groups = out
    }

    // MARK: asking

    /// The same place spelled two ways is one key: no trailing slash, Unicode in one form (a dropped path may be NFD where the
    /// listing's is NFC).
    public static func key(_ path: String) -> String { PathUtil.normalize(path).precomposedStringWithCanonicalMapping }

    /// A path as the book keeps it: normalised when absolute; anything else is left as it is (the restoring `init` drops it).
    static func clean(_ path: String) -> String { path.hasPrefix("/") ? PathUtil.normalize(path) : path }

    public func group(_ id: String) -> FolderGroup? { groups.first { $0.id == id } }

    public func groups(in parent: String) -> [FolderGroup] {
        let key = Self.key(parent)
        return groups.filter { Self.key($0.parent) == key }
    }

    /// The keys of the folders that sit in a group of `parent`: they are not listed there.
    public func hiddenKeys(in parent: String) -> Set<String> {
        Set(groups(in: parent).flatMap { $0.folders.map { Self.key($0.path) } })
    }

    /// Everything the lists' filter depends on — which folders are hidden in which folder. A rename, a colour or a fresh bookmark
    /// leaves it alone, so the lists need not be filtered and sorted again for those.
    public var hidingSignature: [String: Set<String>] {
        var out: [String: Set<String>] = [:]
        for group in groups { out[Self.key(group.parent), default: []].formUnion(group.folders.map { Self.key($0.path) }) }
        return out
    }

    /// The group that holds this folder, if any.
    public func holding(_ path: String) -> FolderGroup? {
        let key = Self.key(path)
        return groups.first { $0.folders.contains { Self.key($0.path) == key } }
    }

    /// The colour a new group in `parent` starts with: the first one not used there yet.
    public func suggestedColor(in parent: String) -> GroupColor {
        let used = Set(groups(in: parent).map(\.color))
        return GroupColor.pickOrder.first { !used.contains($0) } ?? GroupColor.pickOrder[groups.count % GroupColor.pickOrder.count]
    }

    public static let defaultName = String(localized: "New Group")

    /// "New Group", then "New Group 2", "New Group 3"… — free among the groups of `parent`.
    public func uniqueName(in parent: String, base: String = GroupBook.defaultName) -> String {
        let taken = Set(groups(in: parent).map { $0.name.lowercased() })
        if !taken.contains(base.lowercased()) { return base }
        var n = 2
        while taken.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }

    // MARK: changing

    /// Make a group. A blank name becomes "New Group". The folders leave any group that held them (a folder belongs to one
    /// group at a time).
    @discardableResult
    public mutating func create(id: String, name: String, color: GroupColor, parent: String, folders: [String]) -> FolderGroup {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        groups.append(FolderGroup(id: id, name: trimmed.isEmpty ? uniqueName(in: parent) : trimmed, color: color, parent: parent))
        _ = addFolders(id, folders.map { GroupFolder(path: $0) })
        return group(id)!
    }

    /// Rename; a blank name is ignored (the old one stays). Returns whether the name changed.
    @discardableResult
    public mutating func rename(_ id: String, to name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = index(id), groups[i].name != trimmed else { return false }
        groups[i].name = trimmed
        return true
    }

    @discardableResult
    public mutating func recolor(_ id: String, to color: GroupColor) -> Bool {
        guard let i = index(id), groups[i].color != color else { return false }
        groups[i].color = color
        return true
    }

    @discardableResult
    public mutating func setShowInSidebar(_ id: String, _ show: Bool) -> Bool {
        guard let i = index(id), groups[i].showInSidebar != show else { return false }
        groups[i].showInSidebar = show
        return true
    }

    /// Put folders in a group and take them out of every other. Returns the paths that were not in this group yet.
    @discardableResult
    public mutating func addFolders(_ id: String, _ folders: [GroupFolder]) -> [String] {
        guard let target = index(id) else { return [] }
        let adding = Set(folders.map { Self.key($0.path) })
        var added: [String] = []
        for i in groups.indices where i != target {
            groups[i].folders.removeAll { adding.contains(Self.key($0.path)) }
        }
        var held = Set(groups[target].folders.map { Self.key($0.path) })
        for folder in folders where held.insert(Self.key(folder.path)).inserted {
            groups[target].folders.append(folder)
            added.append(folder.path)
        }
        return added
    }

    @discardableResult
    public mutating func removeFolder(_ id: String, path: String) -> Bool {
        guard let i = index(id) else { return false }
        let before = groups[i].folders.count
        let key = Self.key(path)
        groups[i].folders.removeAll { Self.key($0.path) == key }
        return groups[i].folders.count != before
    }

    @discardableResult
    public mutating func ungroup(_ id: String) -> Bool {
        let before = groups.count
        groups.removeAll { $0.id == id }
        return groups.count != before
    }

    /// Follow a move or rename: every path a group keeps — its folders and the folder it lives in — goes through `rebase`
    /// (the caller says where a path is now; one that did not move comes back unchanged). A folder that lands where another
    /// one of the group already is is held once. Returns whether anything changed.
    @discardableResult
    public mutating func rebase(_ rebase: (String) -> String) -> Bool {
        var changed = false
        for i in groups.indices {
            let parent = PathUtil.normalize(rebase(groups[i].parent))
            if parent != groups[i].parent {
                groups[i].parent = parent
                changed = true
            }
            var seen = Set<String>()
            var folders: [GroupFolder] = []
            for var folder in groups[i].folders {
                let moved = PathUtil.normalize(rebase(folder.path))
                if moved != folder.path {
                    folder.path = moved
                    changed = true
                }
                if seen.insert(Self.key(folder.path)).inserted { folders.append(folder) } else { changed = true }
            }
            groups[i].folders = folders
        }
        return changed
    }

    /// Folders went to the Trash (or are gone): a group lets go of those at or inside them, one that lived in a trashed folder
    /// is gone with it, and a group that lost its last folder this way goes too — a group the user emptied himself stays.
    @discardableResult
    public mutating func forget(trashed: [String]) -> Bool {
        let gone = trashed.map(Self.key)
        guard !gone.isEmpty else { return false }
        func isGone(_ path: String) -> Bool {
            let key = Self.key(path)
            return gone.contains { key == $0 || key.hasPrefix($0 == "/" ? "/" : $0 + "/") }
        }
        let before = groups
        groups = groups.compactMap { group in
            if isGone(group.parent) { return nil }
            var group = group
            let held = group.folders.count
            group.folders.removeAll { isGone($0.path) }
            return held > 0 && group.folders.isEmpty ? nil : group
        }
        return groups != before
    }

    /// Fold in what a lookup found (`GroupBookmarks.resolve`), keyed by the folder's `GroupBook.key`: moved / renamed folders
    /// get their new path (and a fresh bookmark), gone ones leave their group like `forget`. Returns whether anything changed.
    @discardableResult
    public mutating func apply(_ resolutions: [String: GroupFolderResolution]) -> Bool { apply(GroupLookup(folders: resolutions)) }

    /// `apply(_:)` plus the folders groups live in: a group whose folder is gone (renamed or moved behind the app's back — an
    /// in-app move arrives through `rebase`) moves to where its folders went — the folder most of them are in now — so its tile
    /// and the hiding follow the renamed folder instead of staying with a path nobody can open.
    @discardableResult
    public mutating func apply(_ lookup: GroupLookup) -> Bool {
        let resolutions = lookup.folders
        var changed = false
        if !lookup.missingParents.isEmpty {
            for i in groups.indices where lookup.missingParents.contains(Self.key(groups[i].parent)) {
                var votes: [String: Int] = [:]
                var order: [String] = []
                for folder in groups[i].folders {
                    guard case .found(let path, _) = resolutions[Self.key(folder.path)] else { continue }
                    let parent = PathUtil.url(path).parentFolder.path
                    if votes[parent] == nil { order.append(parent) }
                    votes[parent, default: 0] += 1
                }
                guard let best = order.max(by: { votes[$0]! < votes[$1]! }), Self.key(best) != Self.key(groups[i].parent) else { continue }
                groups[i].parent = PathUtil.normalize(best)
                changed = true
            }
        }
        guard !resolutions.isEmpty else { return changed }
        var gone: [String] = []
        for i in groups.indices {
            for j in groups[i].folders.indices {
                guard let resolution = resolutions[Self.key(groups[i].folders[j].path)] else { continue }
                switch resolution {
                case .found(let path, let bookmark):
                    let moved = PathUtil.normalize(path)
                    if Self.key(moved) != Self.key(groups[i].folders[j].path) {
                        groups[i].folders[j].path = moved
                        changed = true
                    }
                    if let bookmark, bookmark != groups[i].folders[j].bookmark {
                        groups[i].folders[j].bookmark = bookmark
                        changed = true
                    }
                case .gone: gone.append(groups[i].folders[j].path)
                case .unreachable: break
                }
            }
        }
        // a folder that now sits twice in the book (two lookups ended at one place) is held once
        var seen = Set<String>()
        for i in groups.indices {
            let before = groups[i].folders.count
            groups[i].folders.removeAll { !seen.insert(Self.key($0.path)).inserted }
            if groups[i].folders.count != before { changed = true }
        }
        if !gone.isEmpty {
            // only folders: the group they lived in stays unless this emptied it
            let goneKeys = Set(gone.map(Self.key))
            let before = groups
            groups = groups.compactMap { group in
                var group = group
                let held = group.folders.count
                group.folders.removeAll { goneKeys.contains(Self.key($0.path)) }
                return held > 0 && group.folders.isEmpty ? nil : group
            }
            if groups != before { changed = true }
        }
        return changed
    }

    private func index(_ id: String) -> Int? { groups.firstIndex { $0.id == id } }
}

// MARK: - text and views

public enum GroupText {
    /// "3 folders", "1 folder", "No folders" — under a tile and in the popover's header.
    public static func folderCount(_ n: Int) -> String {
        switch n {
        case 0: String(localized: "No folders")
        case 1: String(localized: "1 folder")
        default: String(localized: "\(n) folders")
        }
    }

    /// "12 items" under a folder in the opened group.
    public static func itemCount(_ n: Int) -> String { n == 1 ? String(localized: "1 item") : String(localized: "\(n) items") }

    /// File ▸ New Group with Selection (3 Items) — Finder's wording for "New Folder with Selection".
    public static func newGroupTitle(folders: Int) -> String {
        folders <= 0
            ? String(localized: "New Group with Selection")
            : folders == 1
                ? String(localized: "New Group with Selection (1 Item)") : String(localized: "New Group with Selection (\(folders) Items)")
    }
}

/// How the open group's popover lays its folders out (G2): at most four tiles on a row, fewer when the screen is narrow or the group is
/// small, and the search box above them.
public enum GroupPopoverLayout {
    public static let tileWidth: CGFloat = 108
    public static let tileSpacing: CGFloat = 8
    public static let padding: CGFloat = 16
    /// The popover is never narrower than this (the header, the colour row and the footer text need it).
    public static let minimumWidth: CGFloat = 376
    public static let maxColumns = 4

    /// Tiles per row: up to `maxColumns`, never more than the tiles there are (the folders and the Add Folder tile), and only as many
    /// as take at most 60 % of the screen's width (`screenWidth` = the visible width of the window's screen).
    public static func columns(tiles: Int, screenWidth: CGFloat) -> Int {
        var n = min(maxColumns, max(1, tiles))
        while n > 1, width(columns: n) > screenWidth * 0.6 { n -= 1 }
        return n
    }

    /// The popover's width for `columns` tiles a row.
    public static func width(columns: Int) -> CGFloat {
        let tiles = CGFloat(columns) * tileWidth + CGFloat(max(0, columns - 1)) * tileSpacing + 2 * padding
        return max(minimumWidth, tiles)
    }

    /// The folders whose name contains `query` (case, accents and Unicode form ignored, as every search in the app); all of them for a blank query.
    public static func filter(_ folders: [GroupFolder], query: String) -> [GroupFolder] {
        let matcher = NameMatcher(query: query.trimmingCharacters(in: .whitespacesAndNewlines))
        if matcher.isEmpty { return folders }
        return folders.filter { matcher.matches(PathUtil.url($0.path).lastPathComponent) }
    }
}

/// "A folder was renamed or moved: everything at or under it is now at or under its new place" for the paths a group keeps.
/// (U1's `PathRebase` is the app-wide version; this one is what groups use until it is on main and says the same.)
public enum GroupMoves {
    /// Where `path` is after `moves` (`from` → `to`, all made together). One move applies, never a chain: the innermost one that
    /// contains the path wins, and a name that merely starts the same is not inside. A move of `/` or onto itself is ignored.
    public static func rebase(_ path: String, _ moves: [(from: String, to: String)]) -> String {
        let p = PathUtil.normalize(path)
        var best: (from: String, to: String)?
        for move in moves {
            let from = PathUtil.normalize(move.from)
            let to = PathUtil.normalize(move.to)
            if from == "/" || from == to { continue }
            guard p == from || p.hasPrefix(from + "/") else { continue }
            if best == nil || from.count > best!.from.count { best = (from, to) }
        }
        guard let best else { return path }
        return PathUtil.normalize(best.to + p.dropFirst(best.from.count))
    }
}

public enum GroupViews {
    /// The views whose list is narrowed by the groups: the folders a group holds are not listed there (the column view shows every
    /// folder — a column is where you walk into one — and the group strip is shown above all of them).
    public static let hidingViews: Set<String> = ["list", "icon", "gallery"]

    public static func hidesHeldFolders(viewMode: String) -> Bool { hidingViews.contains(viewMode) }
}

// MARK: - making groups and filling them by dragging (D1 plugs these in)

public enum GroupDrag {
    /// The name a group made by dragging one folder onto another starts with: "Projects & Clients", "Projects & Clients & Media",
    /// and past three names "Projects & 3 more". The user renames it afterwards.
    public static func name(target: String, dropped: [String]) -> String {
        let names = [target] + dropped
        if names.count <= 3 { return names.joined(separator: " & ") }
        return String(localized: "\(names[0]) & \(names.count - 1) more")
    }

    /// What dropping items on a group's tile does.
    public struct DropPlan: Equatable, Sendable {
        /// Folders that join the group (the ones it does not hold yet).
        public var add: [String]
        /// Everything else moves into the group's first folder (⌥ copies).
        public var move: [String]
        /// That first folder; nil when the group holds none (then `move` is empty).
        public var into: String?
    }

    /// Folders join the group, files (anything that is not a folder) go into its first folder.
    public static func plan(group: FolderGroup, folders: [String], others: [String]) -> DropPlan {
        let held = Set(group.folders.map { GroupBook.key($0.path) })
        let into = group.folders.first?.path
        return DropPlan(add: folders.filter { !held.contains(GroupBook.key($0)) }, move: into == nil ? [] : others, into: into)
    }
}

// MARK: - finding folders again

/// What one look-up pass found: where each folder is (keyed by `GroupBook.key` of the path it had), and the folders groups live in
/// that are no longer there (renamed or moved behind the app's back: `GroupBook.apply` moves such a group after its folders).
public struct GroupLookup: Equatable, Sendable {
    public var folders: [String: GroupFolderResolution]
    /// `GroupBook.key`s of group parents that are not a folder any more.
    public var missingParents: Set<String>

    public init(folders: [String: GroupFolderResolution] = [:], missingParents: Set<String> = []) {
        self.folders = folders
        self.missingParents = missingParents
    }
}

/// Looks a group's folders up again with their bookmarks. File system work: call it off the main thread.
public enum GroupBookmarks {
    /// A bookmark that also records the folder's file ID, so a look-up can tell OUR folder from another one that took its name
    /// (a bookmark looks the path up first — see `resolve`).
    public static func makeBookmark(forPath path: String) -> Data? {
        try? URL(fileURLWithPath: path, isDirectory: true).bookmarkData(
            options: [], includingResourceValuesForKeys: [.fileIdentifierKey], relativeTo: nil)
    }

    /// Where is this folder now? The bookmark answers first (it follows a rename or move made by anybody); a folder still at its
    /// path counts as found; one that went to the Trash — a bookmark follows it in — or is deleted is `.gone`; one whose place
    /// cannot be asked (a disk that is not mounted, a folder the app may not look into) is `.unreachable`, so its group waits.
    /// Never mounts a volume, never shows UI.
    ///
    /// **A bookmark resolves the PATH first** (measured on macOS 27: rename `A` → `B`, make a new `A`, and the bookmark of the old
    /// `A` answers the new one). So the file ID the bookmark recorded is checked against what is at that path, and when another
    /// item took the name, the folder is looked up by its ID on that volume (`fsgetpath`): found there, in the Trash (gone), or
    /// nowhere (gone) — never the stranger that reused the name. Volumes whose IDs do not survive a remount (FAT, exFAT, some
    /// network shares) skip that check rather than drop a folder that is still there.
    public static func resolve(_ folder: GroupFolder) -> GroupFolderResolution {
        let recorded = folder.bookmark.flatMap(fileID(ofBookmark:))
        if let data = folder.bookmark {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale) {
                let path = PathUtil.normalize(url.path)
                if let recorded, let elsewhere = lookUp(recorded, insteadOf: path, had: folder.path) { return elsewhere }
                if PinnedFolders.isInTrash(path) { return .gone }
                if isFolder(path) {
                    let kept = sameSpelling(path, as: folder.path)
                    return .found(path: kept, bookmark: stale || recorded == nil ? makeBookmark(forPath: kept) : nil)
                }
            }
        }
        let path = PathUtil.normalize(folder.path)
        if isFolder(path), !PinnedFolders.isInTrash(path) {
            if let recorded, let elsewhere = lookUp(recorded, insteadOf: path, had: folder.path) { return elsewhere }
            // no bookmark yet (a folder that just joined) or the old one no longer resolves: make a new one
            return .found(path: path, bookmark: makeBookmark(forPath: path))
        }
        return isGoneForSure(path) ? .gone : .unreachable
    }

    /// Every folder of the book, keyed by `GroupBook.key` of the path it had.
    public static func resolveAll(_ book: GroupBook) -> [String: GroupFolderResolution] { lookUp(book.groups).folders }

    /// The folders of these groups, and which of the folders they live in are gone.
    public static func lookUp(_ groups: [FolderGroup]) -> GroupLookup {
        var out = GroupLookup()
        for group in groups {
            for folder in group.folders { out.folders[GroupBook.key(folder.path)] = resolve(folder) }
            if !isFolder(group.parent) { out.missingParents.insert(GroupBook.key(group.parent)) }
        }
        return out
    }

    public static func isFolder(_ path: String) -> Bool { FavoriteBookmarks.isFolder(path) }

    // MARK: identity

    /// The file ID a bookmark was made for (nil for one made without it).
    static func fileID(ofBookmark data: Data) -> UInt64? {
        URL.resourceValues(forKeys: [.fileIdentifierKey], fromBookmarkData: data)?.fileIdentifier
    }

    /// The file ID of what is at `path` now (a fresh `URL`: one that is reused caches what it read).
    static func fileID(at path: String) -> UInt64? {
        try? URL(fileURLWithPath: path).resourceValues(forKeys: [.fileIdentifierKey]).fileIdentifier
    }

    /// When the item at `path` is NOT the one with `id` (a folder that took our folder's name), where ours is: `.found` at its
    /// own place, else `.gone`. Nil when the item there is ours, or when the volume cannot tell (its IDs are not persistent).
    static func lookUp(_ id: UInt64, insteadOf path: String, had old: String) -> GroupFolderResolution? {
        guard let here = fileID(at: path), here != id, supportsPersistentIDs(path) else { return nil }
        guard let real = currentPath(ofFileID: id, onVolumeOf: path) else { return .gone }
        let found = PathUtil.normalize(real)
        guard isFolder(found), !PinnedFolders.isInTrash(found) else { return .gone }
        let kept = sameSpelling(found, as: old)
        return .found(path: kept, bookmark: makeBookmark(forPath: kept))
    }

    static func supportsPersistentIDs(_ path: String) -> Bool {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeSupportsPersistentIDsKey]))?.volumeSupportsPersistentIDs ?? false
    }

    /// The current path of the item with this file ID on the volume `path` is on (nil: no such item any more).
    static func currentPath(ofFileID id: UInt64, onVolumeOf path: String) -> String? {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { return nil }
        var fsid = fs.f_fsid
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let length = fsgetpath(&buffer, buffer.count, &fsid, id)
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// `/var/x` and `/private/var/x` (or a firmlinked `/Users/…`) are one place: keep the spelling the group already had for the
    /// folder, or for the folder it is in, so the key still matches what the list shows.
    static func sameSpelling(_ found: String, as old: String) -> String {
        let foundURL = PathUtil.url(found)
        let oldURL = PathUtil.url(old)
        if foundURL.realPath == oldURL.realPath { return PathUtil.normalize(old) }
        let foundParent = foundURL.parentFolder
        let oldParent = oldURL.parentFolder
        if foundParent.path != oldParent.path, foundParent.realPath == oldParent.realPath {
            return PathUtil.normalize(oldParent.appendingPathComponent(foundURL.lastPathComponent).path)
        }
        return found
    }

    /// Is the folder at `path` gone for sure? Yes when the nearest place above it that exists says so — unless that place is
    /// `/Volumes`, where a disk that is not mounted leaves nothing. No when something on the way cannot be asked (no permission —
    /// the privacy settings answer EPERM, not ENOENT —, an I/O error): then the group waits rather than lose the folder.
    static func isGoneForSure(_ path: String) -> Bool {
        var place = PathUtil.normalize(path)
        var info = stat()
        while true {
            if lstat(place, &info) == 0 { return place != "/Volumes" }
            guard errno == ENOENT || errno == ENOTDIR, place != "/" else { return false }
            place = PathUtil.url(place).parentFolder.path
        }
    }
}
