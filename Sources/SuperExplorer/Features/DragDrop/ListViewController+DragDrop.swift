import AppKit

// Drag and drop for the details list (D1): the table asks its data source, the data source asks `TableDragDrop`. A table of files copies
// these five methods (and the spring-loading extension below) and nothing else — the logic is shared in `FileDrop`.

extension ListViewController {
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        (tableView as? ListTableView)?.dragDrop?.pasteboardWriter(forRow: row)
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        (tableView as? ListTableView)?.dragDrop?.dragBegan(session, rows: rowIndexes)
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        (tableView as? ListTableView)?.dragDrop?.dragEnded(operation: operation)
    }

    func tableView(
        _ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        (tableView as? ListTableView)?.dragDrop?.validateDrop(info, proposedRow: row, proposedOperation: dropOperation) ?? []
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        (tableView as? ListTableView)?.dragDrop?.acceptDrop(info, row: row, operation: dropOperation) ?? false
    }
}

/// Spring-loading: held over a folder, the system opens it. AppKit asks the view under the drag that adopts `NSSpringLoadingDestination`.
extension ListTableView: NSSpringLoadingDestination {
    func springLoadingEntered(_ draggingInfo: NSDraggingInfo) -> NSSpringLoadingOptions { dragDrop?.springOptions(draggingInfo) ?? [] }
    func springLoadingUpdated(_ draggingInfo: NSDraggingInfo) -> NSSpringLoadingOptions { dragDrop?.springOptions(draggingInfo) ?? [] }
    func springLoadingActivated(_ activated: Bool, draggingInfo: NSDraggingInfo) { dragDrop?.springActivated(activated, draggingInfo) }
    func springLoadingHighlightChanged(_ draggingInfo: NSDraggingInfo) { dragDrop?.springHighlightChanged(draggingInfo) }
    func springLoadingExited(_ draggingInfo: NSDraggingInfo) { dragDrop?.springExited() }
}
