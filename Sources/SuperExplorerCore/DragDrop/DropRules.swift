import Foundation

// Drag and drop (D1): what a drop of files means. Pure rules, no AppKit — the app turns an `NSDraggingInfo` into these values
// (`DragOperations(rawValue:)` from the mask, `DropSourceFacts` from the pasteboard's file URLs) and shows the answer as AppKit's
// own drop highlight and cursor badge. Hap's `dnd:resolve` and `chooseMode`, ported: **identity is decided by the file system
// (device + inode), never by comparing path strings** — a dropped path may be spelled NFD where ours is NFC, `/var/…` where ours
// is `/private/var/…`, or in another case on a case-insensitive volume.

/// What a drag source offers to do with the dragged items. The raw values are `NSDragOperation`'s, so the app converts the
/// destination's `draggingSourceOperationMask` with `DragOperations(rawValue: UInt(mask.rawValue))`. The mask a destination sees is
/// already narrowed by the modifier keys: ⌥ leaves `copy`, ⌘ leaves `generic`, ⌃ leaves `link`, and so does ⌥⌘ (Finder's alias
/// chord) — an alias-only offer, which every move / copy refuses.
public struct DragOperations: OptionSet, Sendable, Hashable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }

    public static let copy = DragOperations(rawValue: 1)
    public static let link = DragOperations(rawValue: 2)
    public static let generic = DragOperations(rawValue: 4)
    public static let move = DragOperations(rawValue: 16)
    public static let delete = DragOperations(rawValue: 32)

    /// What Finder (and any ordinary file drag) offers with no key held.
    public static let everything: DragOperations = [.copy, .link, .generic, .move]
}

/// Move or copy.
public enum DropMode: Sendable, Equatable {
    case move, copy
}

/// Why a drop copies although the user did not say so, or moves although it could copy.
public enum DropReason: Sendable, Equatable {
    /// ⌥ is held (or the source only offers to copy): copy.
    case option
    /// ⌘ is held (or the source only offers to move): move — even to another disk.
    case command
    /// The items come from another app (Finder, Mail…): they are copied, the originals stay.
    case foreign
    /// The items live on another volume than the folder: a drag to another disk copies, as in Finder.
    case otherVolume
}

/// The outcome of choosing: the mode and what made it so (`nil` = the plain default, a move on the same volume).
public struct DropChoice: Sendable, Equatable {
    public var mode: DropMode
    public var reason: DropReason?

    public init(mode: DropMode, reason: DropReason? = nil) {
        self.mode = mode
        self.reason = reason
    }
}

public enum DropRules {
    /// Move or copy? Finder's rules (and Hap's `chooseMode`):
    /// - ⌥ copies (the mask then offers only `copy`); ⌘ moves, even across volumes (the mask then offers no `copy`);
    /// - a drag that was not started here copies (Finder, Mail, Safari: the originals are theirs);
    /// - a drag to another volume copies;
    /// - otherwise it moves.
    /// `nil` = nothing this app does is on offer (only `link`, ⌃ — Super Explorer makes no aliases by dragging): the drop is refused.
    public static func choose(offered: DragOperations, isOwnDrag: Bool, crossesVolumes: Bool) -> DropChoice? {
        let canCopy = offered.contains(.copy)
        let canMove = !offered.isDisjoint(with: [.move, .generic])
        switch (canCopy, canMove) {
        case (false, false): return nil
        case (true, false): return DropChoice(mode: .copy, reason: .option)
        case (false, true): return DropChoice(mode: .move, reason: .command)
        case (true, true):
            if !isOwnDrag { return DropChoice(mode: .copy, reason: .foreign) }
            if crossesVolumes { return DropChoice(mode: .copy, reason: .otherVolume) }
            return DropChoice(mode: .move)
        }
    }
}

// MARK: - file identity

/// Who a file is, whatever its path says: the volume (`st_dev`) and the inode on it.
public struct FileIdentity: Hashable, Sendable {
    public let device: Int32
    public let inode: UInt64

    public init(device: Int32, inode: UInt64) {
        self.device = device
        self.inode = inode
    }

    /// `lstat`: a symlink is itself, not what it points at (a dragged link is the link).
    public static func ofLink(at url: URL) -> FileIdentity? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? FileIdentity(info) : nil
    }

    /// `stat`: a symlink is what it points at (a folder reached through a link is that folder).
    public static func of(at url: URL) -> FileIdentity? {
        var info = stat()
        return stat(url.path, &info) == 0 ? FileIdentity(info) : nil
    }

    fileprivate init(_ info: stat) {
        self.init(device: info.st_dev, inode: UInt64(info.st_ino))
    }
}

/// Why a drop is not offered at all (no highlight, no badge, nothing happens when it is let go).
public enum DropRefusal: Sendable, Equatable {
    /// Nothing was dragged (the pasteboard holds no file URL).
    case nothingDragged
    /// The target is not a folder on disk (a file, a package, a folder that is gone).
    case notAFolder
    /// Every dragged item is in that folder already: dropping it there does nothing.
    case alreadyThere
    /// A dragged folder holds the target (or is the target): it cannot go into itself.
    case intoItself
    /// The source offers nothing this app does with files (only an alias, ⌃).
    case unsupportedOperation
}

/// What a drop onto a folder would act on.
public struct DropResolution: Sendable, Equatable {
    /// The dragged items the drop acts on — the ones not in the folder already — in the order they were dragged. Empty = refused.
    public var items: [URL]
    /// At least one of `items` is on another volume than the folder.
    public var crossesVolumes: Bool
    public var refusal: DropRefusal?

    public init(items: [URL], crossesVolumes: Bool, refusal: DropRefusal?) {
        self.items = items
        self.crossesVolumes = crossesVolumes
        self.refusal = refusal
    }

