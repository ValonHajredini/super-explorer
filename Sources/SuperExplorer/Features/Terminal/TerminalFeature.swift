import AppKit
import SuperExplorerCore

/// A terminal inside the window (TM1, Hap's E19.1): a pane whose view is your login shell. ⌃` / View ▸ Open Terminal Here, or
/// right-click a folder ▸ Open Terminal Here. The rules — where the terminal goes, what a pane that shows no files does — are
/// Core's `TerminalPane`.
final class TerminalFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.addView(
            ViewContribution(
                id: PaneViewMode.terminal, order: 90, label: String(localized: "Terminal"), symbol: "terminal",
                factory: { TerminalViewController(context: $0) }, isHidden: true))
        // a terminal pane lists nothing: no folder is read or watched for it
        PaneEntrySources.shared.register(id: "terminal") { pane in pane.listsFolder ? nil : PaneEntrySources.Result(entries: []) }

        app.commands.add(
            Command(
                id: "terminal.open-here", order: 460, title: String(localized: "Open Terminal Here"), keys: KeyChord("ctrl+`"),
                menu: .view(40, order: 1), symbol: "terminal", run: { TerminalActions.toggle($0) }))

        app.contextMenuItems.add(
            ContextMenuContribution(
                id: "terminal.context-open", order: 1, group: ContextMenuGroup.extras,
                title: { _ in String(localized: "Open Terminal Here") },
                when: { $0.selection.isEmpty || ($0.selection.count == 1 && $0.selection[0].isDirectory) },
                run: { ctx in TerminalActions.open(ctx.selection.first?.url ?? ctx.path, in: ctx) }, symbol: "terminal"))

        app.folderActions.add(
            FolderActionContribution(
                id: "folder.open-terminal", order: 60, title: { _ in String(localized: "Open Terminal Here") },
                run: { url, window in TerminalActions.open(url, in: window.commandContext(paneID: window.model.activePane.id)) }))

        app.overlays.add(OverlayContribution(id: "terminal.host", order: 900) { TerminalHostController(context: $0) })
        app.testState.add(TestStateContribution(id: "terminal") { TerminalProbe.snapshot() })
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ShellProcess.hangUpAll() }
        }
    }
}

@MainActor
enum TerminalActions {
    /// "Open Terminal Here" on a folder: a terminal in that folder, with the keyboard.
    static func open(_ folder: URL, in ctx: CommandContext) {
        SplitActions.finishEditing(in: ctx.window)
        if let id = ctx.model.openTerminal(in: folder, from: ctx.paneID) { focus(id, in: ctx.window) }
    }

    /// ⌃`: from a file pane to the tab's terminal (opened in this folder when there is none), from the terminal back to the files.
    static func toggle(_ ctx: CommandContext) {
        let tab = ctx.model.activeTab
        let pane = ctx.pane
        if !pane.listsFolder {
            if let session = TerminalSession.all[pane.id], ctx.window.window?.firstResponder === session.view {
                if let files = ctx.model.revealFilePane(near: pane.id) { focus(files, in: ctx.window) }
            } else {
                focus(pane.id, in: ctx.window)
            }
        } else if let terminal = tab.nearestTerminal(to: pane.id) {
            focus(terminal, in: ctx.window)
        } else {
            open(pane.path, in: ctx)
        }
    }

    /// Make the pane active and give it the keyboard — now, and once more when its view has just been made.
    private static func focus(_ id: PaneID, in window: WindowContext) {
        SplitActions.activate(id, in: window)
        Task { if window.model.activeTab.activePaneID == id { SplitActions.focusActivePane(in: window) } }
    }
}

/// Invisible, one per window: ends the shells whose pane is gone (closed, a smaller split) or is no terminal any more, and all
/// of the window's when it closes.
final class TerminalHostController: NSViewController {
    private let context: WindowContext
    private var loop: ObservationLoop?

    init(context: WindowContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() { view = TerminalPassthroughView() }

    override func viewDidLoad() {
        super.viewDidLoad()
        loop = ObservationLoop { [weak self] in self?.look() }
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: nil)
    }

    private func look() {
        let terminals = Set(context.model.state.tabs.flatMap(\.terminalPanes).map(\.id))
        for (id, session) in TerminalSession.all where session.model === context.model && !terminals.contains(id) {
            session.end()
        }
    }

    @objc private func windowWillClose(_ note: Notification) {
        guard let window = note.object as? NSWindow, window === context.window else { return }
        for session in Array(TerminalSession.all.values) where session.model === context.model { session.end() }
    }
}

private final class TerminalPassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

enum TerminalProbe {
    @MainActor
    static func snapshot() -> [String: Any] {
        let focused = AppServices.shared.windows.focused
        let terminals = TerminalSession.all.values.sorted { $0.paneID.raw < $1.paneID.raw }.map { session -> [String: Any] in
            let pane = session.model?.pane(session.paneID)
            let terminal = session.view.getTerminal()
            return [
                "pane": session.paneID.raw,
                "pid": Int(session.pid ?? 0),
                "running": session.isRunning,
                "columns": terminal.cols,
                "rows": terminal.rows,
                "folder": pane?.path.path ?? "",
                "title": pane.map {
                    TerminalTitle.make(shell: session.shellName, folder: $0.path.path, home: AppServices.shared.environment.home.path)
                } ?? "",
                "focused": focused?.window?.firstResponder === session.view,
                "text": session.text,
                "screen": session.screen,
                "insertion": session.view.lastInsertion,
                "selection": session.view.getSelection() ?? "",
            ]
        }
        return ["terminals": terminals]
    }
}
