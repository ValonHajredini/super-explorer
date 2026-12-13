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

        app.commands.add(
            Command(
                id: "terminal.open-new-pane", order: 461, title: String(localized: "Open Terminal in New Pane"),
                menu: .view(40, order: 2), symbol: "terminal", run: { TerminalActions.openNewPane($0) }))
        app.commands.add(
            Command(
                id: "terminal.follow", order: 462, title: String(localized: "Terminal Follows Folder"), menu: .view(40, order: 3),
                when: { $0.model.activeTab.hasTerminal }, checked: { _ in TerminalSettings.shared.follow },
                run: { _ in TerminalSettings.shared.setFollow(!TerminalSettings.shared.follow) }))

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
        _ = TerminalCloseGuard.shared  // it listens for a logout or shutdown from launch on, not from the first close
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

    /// "Open Terminal in New Pane": one more terminal in this pane's folder.
    static func openNewPane(_ ctx: CommandContext) {
        SplitActions.finishEditing(in: ctx.window)
        if let id = ctx.model.openNewTerminal(in: ctx.path, from: ctx.paneID) { focus(id, in: ctx.window) }
    }

    /// ⌃`: from a file pane to its terminal, else the nearest one (opened in this folder when the tab has none); from a terminal
    /// back to the file pane it follows.
    static func toggle(_ ctx: CommandContext) {
        let tab = ctx.model.activeTab
        let pane = ctx.pane
        if !pane.listsFolder {
            if let session = TerminalSession.all[pane.id], ctx.window.window?.firstResponder === session.view {
                // `filePane(near:)` is the one it follows, else the nearest
                if let files = ctx.model.revealFilePane(near: pane.id) { focus(files, in: ctx.window) }
            } else {
                focus(pane.id, in: ctx.window)
            }
        } else if let terminal = tab.terminal(following: pane.id) ?? tab.nearestTerminal(to: pane.id) {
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

/// Invisible, one per window: tells each terminal where the file pane it follows is, ends the shells whose pane is gone (closed,
/// a smaller split) or is no terminal any more, and all of the window's when it closes.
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
        let tab = context.model.activeTab
        for (id, session) in TerminalSession.all where session.model === context.model {
            guard terminals.contains(id) else {
                session.end()
                continue
            }
            let target = tab.followTarget(of: id)
            session.paneShows(target, folder: target.flatMap { context.model.pane($0)?.path })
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
                "follows": session.model?.activeTab.followTarget(of: session.paneID)?.raw ?? "",
                "atPrompt": session.atPrompt,
                "busy": session.runningCommand ?? "",
                "selection": session.view.getSelection() ?? "",
            ]
        }
        return ["terminals": terminals, "follow": TerminalSettings.shared.follow, "question": TerminalCloseGuard.shared.state]
    }
}
