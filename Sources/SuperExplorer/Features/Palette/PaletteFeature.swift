import AppKit
import SuperExplorerCore

/// K1 · The command palette (⌘K, Go ▸ Command Palette…): type to find every command that can run now, the Favorites, the
/// folders recently visited and the open tabs.
final class PaletteFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.commands.add(
            Command(
                id: PaletteCatalog.openCommandID, title: String(localized: "Command Palette…"), keys: KeyChord("cmd+k"),
                menu: .go(40, order: 1), symbol: "command",
                // a name being typed keeps the keyboard
                when: { !(InlineRename.current != nil && $0.window.window?.firstResponder is NSText) },
                run: { Palette.present(in: $0) }))

        // nothing to see: it notes the folders this window's panes visit
        app.overlays.add(OverlayContribution(id: "palette.visits", make: { PaletteVisitTracker(context: $0) }))

        FollowMoves.shared.register("palette", onMoves: { PaletteStore.shared.follow($0) })
        FollowMoves.shared.register("palette", onTrashed: { PaletteStore.shared.forget(trashed: $0) })

        app.testState.add(TestStateContribution(id: "palette") { Palette.testState })
    }
}

/// The one palette that can be open.
enum Palette {
    private static var open: (panel: PalettePanel, view: PaletteViewController)?
    /// A palette is on screen (read-only: Getting Started's "Open the command palette" ticks when this turns true).
    static var isOpen: Bool { open != nil }
    private static var clickMonitor: Any?

    static func present(in context: CommandContext) {
        guard let controller = context.window.controller, let window = controller.window else { return }
        // one palette: asked for in another window, it moves there
        if open != nil, open?.panel.sheetParent !== window { dismiss() }
        guard open == nil, window.attachedSheet == nil else { return }
        // asked for while another window (Get Info, the Inspector) has the keyboard: the typing has to come here
        if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
        let view = PaletteViewController(controller: controller, context: context)
        let panel = PalettePanel(contentViewController: view)
        panel.styleMask = [.titled]
        panel.preventsApplicationTerminationWhenModal = false  // there is nothing to lose here: ⌘Q quits
        panel.onClose = { dismiss() }
        panel.onOpenInNewTab = { [weak view] in view?.openSelectionInNewTab() }
        view.dismissThen = { dismiss(then: $0) }
        open = (panel, view)
        window.beginSheet(panel) { [weak panel] _ in
            if let panel { closed(panel) }
        }
        view.focusField()
        // a click on the window behind closes it, as with a menu (the click goes no further)
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak window] event in
            guard open != nil, let window, event.window === window else { return event }
            dismiss()
            return nil
        }
        // folders deleted since they were visited are not offered
        Task { [weak view] in
            if await PaletteStore.shared.dropMissing() { view?.refreshFolders() }
        }
    }

    static func dismiss(then action: (() -> Void)? = nil) {
        guard let panel = open?.panel else { return }
        panel.sheetParent?.endSheet(panel)
        panel.orderOut(nil)
        closed(panel)
        // on the next turn: the window has its keyboard back, and a command that opens a sheet of its own can
        if let action { DispatchQueue.main.async { action() } }
    }

    private static func closed(_ panel: PalettePanel) {
        guard open?.panel === panel else { return }
        open = nil
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    static var testState: [String: Any] {
        let recents = PaletteStore.shared.recents
        var state: [String: Any] = ["open": open != nil, "recentCommands": recents.commands, "recentFolders": recents.folders]
        guard let open else { return state }
        state["query"] = open.view.query
        state["blocksQuit"] = open.panel.preventsApplicationTerminationWhenModal
        state["windowNumber"] = open.panel.sheetParent?.windowNumber ?? 0
        state["selected"] = open.view.selectedRow?.id ?? ""
        state["sections"] = open.view.sections.map { section -> [String: Any] in
            [
                "kind": section.kind.rawValue,
                "rows": section.rows.map { row -> [String: Any] in
                    [
                        "id": row.id, "kind": row.kind.rawValue, "title": row.title, "hint": row.hint, "shortcut": row.shortcut,
                        "tag": row.tag.rawValue, "checked": row.isChecked, "marked": marked(row.title, row.titleMarks),
                        "hintMarked": marked(row.hint, row.hintMarks),
                    ]
                },
            ]
        }
        return state
    }

    private static func marked(_ text: String, _ marks: [Int]) -> String {
        let characters = Array(text)
        return String(marks.filter { $0 < characters.count }.map { characters[$0] })
    }
}

/// Follows one window's panes and notes each folder they go to (by any means: a double-click, the path bar, Back, the palette).
/// A view that shows nothing and takes no click.
final class PaletteVisitTracker: NSViewController {
    private let context: WindowContext
    private var seen: [PaneID: String] = [:]
    private var loop: ObservationLoop?

    init(context: WindowContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        view = PassthroughView()
        // a window the session brings back was not "visited" now: its folders are noted when it goes somewhere
        if SessionRecorder.shared.isRestoring {
            for pane in context.model.activeTab.panes { seen[pane.id] = pane.path.path }
        }
        loop = ObservationLoop { [weak self] in self?.noteVisits() }
    }

    private func noteVisits() {
        let tab = context.model.activeTab
        var others: [String] = [], active: [String] = []
        for pane in tab.panes where seen[pane.id] != pane.path.path {
            seen[pane.id] = pane.path.path
            if pane.id == tab.activePaneID { active.append(pane.path.path) } else { others.append(pane.path.path) }
        }
        seen = seen.filter { entry in tab.panes.contains { $0.id == entry.key } }
        // the active pane's folder last, so it is the most recent
        if !others.isEmpty || !active.isEmpty { PaletteStore.shared.note(folders: others + active) }
    }
}
