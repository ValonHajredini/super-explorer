import AppKit
import SuperExplorerCore

/// The grid's collection view. Selection, rubber-band, ⌘/⇧ clicks and arrow-key navigation in two dimensions are
/// `NSCollectionView`'s own; this adds what the list also has: the first click works in an inactive window, a double-click
/// opens, and the right-click menu comes from the `contextMenuItems` contributions.
class IconCollectionView: NSCollectionView {  // not final: the gallery's strip (V3) is one with another layout
    /// Builds the context menu for a right-click on the item at `indexPath` (`nil` = empty space).
    var menuProvider: ((IndexPath?) -> NSMenu?)?
    /// Called after a double-click on an item (the selection is already the clicked item).
    var onOpen: (() -> Void)?
    /// A plain ⇧-click on an item: select everything from the anchor to it (the collection view would only add the one item).
    var onRangeClick: ((IndexPath) -> Void)?
    /// A mouse press has been handled by the collection view (selection, rubber band…): what it hit and the modifiers.
    var onPressed: ((IndexPath?, NSEvent.ModifierFlags) -> Void)?
    /// ⇧ + an arrow key: grow the selection in reading order.
    var onExtend: ((GridSelection.Direction) -> Void)?
    /// Called after the selection was changed by something the controller did not do itself (the menu selecting an item).
    var onSelectionChanged: (() -> Void)?
    /// Drag and drop (D1, `Features/DragDrop`): the files dragged out of the tiles, the drops onto them, spring-loading.
    var dragDrop: GridDragDrop?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        super.draggingExited(sender)
        dragDrop?.draggingExited()  // D1: the drop frame and the spring blink go
    }

    /// The tiles on screen, in reading order, as the list's children. (AppKit wraps each item in an empty group of its own, which
    /// VoiceOver would stop on before the tile and which carries no frame; the tile itself is the element.)
    override func accessibilityChildren() -> [Any]? {
        // a control's accessibility element is its cell: `unignoredChildren` finds it (the pull-down then says "menu button")
        NSAccessibility.unignoredChildren(from: (headerParts?() ?? []).filter { $0.window != nil })
            + visibleItems()
            .compactMap { item in indexPath(for: item).map { ($0, item.view) } }
            .sorted { $0.0 < $1.0 }
            .map(\.1)
    }

    /// The header's elements (the count line, the sort pull-down, the section's title), before the tiles in reading order.
    var headerParts: (() -> [NSView])?

    override func mouseDown(with event: NSEvent) {
        let hit = indexPathForItem(at: convert(event.locationInWindow, from: nil))
        let flags = event.modifierFlags.intersection([.shift, .command, .option, .control])
        if let hit, flags == [.shift] {
            onRangeClick?(hit)
            return
        }
        // a plain click on a tile that is part of a multi-selection selects just that tile — when the button comes up without the
        // mouse having moved (a drag takes the whole selection along instead). The collection view does not do this itself.
        pendingCollapse = (flags.isEmpty && hit.map { selectionIndexPaths.count > 1 && selectionIndexPaths.contains($0) } == true)
            ? (hit!, event.locationInWindow) : nil
        // runs the selection and the rubber band
        super.mouseDown(with: event)
        onPressed?(hit, flags)
        if event.clickCount == 2, hit != nil { onOpen?() }
    }

    override func mouseUp(with event: NSEvent) {
        if let pending = pendingCollapse {
            pendingCollapse = nil
            let moved = hypot(event.locationInWindow.x - pending.point.x, event.locationInWindow.y - pending.point.y)
            if moved < 4, selectionIndexPaths.count > 1, selectionIndexPaths.contains(pending.item) {
                selectionIndexPaths = [pending.item]
                onSelectionChanged?()
            }
        }
        super.mouseUp(with: event)
    }

    private var pendingCollapse: (item: IndexPath, point: NSPoint)?

    override func moveLeftAndModifySelection(_ sender: Any?) { onExtend?(.left) }
    override func moveRightAndModifySelection(_ sender: Any?) { onExtend?(.right) }
    override func moveUpAndModifySelection(_ sender: Any?) { onExtend?(.up) }
    override func moveDownAndModifySelection(_ sender: Any?) { onExtend?(.down) }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let hit = indexPathForItem(at: point)
        // right-clicking an unselected item selects it first (Finder); on empty space the selection is dropped
        if let hit {
            if !selectionIndexPaths.contains(hit) {
                selectionIndexPaths = [hit]
                onSelectionChanged?()
            }
        } else if !selectionIndexPaths.isEmpty {
            deselectAll(nil)
            onSelectionChanged?()
        }
        return menuProvider?(hit)
    }
}

/// The slow-click rename (F1) asks which entry's NAME is under the mouse: the tile's name, never its picture.
extension IconCollectionView: EntryNameHitTesting {
    func entryNameURL(atWindowPoint point: NSPoint) -> URL? {
        guard let hit = indexPathForItem(at: convert(point, from: nil)), let item = item(at: hit) as? IconItem, let entry = item.entry else { return nil }
        return item.tile.isOnName(windowPoint: point) ? entry.url : nil
    }
}
