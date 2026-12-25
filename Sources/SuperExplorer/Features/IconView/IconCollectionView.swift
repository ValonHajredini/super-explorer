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
    /// A tile whose name is being edited has left the screen, or is about to show another file (X28).
    var onNameLosesTile: ((IconItemView) -> Void)?
    /// Drag and drop (D1, `Features/DragDrop`): the files dragged out of the tiles, the drops onto them, spring-loading.
    var dragDrop: GridDragDrop?
    /// Does a rubber band (this view's coordinates) touch the icon or the name of the item at this place (MS1)?
    var touchesFile: ((IndexPath, NSRect) -> Bool)?
    /// Type to select (X14): the entries whose names are searched (in the order of the tiles), and what to do with the item a typed
    /// word picks — select it through the model and bring it into view. Both are the controller's; with neither, keys pass on.
    var typeSelectEntries: (() -> [FileEntry])?
    var onTypeSelect: ((Int) -> Void)?
    private let typeSelect = GridTypeSelect()

    /// The item whose icon or name is at `point` — nil in a tile's margins and around a short name: those are background, as
    /// in Finder, so a press there selects nothing and drags nothing. (A collection view asks the item view's `hitTest` the
    /// same question for its own selection, rubber band and drag; this is the answer for the code here that looks by frame.)
    func fileIndexPath(at point: NSPoint) -> IndexPath? {
        guard let hit = indexPathForItem(at: point) else { return nil }
        if let tile = item(at: hit)?.view as? IconItemView, !tile.isOnFile(tile.convert(point, from: self)) { return nil }
        return hit
    }

    /// Where the running press on the background began, and the rubber band it has grown into.
    private var bandOrigin: NSPoint?
    private(set) var bandRect: NSRect?

    /// May the running rubber band take this item? (Yes when there is no rubber band.) The collection view's own band takes
    /// every cell it touches; Finder's takes the files whose icon or name it touches.
    func bandTouches(_ indexPath: IndexPath) -> Bool {
        guard let bandRect else { return true }
        return touchesFile?(indexPath, bandRect) ?? true
    }

    private func growBand(to event: NSEvent) {
        guard let origin = bandOrigin else { return }
        let point = convert(event.locationInWindow, from: nil)
        if bandRect == nil, hypot(point.x - origin.x, point.y - origin.y) < 1 { return }
        bandRect = NSRect(x: min(origin.x, point.x), y: min(origin.y, point.y), width: abs(point.x - origin.x), height: abs(point.y - origin.y))
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Typing a name selects the first item that starts with it, else the nearest one (X14). Everything else — arrows, ⇧-arrows,
    /// Return, ⌘ shortcuts — is the collection view's / the key router's, as before.
    override func keyDown(with event: NSEvent) {
        guard let entries = typeSelectEntries?(), onTypeSelect != nil,
            case .typed(let index) = typeSelect.handle(event, count: entries.count, name: { entries[$0].name })
        else {
            super.keyDown(with: event)
            return
        }
        if let index { onTypeSelect?(index) }
    }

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
        let point = convert(event.locationInWindow, from: nil)
        let hit = fileIndexPath(at: point)
        bandOrigin = hit == nil ? point : nil
        bandRect = nil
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

    override func mouseDragged(with event: NSEvent) {
        growBand(to: event)
        super.mouseDragged(with: event)
        // the band grew over items it had already highlighted: their look follows what it touches now
        if bandRect != nil { for case let item as IconItem in visibleItems() { item.refreshSelection() } }
    }

    override func mouseUp(with event: NSEvent) {
        growBand(to: event)
        defer {
            bandOrigin = nil
            bandRect = nil
        }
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

    // an arrow key with nothing selected (a press on the empty room of the grid leaves it so) starts at an end of the grid, as in Finder;
    // the collection view does nothing then, and the keys seem dead although the grid has the keyboard (X28)
    override func moveLeft(_ sender: Any?) { if !startSelection(.left) { super.moveLeft(sender) } }
    override func moveRight(_ sender: Any?) { if !startSelection(.right) { super.moveRight(sender) } }
    override func moveUp(_ sender: Any?) { if !startSelection(.up) { super.moveUp(sender) } }
    override func moveDown(_ sender: Any?) { if !startSelection(.down) { super.moveDown(sender) } }

    private func startSelection(_ direction: GridSelection.Direction) -> Bool {
        guard selectionIndexPaths.isEmpty, let onTypeSelect,
            let index = GridSelection.start(direction, count: typeSelectEntries?().count ?? 0)
        else { return false }
        onTypeSelect(index)
        return true
    }

    override func moveLeftAndModifySelection(_ sender: Any?) { onExtend?(.left) }
    override func moveRightAndModifySelection(_ sender: Any?) { onExtend?(.right) }
    override func moveUpAndModifySelection(_ sender: Any?) { onExtend?(.up) }
    override func moveDownAndModifySelection(_ sender: Any?) { onExtend?(.down) }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let hit = fileIndexPath(at: point)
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

/// While a name is being typed a Space is part of it, not Quick Look's (`QuickLookTypeSelect`). The gallery's strip inherits this.
extension IconCollectionView: TypeSelectsWithSpaces {
    var typeSelectInProgress: Bool { typeSelectEntries != nil && typeSelect.isTyping }
}
