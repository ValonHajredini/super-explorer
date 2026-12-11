import AppKit
import SuperExplorerCore

/// **A drop on a folder that means something else while a key combination is held (D2).** Finder has no gesture for "make a group" — a
/// plain drop on a folder moves into it, and that never changes. A feature that wants a combination of its own (G1's groups: ⌥⌘ and a
/// folder dropped on another folder) registers one handler here; the folder adapters (`TableDragDrop`, `GridDragDrop`, the gallery's
/// strip) ask it first for the folder under the pointer and, when it answers, use its answer in place of D1's move / copy:
///
/// - `validateDrop`: the folder lights up as the drop target and the cursor answers `offer.operation` (a drop that does something on
///   a folder is always lit, one that does nothing is not);
/// - `acceptDrop`: the same question is asked again of the same pointer (the listing, or the keys, may have changed under the drag)
///   and `perform` does it;
/// - spring-loading: a folder that is offered a gesture does not spring open — the user is not on the way into it.
///
/// The drag-and-drop feature knows nothing about groups: it only knows "a handler may claim a drop on a folder".
@MainActor
protocol FolderDropGesture: AnyObject {
    /// What the drag `info` would do dropped on `folder` (an entry of `context`'s pane) with the keys held right now; `nil` = this
    /// gesture is not in play and the drop means what it always means.
    func offer(_ info: NSDraggingInfo, onto folder: FileEntry, in context: PaneContext) -> FolderGestureOffer?
}

struct FolderGestureOffer {
    /// The cursor's answer. Must be something the source offers (AppKit refuses an operation outside its mask).
    let operation: NSDragOperation
    /// What the drop acts on (the drag's count badge is its count; the log lists them).
    let items: [URL]
    /// A short name for the log (`features.dragdrop.log`, event `gesture-<name>`): "make-group".
    let name: String
    /// Do it. Returns whether anything was done.
    let perform: @MainActor () -> Bool
}

@MainActor
enum FolderGestures {
    /// The one handler (G1 installs it at launch; `nil` = no feature claims such a drop).
    static var handler: (any FolderDropGesture)?

    static func offer(_ info: NSDraggingInfo, onto folder: FileEntry?, in context: PaneContext) -> FolderGestureOffer? {
        guard let folder, folder.isDirectory else { return nil }
        return handler?.offer(info, onto: folder, in: context)
    }

    /// Carry an offer out and put it in the log.
    @discardableResult
    static func perform(_ offer: FolderGestureOffer, onto folder: FileEntry) -> Bool {
        FileDrop.shared.record("gesture-\(offer.name)", urls: offer.items, folder: folder.url)
        return offer.perform()
    }

    /// The operation to answer for a drop that moves or copies nothing — a reference — out of what the source offers: an alias cue if
    /// it offers one, else the neutral one, else a move, else a copy. `[]` = the source offers nothing we may answer.
    static func referenceOperation(offered mask: NSDragOperation) -> NSDragOperation {
        for candidate: NSDragOperation in [.link, .generic, .move, .copy] where mask.contains(candidate) { return candidate }
        return []
    }
}
