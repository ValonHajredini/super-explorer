import AppKit
import SwiftUI

/// The middle of the window: the pane area and a host for overlay view controllers. (The status bar is not here: it is a
/// bottom accessory of this controller's split view item, see `MainSplitViewController`.)
final class ContentViewController: NSViewController {
    private let context: WindowContext
    private let panes: PaneAreaViewController
    private let overlayHost = PassthroughView()

    init(context: WindowContext) {
        self.context = context
        panes = PaneAreaViewController(context: context)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        view = root

        addChild(panes)
        panes.view.translatesAutoresizingMaskIntoConstraints = false
        overlayHost.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(panes.view)
        root.addSubview(overlayHost)

        NSLayoutConstraint.activate([
            panes.view.topAnchor.constraint(equalTo: root.topAnchor),
            panes.view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            panes.view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            panes.view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            overlayHost.topAnchor.constraint(equalTo: root.topAnchor),
            overlayHost.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            overlayHost.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            overlayHost.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        // overlays (sheets, Quick Look…): each contribution's controller is added over the content and manages its own visibility
        for overlay in context.registry.overlays.items {
            let controller = overlay.make(context)
            addChild(controller)
            controller.view.translatesAutoresizingMaskIntoConstraints = false
            overlayHost.addSubview(controller.view)
            NSLayoutConstraint.activate([
                controller.view.topAnchor.constraint(equalTo: overlayHost.topAnchor),
                controller.view.leadingAnchor.constraint(equalTo: overlayHost.leadingAnchor),
                controller.view.trailingAnchor.constraint(equalTo: overlayHost.trailingAnchor),
                controller.view.bottomAnchor.constraint(equalTo: overlayHost.bottomAnchor),
            ])
        }
    }

    func focusActivePane() { panes.focusActivePane() }
}

/// Lets clicks fall through to what is under it (the overlay host is empty until an overlay shows something).
final class PassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}
