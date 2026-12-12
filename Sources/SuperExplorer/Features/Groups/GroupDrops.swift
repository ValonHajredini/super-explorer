import AppKit
import Observation
import SuperExplorerCore
import SwiftUI
import UniformTypeIdentifiers

// Dragging and groups (D2; Hap's E7.3). Three drops mean something to a group; the rules are Core (`GroupDropRules`, `GroupDrag`), this is
// how the views take them. Nothing here changes what a plain drop on a folder does — that is D1's, and it moves.
//
// 1. ⌥⌘ + folders dropped on a folder of the list / icon grid / gallery → a group of the two (`GroupDropGesture`, installed as the
//    `FolderGestures.handler` of D1's adapters).
// 2. Anything dropped on a group's tile in the "Groups in <folder>" strip → its folders JOIN the group, everything else MOVES into the
//    group's first folder (`GroupTileDrop`).
// 3. A folder dropped on the popover's "Add Folder · or drop one here" → it joins the group (`GroupAddFolderDrop`).
//
// A group is a way of SHOWING folders: joining one is a reference, nothing moves on disk.

// MARK: - 1 · ⌥⌘ on a folder makes a group

@MainActor
final class GroupDropGesture: FolderDropGesture {
    /// ⌥⌘ — Finder's alias gesture, which this app never uses (it makes no aliases by dragging). ⌘ alone is "move, even to another disk",
    /// ⌥ alone "copy" and ⌃ "alias": all D1's. Hap made a group with ⌘ (or ⌃) held; here those are taken, so the pair is.
    static func isHeld(_ flags: NSEvent.ModifierFlags) -> Bool { flags.contains(.option) && flags.contains(.command) }

    func offer(_ info: NSDraggingInfo, onto folder: FileEntry, in context: PaneContext) -> FolderGestureOffer? {
        guard Self.isHeld(FileDrop.shared.modifiers) else { return nil }
        let pane = context.pane
        // groups live in the folder a pane lists, over its list / grid / gallery (not the column view, not search results); a folder that
        // is not listed in the pane's own folder (a hit, a parent column) cannot be made into a group of it
        guard GroupViews.hidesHeldFolders(viewMode: pane.viewMode), GroupsActions.showsGroups(pane), folder.url.parentFolder == pane.path.fileNormalized else {
            return nil
        }
        guard case .make(let target, let dropped) = GroupDropRules.make(facts: FileDrop.shared.facts(for: info), onto: folder.url) else { return nil }
        // the cursor says "a reference, nothing moves": an alias cue when the source offers one, else the neutral cursor
        let operation = FolderGestures.referenceOperation(offered: info.draggingSourceOperationMask, isOwnDrag: FileDrop.shared.isOwn(info))
        guard !operation.isEmpty else { return nil }
        return FolderGestureOffer(operation: operation, items: dropped, name: "make-group") {
            let name = GroupDrag.name(target: target.lastPathComponent, dropped: dropped.map(\.lastPathComponent))
            let group = GroupsStore.shared.create(name: name, parent: pane.path, folders: [target] + dropped)
            // as File ▸ New Group with Selection: the popover opens with the name ready to be typed over
            GroupsWindowState.state(for: context.window).open(group.id, in: context.paneID, rename: true)
            return true
        }
    }
}

// MARK: - what a drag over a tile shows

/// Which tile a drag is lit on: the strip's tile of a group that takes the drop, or the popover's "Add Folder" tile.
@MainActor
@Observable
final class GroupDropHighlight {
    static let shared = GroupDropHighlight()

    private(set) var tile: String?
    private(set) var addTile: String?
    @ObservationIgnored private(set) var lastOperation = "none"

    private init() {}

    func setTile(_ id: String?) { if tile != id { tile = id } }
    func setAddTile(_ id: String?) { if addTile != id { addTile = id } }
    func setOperation(_ operation: DropOperation) {
        switch operation {
        case .copy: lastOperation = "copy"
        case .move: lastOperation = "move"
        case .forbidden: lastOperation = "none"
        default: lastOperation = "cancel"
        }
    }

    var state: [String: Any] { ["tile": tile ?? "", "addTile": addTile ?? "", "operation": lastOperation] }
}

/// What the drag in flight carries, split once per drag (the drag pasteboard's `changeCount` moves with every new drag).
@MainActor
enum GroupDragFacts {
    private static var cache: (board: NSPasteboard.Name, count: Int, facts: GroupDropRules.TileFacts, urls: [URL], folders: [URL])?

    static func current() -> (facts: GroupDropRules.TileFacts, urls: [URL], folders: [URL]) {
        let board = FileDrop.shared.dragPasteboard
        if let cache, cache.board == board.name, cache.count == board.changeCount { return (cache.facts, cache.urls, cache.folders) }
        let drag = FileDrop.shared.currentDrag()
        let facts = GroupDropRules.TileFacts(drag.facts)
        let folders = GroupsActions.folders(among: drag.urls)
        cache = (board.name, board.changeCount, facts, drag.urls, folders)
        return (facts, drag.urls, folders)
    }
}

