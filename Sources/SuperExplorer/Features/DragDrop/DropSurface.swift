import AppKit
import SuperExplorerCore

/// A view that takes drops of files — the thing the test seam (`DragDropE2E`) and the spring-loading code reach a pane's list or grid
/// through. A list-like view registers its adapter (`TableDragDrop`, `GridDragDrop`) with `DropSurfaces.shared` when it is created.
@MainActor
protocol DropSurface: AnyObject {
    var paneID: PaneID { get }
    /// The AppKit view AppKit sends `draggingEntered:` / `draggingUpdated:` / `performDragOperation:` to.
    var dropView: NSView { get }
    /// Where a drag over the entry `url` is, in WINDOW coordinates (origin bottom-left), or nil when it is not on screen.
    func dragLocation(forEntry url: URL) -> NSPoint?
    /// A point over the view's empty space (a drop there means the pane's folder), in window coordinates.
    func dragLocationOfBackground() -> NSPoint?
    /// What the view shows of the drag right now, for tests (`features.dragdrop.surface`).
    var dropState: [String: Any] { get }
}

/// Every pane view that takes file drops, by pane. Weak: a view that goes takes its entry with it.
@MainActor
final class DropSurfaces {
    static let shared = DropSurfaces()

    private struct Box { weak var surface: (any DropSurface)? }
    private var boxes: [Box] = []

    func register(_ surface: any DropSurface) {
        boxes.removeAll { $0.surface == nil || $0.surface === surface }
        boxes.append(Box(surface: surface))
    }

    /// The live surface of `pane` (the newest, if a pane swapped its view).
    func surface(for pane: PaneID) -> (any DropSurface)? {
        boxes.last { $0.surface?.paneID == pane && $0.surface?.dropView.window != nil }?.surface
    }
}

/// The drop target's frame: Finder draws a rounded accent-coloured border around a whole list when the drop would go into the folder it
/// shows. `NSTableView` does it itself (`setDropRow(-1, .on)`); an `NSCollectionView` has no such thing, so the icon grid puts this over its
/// scroll view. System accent colour, follows light / dark and Increase Contrast.
final class DropFrameView: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        autoresizingMask = [.width, .height]
        isHidden = true
        identifier = NSUserInterfaceItemIdentifier("drop-frame")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func updateLayer() {
        guard let layer else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.borderColor = NSColor.controlAccentColor.cgColor
            layer.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.06).cgColor
        }
        layer.borderWidth = 2.5
        layer.cornerRadius = 10
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
