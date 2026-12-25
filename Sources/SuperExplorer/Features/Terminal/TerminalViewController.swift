import AppKit
import SuperExplorerCore

/// A terminal pane's view: its shells' screens — one, or the tree of a split pane (TM3, `TerminalSplitHostView`) — inside the part of the
/// pane that the toolbar, the sidebar and the bars leave free, on the system's text background.
final class TerminalViewController: NSViewController, FocusableContent {
    private let context: PaneContext
    private let host = TerminalSplitHostView()
    private var loop: ObservationLoop?
    /// What the host was last given: the pane is asked about on every change of the window's state, and lays out only when this changed.
    private var applied: (tree: TerminalSplitTree, focused: TerminalShellID, active: Bool)?

    init(context: PaneContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    private var pane: PaneState? { context.model.pane(context.paneID) }

    private func session(_ id: TerminalShellID) -> TerminalSession {
        TerminalSession.session(for: id, in: context.paneID, model: context.model)
    }

    /// The focused shell's screen: where the pane's keys go.
    var focusTarget: NSView { session(pane?.focusedShell ?? TerminalShellID(pane: context.paneID)).view }

    /// The shell that was pressed: on its text, its caret, its scroll bar or the rim round it (X28). A divider is in none.
    func focusPart(containing pressed: NSView) -> (area: NSView, target: NSView)? {
        guard let id = host.shellID(containing: pressed), let container = host.container(of: id) else { return nil }
        return (container, session(id).view)
    }

    /// The shells' arrangement as the screen shows it (the test driver, the split commands).
    var splitHost: TerminalSplitHostView { host }

    override func loadView() {
        let root = TerminalBackgroundView()
        host.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(host)
        let safe = root.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: safe.topAnchor),
            host.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            host.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
        ])
        host.onShare = { [weak self] path, share in
            guard let self else { return }
            context.model.setTerminalSplitShare(in: context.paneID, at: path, to: share)
        }
        host.onKeyboardMoved = { [weak self] id in
            guard let self else { return }
            context.model.focusTerminalShell(in: context.paneID, shell: id)
        }
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        loop = ObservationLoop { [weak self] in self?.refresh() }
    }

    /// Show the pane's shells as the model has them. Also called by whoever just changed them and needs the screens now (a split's
    /// new shell takes the keyboard in the same turn).
    func refresh() {
        guard let pane, pane.isTerminal else { return }
        let focused = pane.focusedShell
        let tree = pane.terminalSplit?.tree ?? .leaf(pane.primaryShell)
        let active = context.isActivePane
        if let applied, applied.tree == tree, applied.focused == focused, applied.active == active { return }
        applied = (tree, focused, active)
        // AppKit drops the keyboard with a view that leaves the window (a shell that ended, a layout that moved the screens): it is
        // given back to the focused shell when it was in this pane
        let responder = view.window?.firstResponder as? NSView
        let keyboardWasHere = responder.map { $0.isDescendant(of: host) } ?? false
        var screens: [TerminalShellID: TerminalPaneView] = [:]
        for id in tree.leaves { screens[id] = session(id).view }
        host.apply(tree: tree, screens: screens, focused: focused, paneActive: active)
        guard keyboardWasHere, let window = view.window, let screen = screens[focused], window.firstResponder !== screen else { return }
        window.makeFirstResponder(screen)
    }

    /// The shell has the keyboard (the split commands; the window is asked to give it, after the screens are in place).
    func focus(shell id: TerminalShellID) {
        refresh()
        guard let window = view.window else { return }
        let screen = session(id).view
        if window.firstResponder !== screen { window.makeFirstResponder(screen) }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        refresh()
        if context.isActivePane { view.window?.makeFirstResponder(focusTarget) }
    }
}

private final class TerminalBackgroundView: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.textBackgroundColor.cgColor }
}
