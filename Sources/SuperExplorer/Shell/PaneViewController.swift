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
            // A strip that is hidden when it comes here (a pane that opens as the Super Drop map, or as a terminal, has no "Open here" bar) is
            // not set up by the stack: it kept its frame as constraints, and once it was shown it took the whole pane and left the files no height.
            v.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: stack.leadingAnchor), v.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            ])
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
        var viewMode: String?
        let make: () -> NSViewController?
        if let override = registry.paneOverrides.items.first(where: { $0.when(pane) || ($0.matches?(context) ?? false) }) {
            key = "override:\(override.id)"
            make = { override.make(self.context) }
        } else if let view = registry.view(for: pane.viewMode) ?? registry.view(for: "list"), let factory = view.factory {
            key = "view:\(view.id)"
            viewMode = view.id
            make = { factory(self.context) }
        } else {
            return
        }
        guard key != contentKey else { return }
        context.window.search.follow()  // the new view finds the entries and the selection it is to show, not those of a search that just ended
        if let viewMode, contentKey?.hasPrefix("view:") == true { context.model.viewMakesRoom(context.paneID, for: viewMode) }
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
        guard context.mayEditName(of: url) else { return }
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

    /// A press on `pressed`, somewhere in this pane, has been handled (`PaneActivation`): the part it was in gets the keyboard, unless it
    /// has it already or the user is typing elsewhere and only used a control here (the rule is Core's `PanePress`).
    func takeKeyboard(pressed: NSView?, paneWasActive: Bool, onControl: Bool) {
        guard context.isActivePane, let window = view.window, let content = contentController as? FocusableContent else { return }
        // of a terminal that is split, the shell that was pressed
        let part = pressed.flatMap { content.focusPart(containing: $0) }
        let keyboard: PanePress.Keyboard
        if let holder = window.firstResponder as? NSView, holder.isDescendant(of: part?.area ?? view) {
            keyboard = .here
        } else {
            keyboard = (window.firstResponder as? NSText)?.isEditable == true ? .typingElsewhere : .elsewhere
        }
        guard PanePress.takesKeyboard(from: keyboard, paneWasActive: paneWasActive, onControl: part == nil && onControl) else { return }
        window.makeFirstResponder(part?.target ?? content.focusTarget)
    }
}

/// A pane view that can say where it is scrolled (N1): `PaneViewController` asks it as the pane leaves a folder, or as another view takes
/// its place (X28); the model keeps the answer with that history entry (`PaneState.rememberedScroll`), and the view reads it back when Back /
/// Forward bring the folder again (see `ScrollRestoration`). `nil` while it does not show the pane's folder yet. Only a view that scrolls implements it.
protocol ScrollStateful: AnyObject {
    func saveScrollState() -> ScrollState?
}

/// A pane view that can take the keyboard (the list's table).
protocol FocusableContent: AnyObject {
    var focusTarget: NSView { get }
    /// A view with several parts that can each have the keyboard (a terminal's shells): the part `pressed` is in, and what takes the
    /// keyboard for it. `nil` = the press was in none of them (the default).
    func focusPart(containing pressed: NSView) -> (area: NSView, target: NSView)?
}

extension FocusableContent {
    func focusPart(containing pressed: NSView) -> (area: NSView, target: NSView)? { nil }
}
