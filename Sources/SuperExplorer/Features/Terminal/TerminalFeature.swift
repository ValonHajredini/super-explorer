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

        Self.registerSplitCommands(in: app)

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

extension TerminalFeature {
    /// Split the terminal as often as you like (TM3): View ▸ Terminal ▸ …. **Keys — none is Finder's, none collides with another command
    /// here** (checked against the registry): the app's own pair ⌃⌘ (⌃⌘1–4 are SP1's layouts) with the key that looks like the
    /// divider the split makes — ⌃⌘\ a vertical line (Split Right), ⌃⌘- a horizontal one (Split Down) — ⌃⌘W closes the split (⌘W
    /// keeps closing the tab), ⌃⌘] / ⌃⌘[ go to the next / previous shell (as ⌘] / ⌘[ walk Back / Forward), ⌃⌘ + arrows to the shell
    /// beside, ⌃⌘= makes them equal (SP1's equalize is ⌃⌥⌘=). ⌘D / ⇧⌘D (iTerm's) are Finder's Duplicate / Go to Desktop, ⌥⌘ arrows are
    /// SP1's next / previous PANE. Every one has ⌘, so it reaches the menu from the terminal view too: plain keys and ⌃-letters stay
    /// the shell's.
    static func registerSplitCommands(in app: AppRegistry) {
        let submenu = String(localized: "Terminal")
        let inTerminal: @MainActor (CommandContext) -> Bool = { $0.pane.isTerminal && !$0.isEditingText }
        let several: @MainActor (CommandContext) -> Bool = { inTerminal($0) && $0.pane.hasSplitShells }
        func add(
            _ id: String, order: Int, _ title: String, _ keys: String, placement: MenuPlacement, symbol: String? = nil,
            when: @escaping @MainActor (CommandContext) -> Bool, run: @escaping @MainActor (CommandContext) -> Void
        ) {
            app.commands.add(
                Command(id: id, order: order, title: title, keys: KeyChord(keys), menu: placement, symbol: symbol, when: when, run: run))
        }
        add(
            "terminal.split-right", order: 470, String(localized: "Split Terminal Right"), "ctrl+cmd+\\",
            placement: .view(41, order: 1, submenu: submenu), symbol: "rectangle.split.2x1", when: inTerminal,
            run: { TerminalActions.split(.columns, shell: $0.pane.focusedShell, in: $0) })
        add(
            "terminal.split-down", order: 471, String(localized: "Split Terminal Down"), "ctrl+cmd+-",
            placement: .view(41, order: 2, submenu: submenu), symbol: "rectangle.split.1x2", when: inTerminal,
            run: { TerminalActions.split(.rows, shell: $0.pane.focusedShell, in: $0) })
        add(
            "terminal.close-split", order: 472, String(localized: "Close Terminal Split"), "ctrl+cmd+w",
            placement: .view(41, order: 3, submenu: submenu), when: several,
            run: { TerminalActions.closeSplit(shell: $0.pane.focusedShell, in: $0) })
        add(
            "terminal.next-split", order: 473, String(localized: "Next Terminal Split"), "ctrl+cmd+]",
            placement: .view(42, order: 1, submenu: submenu), when: several,
            run: { TerminalActions.go(in: $0) { $0.next(after: $1) } })
        add(
            "terminal.previous-split", order: 474, String(localized: "Previous Terminal Split"), "ctrl+cmd+[",
            placement: .view(42, order: 2, submenu: submenu), when: several,
            run: { TerminalActions.go(in: $0) { $0.previous(before: $1) } })
        let directions: [(TerminalDirection, String, String, String)] = [
            (.left, String(localized: "Go to Terminal Split on the Left"), "left", "terminal.split-left"),
            (.right, String(localized: "Go to Terminal Split on the Right"), "right", "terminal.split-right-of"),
            (.up, String(localized: "Go to Terminal Split Above"), "up", "terminal.split-above"),
            (.down, String(localized: "Go to Terminal Split Below"), "down", "terminal.split-below"),
        ]
        for (index, entry) in directions.enumerated() {
            add(
                entry.3, order: 475 + index, entry.1, "ctrl+cmd+\(entry.2)", placement: .view(42, order: 3 + index, submenu: submenu),
                when: { several($0) && TerminalActions.neighbour($0, entry.0) != nil },
                run: { ctx in TerminalActions.go(in: ctx) { $0.neighbour(of: $1, entry.0) } })
        }
        add(
            "terminal.equalize-splits", order: 480, String(localized: "Equalize Terminal Splits"), "ctrl+cmd+=",
            placement: .view(43, order: 1, submenu: submenu), when: several,
            run: { $0.model.equalizeTerminalShells(in: $0.paneID) })
    }
}

