import AppKit
import SuperExplorerCore

/// The list's table. What differs from a stock `NSTableView`: it takes the first click even in an inactive window (Finder does
/// too), the right-click menu comes from the `contextMenuItems` contributions, and a drag that starts anywhere but a row's icon
/// or name — empty space, the rest of the name cell, the other columns — draws a selection rectangle (Finder's list view does;
/// Hap's E1.8, MS1).
final class ListTableView: NSTableView {
    /// Builds the context menu for a right-click at `row` (−1 = empty space).
    var menuProvider: ((_ row: Int) -> NSMenu?)?
    /// The rectangle ended (or was cancelled) with these rows selected: tell the model.
    var marqueeDidEnd: ((IndexSet) -> Void)?
    /// A row was double-clicked outside its name (where a press may start a rectangle): open the selection, as `doubleAction` does.
    var doubleClicked: ((_ row: Int) -> Void)?

    /// Drag and drop (D1, `Features/DragDrop`): the files dragged out of the rows, the drops onto them, spring-loading.
    var dragDrop: TableDragDrop?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        // right-clicking an unselected row selects it first (Finder); on empty space the selection is dropped
        if row >= 0 {
            if !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
        } else {
            deselectAll(nil)
        }
        return menuProvider?(row)
    }

    // MARK: paging

    // Finder: Page Up / Page Down scroll the list by a page and leave the selection where it is (Home / End do the same, which
    // the table already does); ⌥↑ / ⌥↓ — also stock — are the keys that select the first / last item.
    override func pageDown(_ sender: Any?) { scrollByPage(1) }
    override func pageUp(_ sender: Any?) { scrollByPage(-1) }

    /// The modifiers of the key or mouse event the table is handling right now (empty between events). The selection delegate
    /// reads them to tell "⇧ extends the range" from "⌘ added a row": `NSApp.currentEvent` is the same for a real event but
    /// not for one the test driver hands to the window directly.
    private(set) var handlingModifiers: NSEvent.ModifierFlags = []

    /// Type to select (X14, `GridTypeSelect`): the rows' entries, and what to do with the row a typed word picks. The table's own
    /// type-select is off (`allowsTypeSelect`): it cannot select the row a word began on, and has no nearest name.
    var typeSelectEntries: (() -> [FileEntry])?
    var onTypeSelect: ((Int) -> Void)?
    fileprivate let typeSelect = GridTypeSelect()

    override func keyDown(with event: NSEvent) {
        if let entries = typeSelectEntries?(), onTypeSelect != nil,
            case .typed(let row) = typeSelect.handle(event, count: entries.count, name: { entries[$0].name })
        {
            if let row { onTypeSelect?(row) }
            return
        }
        handlingModifiers = event.modifierFlags
        defer { handlingModifiers = [] }
        // the table itself ignores these two keys; take them by key code so a plain key and fn+↑ / fn+↓ both page
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if modifiers.isEmpty, event.keyCode == 116 || event.keyCode == 121 {
            scrollByPage(event.keyCode == 121 ? 1 : -1)
            return
        }
        super.keyDown(with: event)
    }

    private func scrollByPage(_ direction: CGFloat) {
        guard let scrollView = enclosingScrollView else { return }
        let clip = scrollView.contentView
        let inset = scrollView.contentInsets
        let visible = clip.bounds.height - inset.top - inset.bottom
        let step = max(rowHeight, visible - rowHeight)  // a page, with the last row of it still in view
        let top = -inset.top
        let bottom = max(top, bounds.height - clip.bounds.height + inset.bottom)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: min(max(clip.bounds.minY + direction * step, top), bottom)))
        scrollView.reflectScrolledClipView(clip)
    }

    // MARK: selection rectangle

    /// A press on a row's icon or name is a click on the row and the start of a file drag (D1); anywhere else — the empty
    /// rest of the name cell, the date / kind / size cells, right of the last column, below the last row — it starts a
    /// rectangle, so a drag there never drags a file by mistake (MS1).
    private func startsRectangle(_ event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.control) { return false }  // ⌃-click is a right-click
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        guard row >= 0 else { return true }
        let column = self.column(at: point)
        guard column >= 0 else { return true }
        guard tableColumns[column].identifier.rawValue == ListColumnID.name.rawValue else { return true }
        guard let cell = view(atColumn: column, row: row, makeIfNecessary: false) as? any FileNameCell else { return false }
        return !cell.isOnFile(cell.convert(point, from: self))
    }

    /// **Never override `mouseDown(with:)` in this class.** An `NSTableView` subclass that does — even one that only calls `super` —
    /// gets AppKit's older click handling for EVERY press (measured on macOS 27): a ⌘-click selects on the press instead of the
    /// release, and the second press of a ⌘-double-click toggles the row off again before the double-click action runs (so it
    /// opened the rest of the selection, not the item). So a press that may start a rectangle is sent to a view of its own instead:
    /// while the window looks for the view under a left mouse-down, the table answers with `pressCatcher` when the press starts a
    /// rectangle (`hitTest`); every other press, hit test and event is the stock table's. A press that turns out to be a click goes
    /// on to the table's own `mouseDown` (the very event; its release is still queued). AppKit handles a press handed over like that
    /// the old way too — harmless for a single click, which then selects on the press — so the second press of a double-click is not
    /// handed over: `doubleClicked` opens the selection. (A local event monitor that ran the rectangle before the window saw the press
    /// was tried: AppKit stopped dispatching events after a double-click through it.)
    private lazy var pressCatcher: PressCatcher = {
        let catcher = PressCatcher(frame: .zero)
        catcher.table = self
        addSubview(catcher)
        return catcher
    }()

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard let hit, let window, let event = NSApp.currentEvent, event.type == .leftMouseDown, event.window === window,
            window.attachedSheet == nil, hit === self || (hit.isDescendant(of: self) && !Self.takesItsOwnPresses(hit, below: self)),
            let superview, Self.samePoint(convert(point, from: superview), convert(event.locationInWindow, from: nil)),
            startsRectangle(event)
        else { return hit }
        return pressCatcher
    }

    private static func samePoint(_ a: NSPoint, _ b: NSPoint) -> Bool { abs(a.x - b.x) < 0.5 && abs(a.y - b.y) < 0.5 }

    /// The press `hitTest` sent to `pressCatcher`: a rectangle, or — when it was only a click — the stock table's own handling.
    fileprivate func pressReachedCatcher(_ down: NSEvent) {
        handlingModifiers = down.modifierFlags
        defer { handlingModifiers = [] }
        if trackRectangle(from: down) { return }
        // the second press of a double-click on a row opens it — without AppKit, which, handed a press that the window did not
        // send it, toggles a ⌘-double-clicked row off again with that press and then opens the rest of the selection
        let row = self.row(at: convert(down.locationInWindow, from: nil))
        if down.clickCount >= 2, row >= 0, let doubleClicked {
            if !selectedRowIndexes.contains(row) {
                selectRowIndexes([row], byExtendingSelection: !down.modifierFlags.intersection([.command, .shift]).isEmpty)
            }
            doubleClicked(row)
            return
        }
        mouseDown(with: down)
    }

    /// A control inside a row (a button, a field being edited) handles its own presses.
    private static func takesItsOwnPresses(_ view: NSView, below table: NSView) -> Bool {
        var current: NSView? = view
        while let v = current, v !== table {
            if v is NSText || v is NSButton || v is NSSlider || v is NSSegmentedControl { return true }
            if let field = v as? NSTextField, field.isEditable { return true }
            current = v.superview
        }
        return false
    }

    /// Follow the mouse until it is released: below 4 pt of movement it was only a click, which the stock table then handles
    /// (it gets the very same press, with its release queued right behind it, so click counts, ⌘ / ⇧ and double-click all behave as
    /// they always do — answers `false`); beyond it a translucent rectangle selects the rows it touches, live, scrolling the list
    /// when the pointer leaves it (answers `true`: the press is used up).
    private func trackRectangle(from down: NSEvent) -> Bool {
        let origin = convert(down.locationInWindow, from: nil)
        let base = selectedRowIndexes
        let flags = down.modifierFlags
        let mode: RowSelection.MarqueeMode = flags.contains(.command) ? .toggle : (flags.contains(.shift) ? .add : .replace)
        let overlay = MarqueeView()
        var started = false
        var last = down
        // The stock table selects a row when the button goes DOWN; waiting for the release to learn whether this is a drag would
        // make a click on a date or size cell feel late. A plain press on a row that is not selected selects it now — the
        // release replays the click on a row that is already selected, and a drag starts its rectangle on that very row.
        // (⌘ / ⇧ presses and a press inside the selection wait for the release, as a stock table's do.)
        if mode == .replace {
            let pressed = row(at: origin)
            if pressed >= 0, !base.contains(pressed) {
                window?.makeFirstResponder(self)
                selectRowIndexes([pressed], byExtendingSelection: false)
            }
        }

        func hits(at event: NSEvent) -> IndexSet {
            let point = convert(event.locationInWindow, from: nil)
            let rect = NSRect(
                x: min(origin.x, point.x), y: min(origin.y, point.y), width: abs(point.x - origin.x), height: abs(point.y - origin.y))
            overlay.frame = rect.intersection(bounds)
            let range = rows(in: NSRect(x: bounds.minX, y: rect.minY, width: bounds.width, height: max(rect.height, 1)))
            return range.length > 0 ? IndexSet(integersIn: range.location..<(range.location + range.length)) : []
        }

        let watched: NSEvent.EventTypeMask = [.leftMouseDragged, .leftMouseUp, .keyDown]
        while let window = window {
            // wake up every 30 ms even without a mouse event, to keep scrolling while the pointer rests outside the list. The next
            // event is LOOKED AT first: a release before the rectangle started means a click, and it stays queued for the stock table
            guard
                let event = NSApp.nextEvent(matching: watched, until: Date(timeIntervalSinceNow: 0.03), inMode: .eventTracking, dequeue: false)
            else {
                if started, autoscroll(with: last) { selectRowIndexes(RowSelection.merged(base: base, hits: hits(at: last), mode: mode), byExtendingSelection: false) }
                continue
            }
            if event.type == .leftMouseUp, !started { return false }
            _ = NSApp.nextEvent(matching: watched, until: .distantPast, inMode: .eventTracking, dequeue: true)
            switch event.type {
            case .keyDown where event.keyCode == 53:  // Escape: back to what was selected
                overlay.removeFromSuperview()
                selectRowIndexes(base, byExtendingSelection: false)
                marqueeDidEnd?(selectedRowIndexes)
                // swallow the rest of this press
                while let rest = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true), rest.type != .leftMouseUp {}
                return true
            case .leftMouseDragged:
                last = event
                let point = convert(event.locationInWindow, from: nil)
                if !started {
                    guard hypot(point.x - origin.x, point.y - origin.y) >= 4 else { continue }
                    started = true
                    addSubview(overlay)
                    window.makeFirstResponder(self)
                }
                _ = autoscroll(with: event)
                selectRowIndexes(RowSelection.merged(base: base, hits: hits(at: event), mode: mode), byExtendingSelection: false)
            case .leftMouseUp:
                overlay.removeFromSuperview()
                marqueeDidEnd?(selectedRowIndexes)
                return true
            default:
                continue
            }
        }
        return true  // the window went away mid-press
    }
}