    public var isAccepted: Bool { refusal == nil && !items.isEmpty }
}

/// What a drag carries, looked up once (a drag asks about every folder it passes over, up to 60 times a second): who each item is,
/// who holds it and on which volume it is. `resolve(into:)` then answers for one folder with one `stat` and a walk up its parents.
public struct DropSourceFacts: Sendable {
    struct Item: Sendable {
        let url: URL
        let identity: FileIdentity?
        let parent: FileIdentity?
        let isDirectory: Bool
    }

    let items: [Item]  // (internal: `GroupDropRules` splits a drag into its folders and the rest)
    /// The identities of the dragged folders (a folder that holds the target, or is it, cannot take the drop).
    private let folders: Set<FileIdentity>

    /// `urls` in drag order, repeats collapsed (by normalised path), items inside another dragged item left out (a folder dragged
    /// together with one of its own children takes the child along — it is not a second thing to move).
    public init(urls: [URL]) {
        var seen = Set<String>()
        let unique = urls.filter { $0.isFileURL }.map(\.fileNormalized).filter { seen.insert($0.path.precomposedStringWithCanonicalMapping).inserted }
        var parents: [String: FileIdentity?] = [:]
        var built: [Item] = []
        built.reserveCapacity(unique.count)
        for url in unique {
            var info = stat()
            let found = lstat(url.path, &info) == 0
            let parentPath = url.deletingLastPathComponent().path
            let parent: FileIdentity?
            if let known = parents[parentPath] {
                parent = known
            } else {
                parent = FileIdentity.of(at: URL(fileURLWithPath: parentPath))
                parents[parentPath] = parent
            }
            built.append(
                Item(
                    url: url, identity: found ? FileIdentity(info) : nil, parent: parent,
                    isDirectory: found && (info.st_mode & S_IFMT) == S_IFDIR))
        }
        items = Self.withoutNested(built)
        folders = Set(items.filter(\.isDirectory).compactMap(\.identity))
    }

    /// Nothing dragged that exists or can be told apart.
    public var isEmpty: Bool { items.isEmpty }
    public var urls: [URL] { items.map(\.url) }

    /// Drop every item that lies inside another dragged FOLDER. A path prefix test finds the candidates (cheap for thousands of
    /// items) and the file system confirms: the folder must really be an ancestor of the item.
    private static func withoutNested(_ all: [Item]) -> [Item] {
        let folders = all.filter(\.isDirectory)
        guard !folders.isEmpty, all.count > 1 else { return all }
        let prefixes = folders.map { $0.url.pathComponents }
        return all.filter { item in
            let own = item.url.pathComponents
            for (folder, parts) in zip(folders, prefixes) where parts.count < own.count && Array(own.prefix(parts.count)) == parts {
                if let ancestor = folder.identity, Self.walkUpHitsAny(item.url.deletingLastPathComponent(), in: [ancestor]) { return false }
            }
            return true
        }
    }

    /// What a drop onto `destination` would act on.
    public func resolve(into destination: URL) -> DropResolution {
        guard !items.isEmpty else { return DropResolution(items: [], crossesVolumes: false, refusal: .nothingDragged) }
        var info = stat()
        guard stat(destination.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            return DropResolution(items: [], crossesVolumes: false, refusal: .notAFolder)
        }
        let target = FileIdentity(info)
        // the target is a dragged folder, or lies inside one: that folder would go into itself
        if !folders.isEmpty {
            if folders.contains(target) || Self.walkUpHitsAny(destination, in: folders) {
                return DropResolution(items: [], crossesVolumes: false, refusal: .intoItself)
            }
        }
        var acting: [URL] = []
        var crosses = false
        for item in items {
            if item.parent == target { continue }  // already there
            acting.append(item.url)
            if let identity = item.identity, identity.device != target.device { crosses = true }
        }
        guard !acting.isEmpty else { return DropResolution(items: [], crossesVolumes: false, refusal: .alreadyThere) }
        return DropResolution(items: acting, crossesVolumes: crosses, refusal: nil)
    }

    /// Is `folder` one of the items `identities` names, or somewhere inside one? Compared by identity while walking up, so it holds
    /// however the paths are spelled.
    private static func walkUpHitsAny(_ folder: URL, in identities: Set<FileIdentity>) -> Bool {
        var current = URL(fileURLWithPath: folder.realPath)
        while true {
            if let id = FileIdentity.of(at: current), identities.contains(id) { return true }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path || current.path == "/" { return false }
            current = parent
        }
    }
}

// MARK: - the whole decision

/// Everything a drop onto one folder comes to: refused, or this many items moved / copied.
public enum DropDecision: Sendable, Equatable {
    case refuse(DropRefusal)
    case accept(items: [URL], choice: DropChoice)

    public var isAccepted: Bool {
        if case .accept = self { return true }
        return false
    }

    /// Decide a drop of the dragged items onto `destination`.
    /// - Parameters:
    ///   - offered: the mask the source offers right now (already narrowed by the modifier keys).
    ///   - isOwnDrag: the drag started in this app (`NSDraggingInfo.draggingSource != nil`, or the drag session the app tracks).
    public static func decide(facts: DropSourceFacts, into destination: URL, offered: DragOperations, isOwnDrag: Bool) -> DropDecision {
        let resolution = facts.resolve(into: destination)
        if let refusal = resolution.refusal { return .refuse(refusal) }
        guard let choice = DropRules.choose(offered: offered, isOwnDrag: isOwnDrag, crossesVolumes: resolution.crossesVolumes) else {
            return .refuse(.unsupportedOperation)
        }
        return .accept(items: resolution.items, choice: choice)
    }
}
