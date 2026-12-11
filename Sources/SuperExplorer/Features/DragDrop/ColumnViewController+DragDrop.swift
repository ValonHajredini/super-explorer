import AppKit

/// The column view's `NSBrowserDelegate` drag-and-drop calls, handed to its `ColumnDragDrop` (V2 owns the browser, D1 the drops).
extension ColumnViewController {
    func browser(
        _ browser: NSBrowser, validateDrop info: NSDraggingInfo, proposedRow row: UnsafeMutablePointer<Int>,
        column: UnsafeMutablePointer<Int>, dropOperation: UnsafeMutablePointer<NSBrowser.DropOperation>
    ) -> NSDragOperation {
        dropAdapter?.validateDrop(info, row: row, column: column, dropOperation: dropOperation) ?? []
    }

    func browser(_ browser: NSBrowser, acceptDrop info: NSDraggingInfo, atRow row: Int, column: Int, dropOperation: NSBrowser.DropOperation) -> Bool {
        dropAdapter?.acceptDrop(info) ?? false
    }

    @available(macOS 27.0, *)
    func browser(
        _ browser: NSBrowser, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowsWith rowIndexes: IndexSet,
        column: Int
    ) {
        dropAdapter?.dragBegan(session, rows: rowIndexes, column: column)
    }

    @available(macOS 27.0, *)
    func browser(_ browser: NSBrowser, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dropAdapter?.dragEnded(operation: operation)
    }
}
