import AppKit
import SuperExplorerCore

/// Lays out the active tab's panes: one, two side by side, two stacked, or four in a grid (SP1). The panes' view controllers live
/// here; `Features/SplitView/SplitGridView` puts their views in stock split views and keeps the dividers where the tab says.
final class PaneAreaViewController: NSViewController {
    private let context: WindowContext
    private var controllers: [PaneID: PaneViewController] = [:]
    private var loop: ObservationLoop?
    private var journeys = 0
    let grid = SplitGridView()

    init(context: WindowContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        view = grid
        grid.onUserResize = { [weak self] sizes in self?.context.model.setSplitSizes(sizes) }
        grid.onRearranged = { [weak self] in self?.focusActivePane() }
        grid.onKeyboardMoved = { [weak self] id in
            guard let model = self?.context.model, model.activeTab.activePaneID != id else { return }
            model.activatePane(id)
        }
        grid.onKeyboardLost = { [weak self] in self?.focusActivePane() }
        context.model.onDeparture = { [weak self] in
            guard let self, SplitActions.finishEditing(in: context) else { return }
            focusActivePane()
        }
        // the file whose name is being typed there is not shown any more: the name is kept, as when the user goes themselves
        context.model.onTakenElsewhere = { [weak self] id in
            guard let self, let pane = controllers[id]?.view, InlineRename.isEditing(in: pane) else { return }
            SplitActions.finishEditing(in: context)
            focusActivePane()
        }
        loop = ObservationLoop { [weak self] in self?.sync() }
    }

    private func sync() {
        let tab = context.model.activeTab
        let ids = tab.panes.map(\.id)
        // add / remove pane controllers to match the tab
        for id in controllers.keys where !ids.contains(id) {
            if let vc = controllers.removeValue(forKey: id) {
                vc.view.removeFromSuperview()
                vc.removeFromParent()
            }
        }
        for id in ids where controllers[id] == nil {
            let vc = PaneViewController(context: context.paneContext(id))
            controllers[id] = vc
            addChild(vc)
            _ = vc.view
        }
        grid.apply(
            shape: tab.shape, sizes: tab.split, views: controllers.mapValues(\.view), active: tab.activePaneID,
            minimums: tab.paneMinimums())
        // the keyboard is in a terminal and something made a file pane the active one without a click (the sidebar, ⌘↑): the
        // active pane and the keyboard never part (SP1), so the keyboard follows
        if let typing = grid.keyboardPane, typing != tab.activePaneID, tab.panes.contains(where: { $0.id == typing && $0.isTerminal }) {
            focusActivePane()
        }
        // …and the user went to a folder (Back, a row of the sidebar) or chose another view while the search field, the address bar or the
        // title in the preview had the keyboard: they are done there, as in Finder, and the arrows are the files' (X28)
        if journeys != context.model.journeys {
            journeys = context.model.journeys
            if context.isInTextOutsideThePanes { focusActivePane() }
        }
    }

    func focusActivePane() {
        guard let vc = controllers[context.model.activePane.id] else { return }
        vc.focusContent()
    }
}
