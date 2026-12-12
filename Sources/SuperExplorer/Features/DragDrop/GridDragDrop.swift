import AppKit
import SuperExplorerCore

/// **Drag and drop for the icon grid** (V1's `NSCollectionView`), the same behaviour as the list (`TableDragDrop`): the grid's delegate
/// forwards six calls (`IconViewController+DragDrop.swift`) and the collection view forwards the spring-loading ones.
///
/// - *out* — every tile is draggable; a tile that is part of the selection drags the whole selection, else just itself. The pasteboard
///   writer is the entry's file URL, so the drag goes anywhere files go (Finder, Mail, the Desktop, the Dock's Trash).
/// - *in* — a folder tile under the pointer lights up (`.asDropTarget`: the tile looks selected, Finder's own look); anything else
///   drops into the pane's folder and the whole grid is framed in the accent colour (`DropFrameView`). A drop that would do nothing
///   (the items are already there, a folder into itself) gets neither highlight nor badge. The system's "insertion line between two
///   tiles" never shows: a drop here never reorders, it moves or copies (see "Why ON, never BEFORE" below).
/// - *spring-loading* — held over a folder tile the system's countdown opens it in this pane.
@MainActor
class GridDragDrop: DropSurface {  // not final: the gallery's strip (V3) is a grid of one row with tiles of its own (`GalleryDragDrop`)
    private weak var collectionView: NSCollectionView?
    let context: PaneContext
    let entries: () -> [FileEntry]
    private var frameView: DropFrameView?

    /// The folder tile the drag would drop into (the only tile that looks like a drop target; `IconItem.refreshSelection` asks).
    private(set) var highlighted: URL?
    private var springIndex: IndexPath?
    private var blink: SpringBlinkView?
    private var lastTarget = "none"
    private var lastOperation: NSDragOperation = []

    init(collectionView: NSCollectionView, context: PaneContext, entries: @escaping () -> [FileEntry]) {
        self.collectionView = collectionView
        self.context = context
        self.entries = entries
        collectionView.registerForDraggedTypes([.fileURL])
        collectionView.setDraggingSourceOperationMask(FileDrop.localMask, forLocal: true)
        collectionView.setDraggingSourceOperationMask(FileDrop.outsideMask, forLocal: false)
        DropSurfaces.shared.register(self)
    }

    var paneID: PaneID { context.paneID }
    var dropView: NSView { collectionView ?? NSView() }

    // MARK: dragging out

    func pasteboardWriter(forItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        let list = entries()
        guard indexPath.item < list.count else { return nil }
        return FileDrop.shared.pasteboardWriter(for: list[indexPath.item].url)
    }

    func dragBegan(_ session: NSDraggingSession, items indexPaths: Set<IndexPath>) {
        let list = entries()
        let urls = indexPaths.sorted().compactMap { $0.item < list.count ? list[$0.item].url : nil }
        FileDrop.shared.dragBegan(urls, session: session, view: collectionView)
    }

    func dragEnded(operation: NSDragOperation) {
        FileDrop.shared.dragEnded(operation: operation, in: context.window)
        clearSpring()
        showFrame(false)
        setHighlighted(nil)
    }

    // MARK: dropping in

    private func index(under info: NSDraggingInfo) -> IndexPath? {
        guard let collectionView else { return nil }
        return collectionView.indexPathForItem(at: collectionView.convert(info.draggingLocation, from: nil))
    }

    private func folderEntry(at indexPath: IndexPath?) -> FileEntry? {
        guard let indexPath else { return nil }
        let list = entries()
        return indexPath.item < list.count && list[indexPath.item].isDirectory ? list[indexPath.item] : nil
    }

