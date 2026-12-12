import AppKit

// Drag and drop for the search results (D2): the table asks its data source, the data source asks `TableDragDrop` — the list's five calls
// (`ListViewController+DragDrop.swift`). The hits are a list of files like any other, so they drag out as file URLs and a folder hit takes a
// drop into itself; what differs is that the results are no folder: `TableDragDrop(backgroundTakesDrops: false)` takes nothing anywhere else.

extension SearchResultsViewController {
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
