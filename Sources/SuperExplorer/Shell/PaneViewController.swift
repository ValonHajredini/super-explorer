import AppKit
import SuperExplorerCore

/// One pane: `paneTop` strips, then the view the pane's `viewMode` names (a `paneOverride` replaces it while it matches).
final class PaneViewController: NSViewController {
    let context: PaneContext
    private let stack = NSStackView()
    private var contentController: NSViewController?
    private var contentKey: String?
    private var loop: ObservationLoop?

    init(context: PaneContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .width
        stack.distribution = .fill
        stack.setHuggingPriority(.defaultLow, for: .vertical)
        view = stack
        view.setAccessibilityIdentifier("pane:\(context.paneID.raw)")
        for top in context.window.registry.paneTops.items {
            let v = top.make(context)
            stack.addArrangedSubview(v)
        }
        // Back / Forward bring a folder back at the place it was left: the view is asked as the pane leaves it (N1)
        context.model.scrollSavers[context.paneID] = { [weak self] in
            (self?.contentController as? ScrollStateful)?.saveScrollState()
        }
        loop = ObservationLoop { [weak self] in self?.showContent() }
    }

    private func showContent() {
        guard let pane = context.model.pane(context.paneID) else { return }
        let registry = context.window.registry
        let key: String
        let make: () -> NSViewController?
        if let override = registry.paneOverrides.items.first(where: { $0.when(pane) || ($0.matches?(context) ?? false) }) {
            key = "override:\(override.id)"
            make = { override.make(self.context) }
        } else if let view = registry.view(for: pane.viewMode) ?? registry.view(for: "list"), let factory = view.factory {
            key = "view:\(view.id)"
            make = { factory(self.context) }
        } else {
            return
        }
        guard key != contentKey else { return }
        if let old = contentController {
            stack.removeArrangedSubview(old.view)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        contentKey = key
        guard let controller = make() else { return }
        contentController = controller
        addChild(controller)
        stack.addArrangedSubview(controller.view)
        controller.view.setContentHuggingPriority(.defaultLow, for: .vertical)
        controller.view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    }

    /// Rename seam (F1): ask the view the pane shows to edit the name of `url` in place (`RenameableContent`; list now, icon / column later).
    func beginRename(_ url: URL) {
        (contentController as? RenameableContent)?.beginRename(url)
    }

    // MARK: gestures the pane's view did not use (N1: swipe between pages)

    private var gestures: [PaneGestureContribution] { context.window.registry.paneGestures.items }

    /// AppKit forwards the horizontal scroll gestures a scroll view cannot use up the responder chain only if a responder says it
    /// wants them; this pane does when a `paneGestures` contribution does.
    override func wantsScrollEventsForSwipeTracking(on axis: NSEvent.GestureAxis) -> Bool {
        gestures.contains { $0.wantsScrollEvents(axis) }
    }

    override func scrollWheel(with event: NSEvent) {
        if gestures.contains(where: { $0.scrollWheel?(context, event) == true }) { return }
        super.scrollWheel(with: event)
    }

    override func swipe(with event: NSEvent) {
        if gestures.contains(where: { $0.swipe?(context, event) == true }) { return }
        super.swipe(with: event)
    }

    /// Give the keyboard to the pane's content (the list), so arrows and Return work without a click.
    func focusContent() {
        guard let window = view.window else { return }
        if let focusable = (contentController as? FocusableContent)?.focusTarget { window.makeFirstResponder(focusable) }
    }
}

/// A pane view that can say where it is scrolled (N1): `PaneViewController` asks it as the pane leaves a folder, the model
/// keeps the answer with that history entry (`PaneState.rememberedScroll`), and the view reads it back when Back / Forward
/// bring the folder again (see `ScrollRestoration`). Only a view that scrolls implements it.
protocol ScrollStateful: AnyObject {
    func saveScrollState() -> ScrollState?
}

/// A pane view that can take the keyboard (the list's table).
protocol FocusableContent: AnyObject {
    var focusTarget: NSView { get }
}
