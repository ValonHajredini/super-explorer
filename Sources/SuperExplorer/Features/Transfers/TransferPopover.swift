import AppKit
import SwiftUI

/// The popover under the toolbar's transfers button — one for the whole app, shown from whichever window's button was pressed.
/// `NSPopover` + a hosted SwiftUI list: it closes with a click elsewhere or Esc, and its size follows the number of rows.
@MainActor
final class TransferPopover: NSObject {
    static let shared = TransferPopover()

    private let popover = NSPopover()
    /// Created on first use; `existing` lets a caller ask without creating it.
    private(set) static weak var existing: TransferPopover?

    var isShown: Bool { popover.isShown }
    /// The popover's own window, for the test driver's screenshot.
    var window: NSWindow? { popover.isShown ? popover.contentViewController?.view.window : nil }

    private override init() {
        super.init()
        Self.existing = self
        let host = NSHostingController(rootView: TransferListView(center: .shared))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.behavior = .transient
        popover.animates = !AppServices.shared.environment.isE2E
        E2EAuxiliaryWindows.register("transfers") { TransferPopover.shared.window }
    }

    func toggle(from view: NSView) {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            show(from: view)
        }
    }

    func show(from view: NSView) {
        guard !popover.isShown, view.window != nil else { return }
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    /// Everything is over: take it down.
    func close() {
        if popover.isShown { popover.close() }
    }
}