@MainActor
enum TerminalActions {
    /// "Open Terminal Here" on a folder: a terminal in that folder, with the keyboard (TM4: never in place of a file pane).
    static func open(_ folder: URL, in ctx: CommandContext) {
        SplitActions.finishEditing(in: ctx.window)
        arrive(ctx.model.openTerminal(in: folder, from: ctx.paneID), folder: folder, in: ctx)
    }

    /// "Open Terminal in New Pane": one more terminal in this pane's folder.
    static func openNewPane(_ ctx: CommandContext) {
        SplitActions.finishEditing(in: ctx.window)
        arrive(ctx.model.openNewTerminal(in: ctx.path, from: ctx.paneID), folder: ctx.path, in: ctx)
    }

    /// What the model made of the request (`TerminalPlacement`): a pane gets the keyboard; a full tab with a terminal gets a new shell in
    /// the nearest terminal (Split Right of its focused shell, in `folder`) — when TM3's minimum size refuses it, that terminal is
    /// just the active pane, with the same quiet beep; four file panes and no terminal: nothing is replaced, the user is told.
    private static func arrive(_ placed: TerminalPlacement?, folder: URL, in ctx: CommandContext) {
        guard let placed else { return }
        switch placed.outcome {
        case .pane:
            focus(placed.id, in: ctx.window)
        case .shell:
            guard let shell = ctx.model.pane(placed.id)?.focusedShell else { return }
            if let new = trySplit(.columns, shell: shell, pane: placed.id, folder: folder, in: ctx) {
                focus(shell: new, in: placed.id, window: ctx.window)
            } else {
                focus(placed.id, in: ctx.window)
            }
        case .noRoom:
            refusedOpens += 1
            if !AppServices.shared.environment.isE2E { NSSound.beep() }
            FileOpAlerts.shared.show(
                title: String(localized: "All four panes are in use."), detail: String(localized: "Close one to open a terminal."),
                style: .informational, on: ctx.window.window)
        }
    }

    /// Terminals not opened because the tab had four file panes (the test driver).
    private(set) static var refusedOpens = 0

