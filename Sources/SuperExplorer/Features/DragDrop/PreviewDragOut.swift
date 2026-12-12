import AppKit
import SuperExplorerCore

/// **Dragging out of the gallery's big preview (D2)** — the picture on show is the file: press on it and drag, and the file goes where a
/// tile of the strip would take it (Finder, Mail, the Desktop, another pane, the Dock's Trash): as a file URL, with the system's drag
/// image (the file's icon and name, the count badge when several travel). Like every drag in this app the drag takes the whole selection
/// when the item on show is part of it, else just that item — `items` says which.
///
/// The view calls `pressed(_:)` from `mouseDown`, `dragged(_:in:)` from `mouseDragged` and `released()` from `mouseUp`; a press that
/// does not move 4 points is the view's own click (a double-click opens the item). Not a stock control, because AppKit has none that
/// drags a picture AND opens it on a double-click: it is `NSDraggingSource` and `beginDraggingSession`, the system's own.
@MainActor
final class PreviewDragOut: NSObject, NSDraggingSource {
    private let items: () -> [FileEntry]
    private var press: NSEvent?
    private var begun = false
    private weak var view: NSView?

    /// Points the pointer must move before a press is a drag (AppKit's own tables use about 4).
    static let threshold: CGFloat = 4

    init(view: NSView, items: @escaping () -> [FileEntry]) {
        self.view = view
        self.items = items
    }

    func pressed(_ event: NSEvent) {
        press = event
        begun = false
    }

    func released() {
        press = nil
        begun = false
    }

    func dragged(_ event: NSEvent, in view: NSView) {
        guard !begun, let press, hypot(event.locationInWindow.x - press.locationInWindow.x, event.locationInWindow.y - press.locationInWindow.y) >= Self.threshold else { return }
        let entries = items()
        guard !entries.isEmpty else { return }
        begun = true
        let at = view.convert(event.locationInWindow, from: nil)
        let dragging: [NSDraggingItem] = entries.map { entry in
            let item = NSDraggingItem(pasteboardWriter: FileDrop.shared.pasteboardWriter(for: entry.url))
            let look = DragRowImage(entry: entry, appearance: view.effectiveAppearance)
            // centred under the pointer: the picture itself is far bigger than the drag image
            item.draggingFrame = NSRect(x: at.x - look.size.width / 2, y: at.y - look.size.height / 2, width: look.size.width, height: look.size.height)
            item.imageComponentsProvider = { look.components() }
            return item
        }
        let session = view.beginDraggingSession(with: dragging, event: event, source: self)
        session.draggingFormation = entries.count > 1 ? .pile : .default
    }

    // MARK: NSDraggingSource

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? FileDrop.localMask : FileDrop.outsideMask
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        FileDrop.shared.dragBegan(items().map(\.url), session: session, view: view)
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        FileDrop.shared.dragEnded(operation: operation, in: (view?.window?.windowController as? BrowserWindowController)?.context)
        begun = false
    }
}
