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
    var entryURL: URL? { didSet { updateCutMark() } }

    /// A cut item (⌘X) looks dimmed until it is pasted: its cells fade, the selection highlight stays (F1's seam — a tile in the icon
    /// view does the same with `ClipboardState.isCut` + `cutMarksDidChange`).
    private var isCutMarked = false
    private var cutObserver: NSObjectProtocol?

    private func updateCutMark() {
        isCutMarked = entryURL.map { ClipboardState.shared.isCut($0) } ?? false
        for cell in subviews { cell.alphaValue = isCutMarked ? ClipboardState.cutAlpha : 1 }
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if isCutMarked { subview.alphaValue = ClipboardState.cutAlpha }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview != nil, cutObserver == nil {
            cutObserver = NotificationCenter.default.addObserver(forName: ClipboardState.cutMarksDidChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateCutMark() }
            }
        } else if superview == nil, let cutObserver {
            NotificationCenter.default.removeObserver(cutObserver)
            self.cutObserver = nil
        }
    }

    override var isEmphasized: Bool {
        get { super.isEmphasized || AppServices.shared.environment.isE2E }
        set { super.isEmphasized = newValue }
    }
}