    /// ⌃`: from a file pane to its terminal, else the nearest one (opened in this folder when the tab has none); from a terminal
    /// back to the file pane it follows.
    static func toggle(_ ctx: CommandContext) {
        let tab = ctx.model.activeTab
        let pane = ctx.pane
        if pane.isTerminal {
            if TerminalSession.sessions(inPane: pane).contains(where: { ctx.window.window?.firstResponder === $0.view }) {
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

    // MARK: the shells of a split terminal (TM3)

    /// The view controller of a terminal pane, if it is shown.
    static func controller(for paneID: PaneID, in window: WindowContext) -> TerminalViewController? {
        window.window?.contentViewController?.paneController(paneID)?.children.compactMap { $0 as? TerminalViewController }.first
    }

    /// Make `shell` the pane's focused one, the pane the active one, and give the shell the keyboard — as soon as its screen is there.
    static func focus(shell: TerminalShellID, in paneID: PaneID, window: WindowContext) {
        window.model.activatePane(paneID)
        window.model.focusTerminalShell(in: paneID, shell: shell)
        controller(for: paneID, in: window)?.focus(shell: shell)
    }

    /// Split `shell` of the pane in `ctx` along `axis`: the new shell, in the same folder, has the keyboard. A shell that would be left
    /// smaller than `TerminalSplitLimits` in either half is not split: a quiet beep (nothing under e2e) — there is no other limit.
    static func split(_ axis: TerminalSplitAxis, shell: TerminalShellID, in ctx: CommandContext) {
        guard ctx.pane.isTerminal, ctx.pane.shells.contains(shell) else { return }
        guard let new = trySplit(axis, shell: shell, pane: ctx.paneID, folder: nil, in: ctx) else { return }
        focus(shell: new, in: ctx.paneID, window: ctx.window)
    }

    /// The split itself, for `split` and for a terminal asked for in a full tab: the new shell (started in `folder`, else where `shell`
    /// is), or `nil` when there is not room for it (counted, a quiet beep) or the pane has no such shell.
    private static func trySplit(
        _ axis: TerminalSplitAxis, shell: TerminalShellID, pane paneID: PaneID, folder: URL?, in ctx: CommandContext
    ) -> TerminalShellID? {
        if let size = controller(for: paneID, in: ctx.window)?.splitHost.size(of: shell), size.width > 1, size.height > 1,
            !TerminalSplitLimits.canSplit(width: Double(size.width), height: Double(size.height), axis: axis)
        {
            refusedSplits += 1
            if !AppServices.shared.environment.isE2E { NSSound.beep() }
            return nil
        }
        SplitActions.finishEditing(in: ctx.window)
        return ctx.model.splitTerminalShell(in: paneID, shell: shell, along: axis, in: folder)
    }

    /// Splits refused for lack of room (the test driver).
    private(set) static var refusedSplits = 0

    /// Close one split: only that shell ends — asking first when it is busy (the others are not asked about) — and its sibling takes its room.
    static func closeSplit(shell: TerminalShellID, in ctx: CommandContext) {
        guard ctx.pane.hasSplitShells, ctx.pane.shells.contains(shell) else { return }
        let window = ctx.window, paneID = ctx.paneID
        TerminalCloseGuard.shared.whenAllowed(endingShells: [shell], in: paneID, on: window.window) {
            // the question was up for a while: a sibling that exited meanwhile must not turn "close this split" into "close the pane"
            guard window.model.pane(paneID)?.hasSplitShells == true else { return }
            SplitActions.finishEditing(in: window)
            window.model.closeTerminalShell(in: paneID, shell: shell)
        }
    }

    /// The shell beside the pane's focused one.
    static func neighbour(_ ctx: CommandContext, _ direction: TerminalDirection) -> TerminalShellID? {
        guard let split = ctx.pane.terminalSplit else { return nil }
        return split.tree.neighbour(of: split.focused, direction)
    }

    /// Go to another shell of the pane: `pick` says which, from the tree and the focused one.
    static func go(in ctx: CommandContext, _ pick: (TerminalSplitTree, TerminalShellID) -> TerminalShellID?) {
        guard let split = ctx.pane.terminalSplit, let target = pick(split.tree, split.focused) else { return }
        focus(shell: target, in: ctx.paneID, window: ctx.window)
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
        let live = Set(context.model.state.tabs.flatMap(\.terminalPanes).flatMap(\.shells))
        let tab = context.model.activeTab
        for (id, session) in TerminalSession.all where session.model === context.model {
            guard live.contains(id), let pane = context.model.pane(session.paneID) else {
                session.end()
                continue
            }
            // only the pane's primary shell follows the file pane beside it (TM2); the others never move one
            let primary = pane.primaryShell == id
            let target = primary ? tab.followTarget(of: pane.id) : nil
            let folder = target.flatMap { context.model.pane($0)?.path }
            session.primaryChanged(to: primary, target: target, folder: folder)
            if primary { session.paneShows(target, folder: folder) }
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
        func context(of session: TerminalSession) -> WindowContext? {
            AppServices.shared.windows.controllers.first { $0.context.model === session.model }?.context
        }
        // the shells of every pane, pane by pane, each pane's in reading order
        let sessions = TerminalSession.all.values.sorted { a, b in
            if a.paneID.raw != b.paneID.raw { return a.paneID.raw < b.paneID.raw }
            let order = a.model?.pane(a.paneID)?.shells ?? []
            return (order.firstIndex(of: a.shellID) ?? 0) < (order.firstIndex(of: b.shellID) ?? 0)
        }
        let terminals = sessions.map { session -> [String: Any] in
            let pane = session.model?.pane(session.paneID)
            let terminal = session.view.getTerminal()
            let folder = session.folder?.path ?? ""
            let frame = context(of: session).flatMap { TerminalActions.controller(for: session.paneID, in: $0)?.splitHost.shellFrames()[session.shellID] }
            return [
                "pane": session.paneID.raw,
                "paneID": session.paneID.raw,
                "shellID": session.shellID.raw,
                "primary": session.isPrimary,
                "pid": Int(session.pid ?? 0),
                "running": session.isRunning,
                "columns": terminal.cols,
                "rows": terminal.rows,
                "folder": folder,
                "title": pane.map { _ in
                    TerminalTitle.make(shell: session.shellName, folder: folder, home: AppServices.shared.environment.home.path)
                } ?? "",
                "focused": focused?.window?.firstResponder === session.view,
                "modelFocus": pane?.focusedShell == session.shellID,
                "frame": ["x": frame?.minX ?? 0, "y": frame?.minY ?? 0, "width": frame?.width ?? 0, "height": frame?.height ?? 0],
                "text": session.text,
                "screen": session.screen,
                "insertion": session.view.lastInsertion,
                "picturePastes": session.view.picturePastes,
                "programCopies": session.view.programCopies,
                "paintings": session.view.paintings,
                "painted": session.view.isPainted,
                "shown": session.view.isShown,
                "follows": session.isPrimary ? session.model?.activeTab.followTarget(of: session.paneID)?.raw ?? "" : "",
                "atPrompt": session.atPrompt,
                "busy": session.runningCommand ?? "",
                "activity": session.lookAtActivity(seen: false).rawValue,
                "status": session.statusReport,
                "selection": session.view.getSelection() ?? "",
            ]
        }
        // the split of each terminal pane: the tree, where its dividers are, which shell has the focus
        var splits: [[String: Any]] = []
        for controller in AppServices.shared.windows.controllers {
            for pane in controller.context.model.state.tabs.flatMap(\.terminalPanes) {
                let host = TerminalActions.controller(for: pane.id, in: controller.context)?.splitHost
                let frames = host?.shellFrames() ?? [:]
                splits.append([
                    "pane": pane.id.raw,
                    "shells": pane.shells.map(\.raw),
                    "count": pane.shells.count,
                    "focused": pane.focusedShell.raw,
                    "primary": pane.primaryShell.raw,
                    "tree": tree(pane.terminalSplit?.tree ?? .leaf(pane.primaryShell)),
                    "dividers": host?.dividerReport() ?? [],
                    "markVisible": pane.shells.contains { host?.container(of: $0)?.isMarked == true },
                    "markColor": host?.container(of: pane.focusedShell)?.markColor ?? "",
                    "frames": Dictionary(uniqueKeysWithValues: frames.map { ($0.key.raw, ["x": $0.value.minX, "y": $0.value.minY, "width": $0.value.width, "height": $0.value.height]) }),
                ])
            }
        }
        return [
            "terminals": terminals, "splits": splits, "follow": TerminalSettings.shared.follow,
            "question": TerminalCloseGuard.shared.state, "refusedSplits": TerminalActions.refusedSplits, "refusedOpens": TerminalActions.refusedOpens,
        ]
    }

    private static func tree(_ node: TerminalSplitTree) -> [String: Any] {
        switch node {
        case .leaf(let id): ["shell": id.raw]
        case .split(let axis, let share, let first, let second):
            ["axis": axis.rawValue, "share": share, "first": tree(first), "second": tree(second)]
        }
    }
}