    /// Why ON, never BEFORE: a "before" proposal makes AppKit open its insertion gap between the tiles — the look of a reorder, and a drop here
    /// never reorders (it moves or copies into a folder). So the proposal is "ON a tile": the folder tile under the pointer when it takes the
    /// drop, else a tile that is not shown as a target (`highlighted` says which tile looks like one) while the drop goes to the pane's folder.
    /// Only an EMPTY grid, which has no tile, is told "before the first". (A "before" once killed the app: the icon view answered AppKit's
    /// request for the gap indicator with its section header — `IconViewController` now answers that kind with an empty view.)
    func validateDrop(
        _ info: NSDraggingInfo, proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
        dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>
    ) -> NSDragOperation {
        let hit = index(under: info)
        // a folder tile under the pointer decides (as in the list): it takes the items, or nothing happens
        if let hit, let folder = folderEntry(at: hit) {
            showFrame(false)
            // a key combination a feature gave a meaning to (G1: ⌥⌘ makes a group) decides first; a plain drop is D1's
            if let offer = FolderGestures.offer(info, onto: folder, in: context) {
                proposedIndexPath.pointee = hit as NSIndexPath
                dropOperation.pointee = .on
                setHighlighted(folder.url)
                info.numberOfValidItemsForDrop = offer.items.count
                lastTarget = "gesture:\(offer.name):\(folder.url.path)"
                lastOperation = offer.operation
                return offer.operation
            }
            let decision = FileDrop.shared.decide(info, into: folder.url)
            guard case .accept(let items, _) = decision else {
                setHighlighted(nil)
                lastTarget = "none"
                lastOperation = []
                return []
            }
            proposedIndexPath.pointee = hit as NSIndexPath
            dropOperation.pointee = .on
            setHighlighted(folder.url)
            info.numberOfValidItemsForDrop = items.count
            lastTarget = "item:\(folder.url.path)"
            lastOperation = FileDrop.shared.operation(for: decision)
            return lastOperation
        }
        // anywhere else: the folder the pane shows
        let decision = FileDrop.shared.decide(info, into: context.pane.path)
        guard case .accept(let items, _) = decision else {
            showFrame(false)
            setHighlighted(nil)
            lastTarget = "none"
            lastOperation = []
            return []
        }
        if entries().isEmpty {
            proposedIndexPath.pointee = IndexPath(item: 0, section: 0) as NSIndexPath
            dropOperation.pointee = .before
        } else {
            proposedIndexPath.pointee = (hit ?? IndexPath(item: 0, section: 0)) as NSIndexPath
            dropOperation.pointee = .on
        }
        setHighlighted(nil)
        info.numberOfValidItemsForDrop = items.count
        showFrame(true)
        lastTarget = "background"
        lastOperation = FileDrop.shared.operation(for: decision)
        return lastOperation
    }

    /// Which tile looks like the drop target changed: the tiles on screen redraw their look.
    private func setHighlighted(_ url: URL?) {
        guard highlighted != url else { return }
        highlighted = url
        refreshHighlightedTiles()
    }

    /// The tiles on screen draw their look again (a subclass with tiles of its own overrides this).
    func refreshHighlightedTiles() {
        for case let item as IconItem in collectionView?.visibleItems() ?? [] { item.refreshSelection() }
    }

    /// Does `entry`'s tile look like the drop target right now?
    func isDropTarget(_ entry: FileEntry?) -> Bool { entry != nil && entry?.url == highlighted }

    func acceptDrop(_ info: NSDraggingInfo, indexPath: IndexPath, operation: NSCollectionView.DropOperation) -> Bool {
        // the same question validation asked, of the same pointer: a folder tile under it, else the pane's folder
        let tile = folderEntry(at: index(under: info))
        clearSpring()
        showFrame(false)
        setHighlighted(nil)
        if let tile, let offer = FolderGestures.offer(info, onto: tile, in: context) { return FolderGestures.perform(offer, onto: tile) }
        let folder = tile?.url ?? context.pane.path
        let decision = FileDrop.shared.decide(info, into: folder)
        return FileDrop.shared.perform(decision, into: folder, in: context.window)
    }

    /// The accent frame around the whole grid: "this drop goes into the folder the window shows".
    private func showFrame(_ on: Bool) {
        guard let collectionView, let scroll = collectionView.enclosingScrollView, let host = scroll.superview else { return }
        if on, frameView == nil {
            let frame = DropFrameView(frame: .zero)
            host.addSubview(frame, positioned: .above, relativeTo: scroll)
            frameView = frame
        }
        if on, let frameView { frameView.frame = dropFrameRect(host: host, scroll: scroll).insetBy(dx: 3, dy: 3) }
        frameView?.isHidden = !on
    }

    /// Where the accent frame goes, in the coordinates of `host` (the scroll view's superview). The scroll view runs under the toolbar and
    /// the status bar (content insets): the frame hugs what is visible between them. The gallery frames its whole area instead.
    func dropFrameRect(host: NSView, scroll: NSScrollView) -> NSRect {
        var rect = scroll.frame
        rect.origin.y += scroll.contentInsets.bottom
        rect.size.height -= scroll.contentInsets.top + scroll.contentInsets.bottom
        return rect
    }

