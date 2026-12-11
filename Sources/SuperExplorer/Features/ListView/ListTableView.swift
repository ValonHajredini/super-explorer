import AppKit
import SuperExplorerCore

/// The list's table. Two things differ from a stock `NSTableView`: it takes the first click even in an inactive window
/// (Finder does too), and the right-click menu comes from the `contextMenuItems` contributions.
final class ListTableView: NSTableView {
    /// Builds the context menu for a right-click at `row` (−1 = empty space).
    var menuProvider: ((_ row: Int) -> NSMenu?)?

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
