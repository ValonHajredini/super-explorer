import AppKit
import SuperExplorerCore

/// The list's table. What differs from a stock `NSTableView`: it takes the first click even in an inactive window (Finder does
/// too), the right-click menu comes from the `contextMenuItems` contributions, and a press on empty space — or on a row's cells
/// other than the name — draws a selection rectangle (Finder's list view does; Hap's E1.8).
final class ListTableView: NSTableView {
    /// Builds the context menu for a right-click at `row` (−1 = empty space).
    var menuProvider: ((_ row: Int) -> NSMenu?)?
    /// The rectangle ended (or was cancelled) with these rows selected: tell the model.
    var marqueeDidEnd: ((IndexSet) -> Void)?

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

    override func keyDown(with event: NSEvent) {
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

    /// A press on the name cell is a click on the row (and, once drag and drop exists, the start of a file drag); anywhere
    /// else — below the last row, right of the last column, on the date / kind / size cells — it starts a rectangle.
    private func startsRectangle(_ event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.control) { return false }  // ⌃-click is a right-click
        let point = convert(event.locationInWindow, from: nil)
        guard row(at: point) >= 0 else { return true }
        let column = self.column(at: point)
        guard column >= 0 else { return true }
        return tableColumns[column].identifier.rawValue != ListColumnID.name.rawValue
    }

    override func mouseDown(with event: NSEvent) {
        handlingModifiers = event.modifierFlags
        defer { handlingModifiers = [] }
        guard startsRectangle(event) else {
            super.mouseDown(with: event)
            return
        }
        trackRectangle(from: event)
    }

    /// Follow the mouse until it is released: below 4 pt of movement it was only a click, which the stock table then handles
    /// (re-playing the very same events, so click counts, ⌘ / ⇧ and double-click all behave as they always did); beyond it a
    /// translucent rectangle selects the rows it touches, live, scrolling the list when the pointer leaves it.
    private func trackRectangle(from down: NSEvent) {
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

        while let window = window {
            // wake up every 30 ms even without a mouse event, to keep scrolling while the pointer rests outside the list
            guard
                let event = NSApp.nextEvent(
                    matching: [.leftMouseDragged, .leftMouseUp, .keyDown], until: Date(timeIntervalSinceNow: 0.03),
                    inMode: .eventTracking, dequeue: true)
            else {
                if started, autoscroll(with: last) { selectRowIndexes(RowSelection.merged(base: base, hits: hits(at: last), mode: mode), byExtendingSelection: false) }
                continue
            }
            switch event.type {
            case .keyDown where event.keyCode == 53:  // Escape: back to what was selected
                overlay.removeFromSuperview()
                selectRowIndexes(base, byExtendingSelection: false)
                marqueeDidEnd?(selectedRowIndexes)
                // swallow the rest of this press
                while let rest = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true), rest.type != .leftMouseUp {}
                return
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
                if !started {
                    // only a click: hand the press to the stock table with the release it is waiting for
                    NSApp.postEvent(event, atStart: true)
                    super.mouseDown(with: down)
                } else {
                    overlay.removeFromSuperview()
                    marqueeDidEnd?(selectedRowIndexes)
                }
                return
            default:
                continue
            }
        }
    }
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
