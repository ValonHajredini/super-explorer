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
}

/// What the split commands, the toolbar group, the pane header and the divider keys do. Each goes through the model; the grid follows.
@MainActor
enum SplitActions {
    static func focusActivePane(in window: WindowContext) {
        (window.window?.contentViewController as? MainSplitViewController)?.focusActivePane()
    }

    /// Show the tab as one / two / four panes. The window grows when it is too small for them; the keyboard stays with the active pane.
    static func setLayout(_ layout: TabLayout, in window: WindowContext) {
        guard window.model.activeTab.layout != layout else { return }
        window.model.setLayout(layout)  // the grid follows: it makes room for more panes and gives the keyboard back (`SplitGridView.apply`)
    }

    static func close(_ id: PaneID, in window: WindowContext) {
        guard window.model.activeTab.panes.count > 1 else { return }
        window.model.closePane(id)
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
        let minimum = vertical ? SplitMetrics.minPaneWidth : SplitMetrics.minPaneHeight
        if vertical {
            next.col = SplitRatio.stepped(grid.sizes.col, step, available: available, min: minimum)
        } else {
            next.row = SplitRatio.stepped(grid.sizes.row, step, available: available, min: minimum)
        }
        grid.change(to: next)
    }

    static func equalize(in window: WindowContext) {
        window.splitGrid?.change(to: .equal)
    }
}