    /// The drag left the grid (or ended): the frame and the spring blink go.
    func draggingExited() {
        showFrame(false)
        setHighlighted(nil)
        clearSpring()
        lastTarget = "none"
        lastOperation = []
    }

    // MARK: spring-loading

    private func springTarget(_ info: NSDraggingInfo) -> (index: IndexPath, entry: FileEntry)? {
        guard let hit = index(under: info), let folder = folderEntry(at: hit), FileDrop.shared.canSpring(info, into: folder.url) else { return nil }
        // a folder that is offered a gesture (⌥⌘: make a group) is the destination, not a way into it
        guard FolderGestures.offer(info, onto: folder, in: context) == nil else { return nil }
        return (hit, folder)
    }

    func springOptions(_ info: NSDraggingInfo) -> NSSpringLoadingOptions {
        guard let target = springTarget(info) else {
            clearSpring()
            return []
        }
        if springIndex != target.index {
            clearSpring()
            springIndex = target.index
            info.resetSpringLoading()
        }
        return .enabled
    }

    func springActivated(_ activated: Bool, _ info: NSDraggingInfo) {
        guard activated, let target = springTarget(info) else { return }
        clearSpring()
        FileDrop.shared.springOpened(target.entry.url)
        context.model.navigate(context.paneID, to: target.entry.url)
        info.resetSpringLoading()
    }

    func springHighlightChanged(_ info: NSDraggingInfo) {
        guard let collectionView, let index = springIndex, let tile = collectionView.item(at: index)?.view else { return }
        let highlight = info.springLoadingHighlight
        if highlight == .none {
            blink?.removeFromSuperview()
            blink = nil
            return
        }
        let view = blink ?? SpringBlinkView()
        blink = view
        if view.superview !== tile {
            tile.addSubview(view)
            view.frame = tile.bounds.insetBy(dx: 1, dy: 1)
        }
        view.isEmphasized = highlight == .emphasized
    }

    func springExited() { clearSpring() }

    private func clearSpring() {
        springIndex = nil
        blink?.removeFromSuperview()
        blink = nil
    }

    // MARK: DropSurface

    /// How a tile is brought on screen for the test seam (the gallery's strip scrolls sideways).
    var scrollPosition: NSCollectionView.ScrollPosition { .nearestVerticalEdge }

    func dragLocation(forEntry url: URL) -> NSPoint? {
        guard let collectionView, let position = entries().firstIndex(where: { $0.url == url.fileNormalized }) else { return nil }
        let path = IndexPath(item: position, section: 0)
        collectionView.scrollToItems(at: [path], scrollPosition: scrollPosition)
        collectionView.layoutSubtreeIfNeeded()
        guard let frame = collectionView.layoutAttributesForItem(at: path)?.frame else { return nil }
        return collectionView.convert(NSPoint(x: frame.midX, y: frame.minY + frame.height * 0.35), to: nil)
    }

    func dragLocationOfBackground() -> NSPoint? {
        guard let collectionView else { return nil }
        let visible = collectionView.visibleRect
        // a point no tile covers: the gutter at the right edge, or below the last row
        let candidates = [
            NSPoint(x: visible.maxX - 4, y: visible.midY), NSPoint(x: visible.midX, y: visible.maxY - 3),
            NSPoint(x: visible.minX + 3, y: visible.midY), NSPoint(x: visible.maxX - 4, y: visible.minY + 60),
        ]
        guard let point = candidates.first(where: { collectionView.indexPathForItem(at: $0) == nil && visible.contains($0) }) else { return nil }
        return collectionView.convert(point, to: nil)
    }

    var dropState: [String: Any] {
        [
            "kind": "grid", "target": lastTarget, "operation": FileDrop.name(lastOperation), "springItem": springIndex?.item ?? -1,
            "blink": blink?.isEmphasized ?? false, "frame": frameView.map { !$0.isHidden } ?? false,
        ]
    }
}

/// The look of a tile a drag is over: like a selected one in the accent colour (the same picture Finder draws for a folder that takes the drop).
extension IconItemView {
    func applyDropTarget() {
        backdrop.fill = NSColor.selectedContentBackgroundColor.withAlphaComponent(0.35)
        pill.fill = .selectedContentBackgroundColor
        nameLabel.textColor = .alternateSelectedControlTextColor
    }
}
