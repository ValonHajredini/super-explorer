import AppKit
import SuperExplorerCore

extension NSViewController {
    /// The pane area's grid somewhere below this controller (the window's content, usually).
    func splitGrid() -> SplitGridView? {
        if let area = self as? PaneAreaViewController { return area.grid }
        for child in children { if let found = child.splitGrid() { return found } }
        return nil
    }
}

extension WindowContext {
    var splitGrid: SplitGridView? { window?.contentViewController?.splitGrid() }

    /// The user is typing in a text field of this window: a file's name, the address bar, the search field, the preview's find field.
    var isTyping: Bool { (window?.firstResponder as? NSText)?.isEditable == true }

    /// The keyboard is in a text that is in no pane: the search field, the address bar, the preview's title or text.
    var isInTextOutsideThePanes: Bool {
        guard let text = window?.firstResponder as? NSText else { return false }
        return splitGrid.map { !text.isDescendant(of: $0) } ?? true
    }
}

/// What the split commands, the toolbar group, the pane header and the divider keys do. Each goes through the model; the grid follows.
@MainActor
enum SplitActions {
    /// Full Keyboard Access is on: Tab is the key that walks every control, so it is never "next pane". An e2e app does not read
    /// the developer's own setting (and no launch argument reaches it): a test turns it on with `split.e2e-full-keyboard-access`.
    static var tabWalksControls: Bool {
        AppServices.shared.environment.isE2E ? e2eFullKeyboardAccess : NSApp.isFullKeyboardAccessEnabled
    }
    static var e2eFullKeyboardAccess = false

    /// A name being typed in a pane (a rename) is kept before the panes are rearranged or one is closed, as a click elsewhere keeps
    /// it: taking the field's view out of the window would drop what was typed.
    @discardableResult
    static func finishEditing(in window: WindowContext) -> Bool {
        guard let nswindow = window.window else { return false }
        if InlineRename.leaveParked(in: nswindow) { return true }
        guard let editor = nswindow.firstResponder as? NSText, let grid = window.splitGrid, editor.isDescendant(of: grid) else { return false }
        nswindow.makeFirstResponder(nil)
        return true
    }

    static func focusActivePane(in window: WindowContext) {
        (window.window?.contentViewController as? MainSplitViewController)?.focusActivePane()
    }

    /// Show the tab as one / two / four panes. The window grows when it is too small for them; the keyboard stays with the active pane.
    /// The layout the tab already has changes nothing — unless it is a grid that lost a pane: Four Panes brings the fourth back.
    static func setLayout(_ layout: TabLayout, in window: WindowContext) {
        let tab = window.model.activeTab
        guard tab.layout != layout || tab.panes.count != layout.paneCount else { return }
        finishEditing(in: window)
        // a smaller layout may let a busy terminal go: it asks first (TM2)
        TerminalCloseGuard.shared.whenAllowed(ending: tab.terminalsEnded(by: layout), on: window.window) {
            window.model.setLayout(layout)  // the grid follows: it makes room for more panes and gives the keyboard back (`SplitGridView.apply`)
        }
    }

    static func close(_ id: PaneID, in window: WindowContext) {
        guard window.model.activeTab.panes.count > 1 else { return }
        finishEditing(in: window)
        // View ▸ Split ▸ Close Pane on a busy terminal asks as its ✕ does (TM2)
        TerminalCloseGuard.shared.whenAllowed(ending: [id], on: window.window) { window.model.closePane(id) }
    }

    /// Make a pane active and give it the keyboard.
    static func activate(_ id: PaneID, in window: WindowContext) {
        window.model.activatePane(id)
        focusActivePane(in: window)
    }

    /// The pane with this number (1…4), if the tab has it.
    static func pane(number: Int, in window: WindowContext) -> PaneID? {
        let ids = window.model.activeTab.shape.ids
        return ids.indices.contains(number - 1) ? ids[number - 1] : nil
    }

    static func goTo(number: Int, in window: WindowContext) {
        if let id = pane(number: number, in: window) { activate(id, in: window) }
    }

    static func goNext(in window: WindowContext, reverse: Bool = false) {
        let tab = window.model.activeTab
        let target = reverse ? tab.shape.previous(before: tab.activePaneID) : tab.shape.next(after: tab.activePaneID)
        if let target { activate(target, in: window) }
    }

    // MARK: the dividers (keyboard, menu)

    enum Axis { case column, row }

    /// Does the tab have a divider on this axis?
    static func hasDivider(_ axis: Axis, in window: WindowContext) -> Bool {
        let shape = window.model.activeTab.shape
        return axis == .column ? shape.hasColumnDivider : shape.hasRowDivider
    }

    /// Move the divider of an axis one step (2 % of the space; ⌘-less arrows of the menu) or to its end.
    static func moveDivider(_ axis: Axis, _ step: SplitRatio.Step, in window: WindowContext) {
        guard let grid = window.splitGrid, hasDivider(axis, in: window) else { return }
        let vertical = axis == .column
        let available = grid.available(vertical: vertical)
        guard available > 0 else { return }
        var next = grid.sizes
        let (first, second) = grid.minimums(vertical: vertical)
        if vertical {
            next.col = SplitRatio.stepped(grid.sizes.col, step, available: available, first: first, second: second)
        } else {
            next.row = SplitRatio.stepped(grid.sizes.row, step, available: available, first: first, second: second)
        }
        grid.change(to: next)
    }

    static func equalize(in window: WindowContext) {
        window.splitGrid?.change(to: .equal)
    }
}
