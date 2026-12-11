import AppKit
import SuperExplorerCore

// Drag and drop for the gallery's strip (D2): AppKit asks the delegate, the delegate asks `GalleryDragDrop` — the same six calls as the icon grid
// (`IconViewController+DragDrop.swift`). Spring-loading and "the drag left" are `IconCollectionView`'s (the strip is one).

extension GalleryViewController {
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

    /// The strip has no supplementary view of its own, but AppKit asks for one all the same: the "gap" indicator it draws between two
    /// tiles when a drop is proposed "before" an item — and an EMPTY folder's strip has no tile to be "on", so its drop is "before the
    /// first". Not answering that (or answering it with a header) kills the app (SIGSEGV in the layer display, D1's review of the icon
    /// grid): every kind gets an empty view.
    func collectionView(
        _ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind, at indexPath: IndexPath
    ) -> NSView {
        NSView()
    }
}