/// The operation a drop that moves nothing answers (folders joining a group). A drag of this app's own: a move when the source offers
/// one (the plain cursor), else a copy. **Another app's drag is always answered `copy`**: a source is told what the drop did, and
/// "moved" would tell Finder its folder left — it did not, it is only shown in a group — so no other app is ever told that about an
/// item that stays where it is (as everywhere in this app, what is not provably our own drag never moves).
@MainActor
private func referenceProposal(isOwnDrag: Bool) -> DropProposal {
    guard isOwnDrag else { return DropProposal(operation: .copy) }
    let offered = FileDrop.shared.offeredOperations(from: nil)
    return DropProposal(operation: offered.isDisjoint(with: [.move, .generic]) && offered.contains(.copy) ? .copy : .move)
}

// MARK: - 2 · a drop on a group's tile

@MainActor
struct GroupTileDrop: DropDelegate {
    let groupID: String
    let window: WindowContext

    private var decision: GroupDropRules.TileDecision {
        guard let group = GroupsStore.shared.group(groupID) else { return .refuse(.nothingToDo) }
        let drag = GroupDragFacts.current()
        return GroupDropRules.tile(
            facts: drag.facts, group: group, offered: FileDrop.shared.offeredOperations(from: nil), isOwnDrag: FileDrop.shared.isOwn(urls: drag.urls))
    }

    private func proposal(for plan: GroupDropRules.TilePlan) -> DropProposal {
        if case .accept(_, let choice)? = plan.move { return DropProposal(operation: choice.mode == .copy ? .copy : .move) }
        return referenceProposal(isOwnDrag: FileDrop.shared.isOwn(urls: GroupDragFacts.current().urls))
    }

    func validateDrop(info: DropInfo) -> Bool { decision.isAccepted }

    func dropEntered(info: DropInfo) {
        if decision.isAccepted { GroupDropHighlight.shared.setTile(groupID) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard case .accept(let plan) = decision else {
            GroupDropHighlight.shared.setTile(nil)
            GroupDropHighlight.shared.setOperation(.forbidden)
            return DropProposal(operation: .forbidden)
        }
        GroupDropHighlight.shared.setTile(groupID)
        let answer = proposal(for: plan)
        GroupDropHighlight.shared.setOperation(answer.operation)
        return answer
    }

    func dropExited(info: DropInfo) {
        if GroupDropHighlight.shared.tile == groupID { GroupDropHighlight.shared.setTile(nil) }
    }

    func performDrop(info: DropInfo) -> Bool {
        GroupDropHighlight.shared.setTile(nil)
        guard case .accept(let plan) = decision, let group = GroupsStore.shared.group(groupID) else { return false }
        if !plan.add.isEmpty {
            // a reference: the folders join the group (and leave any other), nothing moves on disk
            FileDrop.shared.record("group-add", urls: plan.add, folder: PathUtil.url(group.parent))
            GroupsStore.shared.add(plan.add, to: groupID)
        }
        if let move = plan.move, let first = group.folders.first {
            FileDrop.shared.perform(move, into: PathUtil.url(first.path), in: window)
        }
        return true
    }
}

extension View {
    /// A group's tile takes drops (D2).
    func takesGroupDrops(_ group: FolderGroup, in context: PaneContext) -> some View {
        onDrop(of: [UTType.fileURL], delegate: GroupTileDrop(groupID: group.id, window: context.window))
    }
}

// MARK: - 3 · a folder dropped on "Add Folder · or drop one here"

@MainActor
struct GroupAddFolderDrop: DropDelegate {
    let groupID: String

    /// The dragged folders the group does not hold yet (a file or a package is ignored; a group holds a folder once).
    private var folders: [URL] {
        guard let group = GroupsStore.shared.group(groupID) else { return [] }
        let held = Set(group.folders.map { GroupBook.key($0.path) })
        return GroupDragFacts.current().folders.filter { !held.contains(GroupBook.key($0.path)) }
    }

    func validateDrop(info: DropInfo) -> Bool { !folders.isEmpty }

    func dropEntered(info: DropInfo) {
        if !folders.isEmpty { GroupDropHighlight.shared.setAddTile(groupID) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard !folders.isEmpty else {
            GroupDropHighlight.shared.setAddTile(nil)
            GroupDropHighlight.shared.setOperation(.forbidden)
            return DropProposal(operation: .forbidden)
        }
        GroupDropHighlight.shared.setAddTile(groupID)
        let answer = referenceProposal(isOwnDrag: FileDrop.shared.isOwn(urls: GroupDragFacts.current().urls))
        GroupDropHighlight.shared.setOperation(answer.operation)
        return answer
    }

    func dropExited(info: DropInfo) {
        if GroupDropHighlight.shared.addTile == groupID { GroupDropHighlight.shared.setAddTile(nil) }
    }

    func performDrop(info: DropInfo) -> Bool {
        GroupDropHighlight.shared.setAddTile(nil)
        let adding = folders
        guard !adding.isEmpty, let group = GroupsStore.shared.group(groupID) else { return false }
        FileDrop.shared.record("group-add", urls: adding, folder: PathUtil.url(group.parent))
        GroupsStore.shared.add(adding, to: groupID)
        return true
    }
}
