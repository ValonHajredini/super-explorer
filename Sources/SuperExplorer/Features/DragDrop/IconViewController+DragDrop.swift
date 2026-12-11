import AppKit

// Drag and drop for the icon grid (D1): AppKit asks the delegate, the delegate asks `GridDragDrop` (see `ListViewController+DragDrop.swift`).

extension IconViewController {
    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool { true }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        (collectionView as? IconCollectionView)?.dragDrop?.pasteboardWriter(forItemAt: indexPath)
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
        (collectionView as? IconCollectionView)?.dragDrop?.dragBegan(session, items: indexPaths)
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
        (collectionView as? IconCollectionView)?.dragDrop?.dragEnded(operation: operation)
    }

    func collectionView(
        _ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo, proposedIndexPath proposedDropIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
        dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>
    ) -> NSDragOperation {
        (collectionView as? IconCollectionView)?.dragDrop?.validateDrop(draggingInfo, proposedIndexPath: proposedDropIndexPath, dropOperation: proposedDropOperation) ?? []
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        (collectionView as? IconCollectionView)?.dragDrop?.acceptDrop(draggingInfo, indexPath: indexPath, operation: dropOperation) ?? false
    }
}

/// Spring-loading and leaving: the collection view is the destination AppKit talks to.
extension IconCollectionView: NSSpringLoadingDestination {
    func springLoadingEntered(_ draggingInfo: NSDraggingInfo) -> NSSpringLoadingOptions { dragDrop?.springOptions(draggingInfo) ?? [] }
    func springLoadingUpdated(_ draggingInfo: NSDraggingInfo) -> NSSpringLoadingOptions { dragDrop?.springOptions(draggingInfo) ?? [] }
    func springLoadingActivated(_ activated: Bool, draggingInfo: NSDraggingInfo) { dragDrop?.springActivated(activated, draggingInfo) }
    func springLoadingHighlightChanged(_ draggingInfo: NSDraggingInfo) { dragDrop?.springHighlightChanged(draggingInfo) }
    func springLoadingExited(_ draggingInfo: NSDraggingInfo) { dragDrop?.springExited() }
}
