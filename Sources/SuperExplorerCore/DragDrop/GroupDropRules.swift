import Foundation

// Dragging and groups (D2; Hap's E7.3). Two drops that mean something to a group — pure rules, no AppKit, tested in
// `GroupDropRulesTests`. Like every drop decision of D1, **who is who is decided by the file system (st_dev + st_ino), never by
// comparing path strings**: a dropped path may be spelled NFD where ours is NFC, `/var/…` where ours is `/private/var/…`, or reach
// the same folder through a link.
//
// - **⌥⌘ and a folder dropped on another folder makes a group** of the two (`make`). A group is a way of SHOWING folders together:
//   nothing moves, so none of D1's move / copy rules apply — only "which folders can be grouped with this one".
// - **A drop on a group's tile** (`tile`): the dragged folders join the group (a reference, nothing moves), every other item moves
//   into the group's FIRST folder with D1's rules (⌥ copies, another app's items and other volumes copy, never overwrites). The
//   split itself is G1's `GroupDrag.plan`.

public enum GroupDropRules {
    /// The dragged items split into real folders and the rest, in drag order. A package (`Foo.app`) is a file here, as everywhere.
    public struct Split: Equatable, Sendable {
        public var folders: [URL]
        public var others: [URL]
    }

    public static func split(_ facts: DropSourceFacts) -> Split {
        var folders: [URL] = []
        var others: [URL] = []
        for item in facts.items {
            if item.isDirectory && !Packages.isPackageName(item.url.lastPathComponent) { folders.append(item.url) } else { others.append(item.url) }
        }
        return Split(folders: folders, others: others)
    }

    // MARK: ⌥⌘ onto a folder — make a group

    /// Why a drop does not make a group.
    public enum MakeRefusal: Sendable, Equatable {
        /// Nothing that exists was dragged.
        case nothingDragged
        /// A file, or a package, is among the dragged items — only folders can be grouped.
        case notAllFolders
        /// The folder under the pointer is not a folder on disk (a file, a package, gone).
        case targetNotAFolder
        /// A dragged folder holds the target (the parent of the folder it would be grouped with).
        case holdsTarget
        /// Nothing but the target itself was dragged.
        case nothingToAdd
    }

    public enum MakeDecision: Sendable, Equatable {
        case refuse(MakeRefusal)
        /// A group of `target` and `dropped` (the dragged folders, the target itself left out, drag order).
        case make(target: URL, dropped: [URL])

        public var isMake: Bool {
            if case .make = self { return true }
            return false
        }
    }

    /// May the dragged items be grouped with the folder `target`? Every dragged item must be a folder; the target itself, if it is
    /// dragged along (a selection that holds it), is simply the group's first folder; a folder that holds the target cannot join it.
    public static func make(facts: DropSourceFacts, onto target: URL) -> MakeDecision {
        guard !facts.isEmpty else { return .refuse(.nothingDragged) }
        var info = stat()
        guard stat(target.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, !Packages.isPackageName(target.lastPathComponent) else {
            return .refuse(.targetNotAFolder)
        }
        let targetID = FileIdentity(device: info.st_dev, inode: UInt64(info.st_ino))
        guard split(facts).others.isEmpty else { return .refuse(.notAllFolders) }
        let dropped = facts.items.filter { $0.identity != targetID }
        guard !dropped.isEmpty else { return .refuse(.nothingToAdd) }
        if holds(Set(dropped.compactMap(\.identity)), target.deletingLastPathComponent()) { return .refuse(.holdsTarget) }
        return .make(target: target.fileNormalized, dropped: dropped.map(\.url))
    }

    /// Is `folder`, or any folder above it, one of `identities`? (By identity while walking up, so it holds however the paths are spelled.)
    private static func holds(_ identities: Set<FileIdentity>, _ folder: URL) -> Bool {
        var current = URL(fileURLWithPath: folder.realPath)
        while true {
            if let id = FileIdentity.of(at: current), identities.contains(id) { return true }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path || current.path == "/" { return false }
            current = parent
        }
    }

    // MARK: onto a group's tile

    /// What a drag carries, split once per drag: the folders and the rest, and the facts of the rest (the part that moves).
    public struct TileFacts: Sendable {
        public let folders: [URL]
        public let others: [URL]
        /// The facts of `others` alone: the folders are references, so a folder among the dragged items never makes the files
        /// "go into themselves" (the first folder of a group may be one of the dragged folders).
        public let othersFacts: DropSourceFacts

        public init(_ facts: DropSourceFacts) {
            let parts = GroupDropRules.split(facts)
            folders = parts.folders
            others = parts.others
            othersFacts = DropSourceFacts(urls: parts.others)
        }
    }

    /// Why a drop on a tile does nothing.
    public enum TileRefusal: Sendable, Equatable {
        case nothingDragged
        /// The group holds every dragged folder already and there is no other item to move.
        case nothingToDo
        /// The source offers nothing this app does with files (only an alias, ⌃).
        case unsupportedOperation
        /// The items that would move are in the group's first folder already, or it is gone, and no folder would join.
        case cannotMove(DropRefusal)
    }

    /// What a drop on a tile does.
    public struct TilePlan: Sendable, Equatable {
        /// Folders that join the group (the ones it does not hold yet); a reference, nothing moves on disk.
        public var add: [URL]
        /// The move / copy of the other items into the group's first folder — D1's decision (`.accept` only); nil = nothing to move.
        public var move: DropDecision?

        public var isEmpty: Bool { add.isEmpty && move == nil }
        /// How many things the drop acts on (the drag's badge).
        public var count: Int { add.count + (move.map { if case .accept(let items, _) = $0 { items.count } else { 0 } } ?? 0) }
    }

    public enum TileDecision: Sendable, Equatable {
        case refuse(TileRefusal)
        case accept(TilePlan)

        public var isAccepted: Bool {
            if case .accept = self { return true }
            return false
        }
    }

    /// Decide a drop on `group`'s tile. `offered` is the mask the source offers right now (narrowed by the modifier keys), `isOwnDrag`
    /// whether the drag started in this app.
    public static func tile(facts: TileFacts, group: FolderGroup, offered: DragOperations, isOwnDrag: Bool) -> TileDecision {
        guard !facts.folders.isEmpty || !facts.others.isEmpty else { return .refuse(.nothingDragged) }
        // an alias-only (⌃) or empty offer does nothing here, as everywhere in this app
        guard !offered.isDisjoint(with: [.copy, .move, .generic]) else { return .refuse(.unsupportedOperation) }
        let plan = GroupDrag.plan(group: group, folders: facts.folders.map(\.path), others: facts.others.map(\.path))
        let add = facts.folders.filter { folder in plan.add.contains(folder.path) }
        var move: DropDecision?
        var why: DropRefusal?
        if let into = plan.into, !plan.move.isEmpty {
            let decision = DropDecision.decide(facts: facts.othersFacts, into: URL(fileURLWithPath: into, isDirectory: true), offered: offered, isOwnDrag: isOwnDrag)
            if case .accept = decision { move = decision } else if case .refuse(let reason) = decision { why = reason }
        }
        let result = TilePlan(add: add, move: move)
        if result.isEmpty {
            if let why { return .refuse(why == .unsupportedOperation ? .unsupportedOperation : .cannotMove(why)) }
            return .refuse(.nothingToDo)
        }
        return .accept(result)
    }
}
