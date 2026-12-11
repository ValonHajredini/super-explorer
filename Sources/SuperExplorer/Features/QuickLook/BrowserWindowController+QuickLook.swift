import AppKit
import QuickLookUI

/// **The one place the system's Quick Look panel finds a controller.** `QLPreviewPanel` walks the responder chain of the key
/// window and asks each object `acceptsPreviewPanelControl(_:)`; the window controller is the end of every pane's chain (and the
/// window's delegate), so one answer here serves the list, the icon grid, the columns and whatever view comes next — no view
/// implements these three methods. What the panel shows (the active pane's selection) and where its zoom starts are the
/// `QuickLookCoordinator`'s business (`QuickLookSource` is the seam a view may implement).
extension BrowserWindowController {
    // The panel calls these on the main thread; the ObjC declarations carry no actor, so these are `nonisolated` overrides.
    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { QuickLookCoordinator.shared.begin(panel, for: self) }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { QuickLookCoordinator.shared.end(panel, for: self) }
    }
}
