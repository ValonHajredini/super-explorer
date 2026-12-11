import AppKit
import SuperExplorerCore

/// Lays out the active tab's panes. One pane now (`TabLayout.single`); the split story adds right / down / quad here.
final class PaneAreaViewController: NSViewController {
    private let context: WindowContext
    private var controllers: [PaneID: PaneViewController] = [:]
    private var order: [PaneID] = []
    private var loop: ObservationLoop?
    private let split = NSSplitView()

    init(context: WindowContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        split.isVertical = true  // panes side by side
        split.dividerStyle = .thin
        view = split
        loop = ObservationLoop { [weak self] in self?.sync() }
    }

    private func sync() {
        let tab = context.model.activeTab
        let ids = tab.panes.map(\.id)
        if ids == order { return }
        // add / remove pane controllers to match the tab
        for id in order where !ids.contains(id) {
            if let vc = controllers.removeValue(forKey: id) {
                split.removeArrangedSubview(vc.view)
                vc.view.removeFromSuperview()
                vc.removeFromParent()
            }
        }
        for id in ids where controllers[id] == nil {
            let vc = PaneViewController(context: context.paneContext(id))
            controllers[id] = vc
            addChild(vc)
            split.addArrangedSubview(vc.view)
        }
        order = ids
    }

    func focusActivePane() {
        guard let vc = controllers[context.model.activePane.id] else { return }
        vc.focusContent()
    }
}