/// Where `ListTableView.hitTest` sends a press that may start a selection rectangle. Never found by geometry (its own hit test
/// answers nil) and draws nothing; it only hands the press back to its table.
private final class PressCatcher: NSView {
    weak var table: ListTableView?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { table?.pressReachedCatcher(event) }
}

/// The rectangle drawn while dragging: Finder's and the icon view's rubber band — a neutral translucent grey with a thin edge, not
/// the accent colour (the rows it touches are already highlighted in it, and a rectangle of the same colour vanishes on them).
/// The label colour is black in the light appearance and white in the dark one, so it reads on both and on selected rows.
private final class MarqueeView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.1).setFill()
        bounds.fill(using: .sourceOver)
        NSColor.labelColor.withAlphaComponent(0.4).setStroke()
        let edge = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
        edge.lineWidth = 1
        edge.stroke()
    }
}

/// A stock row (the system draws the selection highlight and flips the cell text to match). It only carries the URL it shows, and
/// reports itself emphasized in an e2e app — an e2e app is never the active one, and a table in an inactive window would draw its
/// selection grey.
final class EntryRowView: NSTableRowView {
    var entryURL: URL?

    override var isEmphasized: Bool {
        get { super.isEmphasized || AppServices.shared.environment.isE2E }
        set { super.isEmphasized = newValue }
    }
}

/// The header: Finder's column menu on a right-click, and a double-click on a column divider fits the column to its content.
final class ListHeaderView: NSTableHeaderView {
    var menuProvider: (() -> NSMenu?)?
    /// Called with the index of the column whose right edge was double-clicked.
    var fitColumn: ((Int) -> Void)?

    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }

    /// A click on a header sorts even when the window was not the active one (Finder's list headers do).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let index = dividerColumn(at: convert(event.locationInWindow, from: nil)) {
            fitColumn?(index)
            return
        }
        super.mouseDown(with: event)
    }

    /// The column whose right edge is within 4 pt of `point` — the divider the system lets you drag.
    private func dividerColumn(at point: NSPoint) -> Int? {
        guard let table = tableView else { return nil }
        for (index, column) in table.tableColumns.enumerated() where !column.isHidden && column.resizingMask.contains(.userResizingMask) {
            if abs(headerRect(ofColumn: index).maxX - point.x) <= 4 { return index }
        }
        return nil
    }
}

/// While a name is being typed a Space is part of it, not Quick Look's (`QuickLookTypeSelect`).
extension ListTableView: TypeSelectsWithSpaces {
    var typeSelectInProgress: Bool { typeSelectEntries != nil && typeSelect.isTyping }
}
