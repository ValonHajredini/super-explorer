import AppKit
import SuperExplorerCore
import SwiftUI

/// **Dragging the whole stack out (DS1).** An AppKit view laid over the card's fan: a press on it that moves a few points starts ONE native
/// drag session carrying a file URL for every available item of the stack (the top-most ones: an item inside another travels with its
/// folder) — so it goes into Finder, Mail, the Desktop and every Hap folder, and the destination decides move / copy by D1's rules
/// (`FileDrop`: same disk moves, ⌥ copies, another disk or another app copies). The picture is the one Finder shows: the file's icon and its
/// name on the selection's pill, several stacked (AppKit adds the count badge).
///
/// What the stack does after a drop that MOVED its items is `DropStackStore.consumeStackDrag` (the journal tells it, and AppKit's "ended
/// with a move" plus the drag pasteboard's `changeCount` make sure it was THIS drag): with "Keep the stack after moving" the items follow to
/// their new place, without it they leave the stack.
struct DropStackDragHandle: NSViewRepresentable {
    let context: WindowContext

    func makeNSView(context: Context) -> StackDragView { StackDragView(window: self.context) }

    func updateNSView(_ view: StackDragView, context: Context) {}

    final class StackDragView: NSView, NSDraggingSource {
        private let windowContext: WindowContext
        private var pressed: NSEvent?
        /// A press must move this far before it is a drag (a click on the fan stays a click).
        private static let slop: CGFloat = 4

        init(window: WindowContext) {
            windowContext = window
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { pressed = event }
        override func mouseUp(with event: NSEvent) { pressed = nil }

        override func mouseDragged(with event: NSEvent) {
            guard let down = pressed else { return }
            let dx = event.locationInWindow.x - down.locationInWindow.x
            let dy = event.locationInWindow.y - down.locationInWindow.y
            guard hypot(dx, dy) >= Self.slop else { return }
            pressed = nil
            begin(from: down)
        }

        private func begin(from event: NSEvent) {
            let store = DropStackStore.shared
            let urls = store.roots.map { URL(fileURLWithPath: $0) }
            guard !urls.isEmpty else { return }
            let appearance = effectiveAppearance
            let grab = convert(event.locationInWindow, from: nil)
            var items: [NSDraggingItem] = []
            for (index, url) in urls.enumerated() {
                let item = NSDraggingItem(pasteboardWriter: FileDrop.shared.pasteboardWriter(for: url))
                // the picture is drawn for the first few only: a stack of 1,000 files must not compose 1,000 pictures
                if index < 5, let entry = store.probes[url.path]?.entry ?? DirectoryLister.entry(for: url) {
                    let look = DragRowImage(entry: entry, appearance: appearance)
                    item.draggingFrame = NSRect(
                        x: grab.x - look.size.height / 2, y: grab.y - look.size.height / 2 - CGFloat(index) * 2, width: look.size.width,
                        height: look.size.height)
                    item.imageComponentsProvider = { look.components() }
                } else {
                    item.draggingFrame = NSRect(x: grab.x - 8, y: grab.y - 8, width: 16, height: 16)
                    item.imageComponentsProvider = { [] }
                }
                items.append(item)
            }
            let session = beginDraggingSession(with: items, event: event, source: self)
            session.draggingFormation = .pile
            session.animatesToStartingPositionsOnCancelOrFail = true
            FileDrop.shared.dragBegan(urls, session: session, view: self)
            store.stackDragBegan(urls, changeCount: session.draggingPasteboard.changeCount)
        }

        // MARK: NSDraggingSource

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? FileDrop.localMask : FileDrop.outsideMask
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            FileDrop.shared.dragEnded(operation: operation, in: windowContext)
            DropStackStore.shared.stackDragEnded(operation: operation)
        }
    }
}
