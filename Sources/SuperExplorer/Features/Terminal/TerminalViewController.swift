import AppKit
import SuperExplorerCore

/// A terminal pane's view: the session's screen inside the part of the pane that the toolbar, the sidebar and the bars leave
/// free, on the system's text background.
final class TerminalViewController: NSViewController, FocusableContent {
    private let context: PaneContext
    private let session: TerminalSession

    init(context: PaneContext) {
        self.context = context
        session = TerminalSession.session(for: context.paneID, model: context.model)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    var focusTarget: NSView { session.view }

    override func loadView() {
        let root = TerminalBackgroundView()
        let screen = session.view
        screen.removeFromSuperview()
        screen.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(screen)
        let safe = root.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            screen.topAnchor.constraint(equalTo: safe.topAnchor, constant: 4),
            screen.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 8),
            screen.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            screen.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -2),
        ])
        view = root
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if context.isActivePane { view.window?.makeFirstResponder(session.view) }
    }
}

private final class TerminalBackgroundView: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.textBackgroundColor.cgColor }
}
