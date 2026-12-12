import AppKit
import SuperExplorerCore

/// **Drag and drop for the gallery's strip (D2)** — V3's strip is an `IconCollectionView` of one row, so it is the icon grid's adapter
/// (`GridDragDrop`) with three differences: the tiles are `GalleryItem`s (their look for "a drag is over this folder" is the selection's
/// backdrop and ring), the strip scrolls sideways, and the drag image of a tile is its thumbnail (the tile's ring and backdrop stay behind).
///
/// - *out* — every tile drags (the selection when the tile is part of it, else just the tile), as file URLs with the system drag image.
///   The big preview drags too (`PreviewDragOut`).
/// - *in* — a folder tile under the pointer takes the items into that folder; the strip's empty space — and, through the gallery's
///   background (`GalleryDropZone`), the preview and the caption — means the pane's folder. An empty folder has no tile at all: there the
///   proposal is "before the first", and AppKit asks for the gap indicator — `GalleryViewController` answers that with an empty view
///   (`GalleryViewController+DragDrop.swift`; answering it with nothing, or with a header, kills the app).
@MainActor
final class GalleryDragDrop: GridDragDrop {
    override var scrollPosition: NSCollectionView.ScrollPosition { .nearestHorizontalEdge }

    /// The strip's drop frame is the gallery's: a drop on the strip's empty space and one on the preview both mean the pane's folder.
    override func dropFrameRect(host: NSView, scroll: NSScrollView) -> NSRect { host.safeAreaRect }

    override func refreshHighlightedTiles() {
        for case let item as GalleryItem in (dropView as? NSCollectionView)?.visibleItems() ?? [] { item.refreshSelection() }
    }
}

/// The gallery's background takes the drop that the strip does not: a drop on the big preview or the caption goes into the pane's folder
/// (the same answer as the strip's empty space), framed in the accent colour like the list's and the grid's. The strip, a registered view
/// of its own, still gets what is over it first (AppKit picks the deepest view that registered for the types).
@MainActor
final class GalleryDropZone {
    private weak var host: NSView?
    private let context: PaneContext
    private var frameView: DropFrameView?
    private(set) var lastOperation: NSDragOperation = []

    init(host: NSView, context: PaneContext) {
        self.host = host
        self.context = context
        host.registerForDraggedTypes([.fileURL])
    }

    func entered(_ info: NSDraggingInfo) -> NSDragOperation { updated(info) }

    func updated(_ info: NSDraggingInfo) -> NSDragOperation {
        let decision = FileDrop.shared.decide(info, into: context.pane.path)
        guard case .accept(let items, _) = decision else {
            show(false)
            lastOperation = []
            return []
        }
        info.numberOfValidItemsForDrop = items.count
        show(true)
        lastOperation = FileDrop.shared.operation(for: decision)
        return lastOperation
    }

    func exited() {
        show(false)
        lastOperation = []
    }

    func perform(_ info: NSDraggingInfo) -> Bool {
        show(false)
        let folder = context.pane.path
        return FileDrop.shared.perform(FileDrop.shared.decide(info, into: folder), into: folder, in: context.window)
    }

    private func show(_ on: Bool) {
        guard let host else { return }
        if on, frameView == nil {
            let frame = DropFrameView(frame: .zero)
            host.addSubview(frame, positioned: .above, relativeTo: nil)
            frameView = frame
        }
        if on, let frameView {
            // the gallery runs under the toolbar: the frame hugs what is visible beside the safe area
            frameView.frame = host.safeAreaRect.insetBy(dx: 3, dy: 3)
        }
        frameView?.isHidden = !on
    }

    var state: [String: Any] { ["operation": FileDrop.name(lastOperation), "frame": frameView.map { !$0.isHidden } ?? false] }
}
