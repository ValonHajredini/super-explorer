import AppKit
import SwiftUI

/// sidebar | content (| preview, later): the standard Liquid Glass layout of a macOS 26 app. The sidebar is the system's
/// floating glass sidebar (`NSSplitViewItem(sidebarWithViewController:)` + a full-size-content window), the content extends
/// UNDER it (`automaticallyAdjustsSafeAreaInsets`) and the status bar is a bottom-aligned accessory of the content item,
/// so the system draws its glass / scroll-edge effect — nothing here imitates glass.
final class MainSplitViewController: NSSplitViewController {
    private let context: WindowContext
    private let sidebarItem: NSSplitViewItem
    private let contentItem: NSSplitViewItem
    private let contentController: ContentViewController
    private var statusBarLoop: ObservationLoop?

    init(context: WindowContext) {
        self.context = context
        let hosting = NSHostingController(rootView: SidebarView(context: context))
        hosting.sizingOptions = []
        sidebarItem = NSSplitViewItem(sidebarWithViewController: hosting)
        contentController = ContentViewController(context: context)
        contentItem = NSSplitViewItem(viewController: contentController)
        super.init(nibName: nil, bundle: nil)
        sidebarItem.minimumThickness = Metrics.sidebarMinWidth
        sidebarItem.maximumThickness = Metrics.sidebarMaxWidth
        sidebarItem.canCollapse = true
        // the content runs under the floating sidebar and the toolbar; its safe area tells the views where the chrome is
        contentItem.automaticallyAdjustsSafeAreaInsets = true
        addSplitViewItem(sidebarItem)
        addSplitViewItem(contentItem)

        // bars above the status bar (the path bar, where Finder has it): added before it — a later accessory sits below an earlier one
        for bar in context.registry.bottomBars.items { contentItem.addBottomAlignedAccessoryViewController(bar.make(context)) }
        let status = NSSplitViewItemAccessoryViewController()
        status.view = NSHostingView(rootView: StatusBarView(context: context))
        status.view.frame.size.height = Metrics.statusBarHeight
        status.automaticallyAppliesContentInsets = true
        // View ▸ Hide Status Bar (ST1): the accessory goes, the list gets its room back
        statusBarLoop = ObservationLoop { [weak status] in status?.isHidden = StatusBarVisibility.shared.isHidden }
        contentItem.addBottomAlignedAccessoryViewController(status)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLayout() {
        super.viewDidLayout()
        if !didSetInitialWidth, splitView.bounds.width > 0 {
            didSetInitialWidth = true
            splitView.setPosition(Metrics.sidebarWidth, ofDividerAt: 0)
        }
    }
    private var didSetInitialWidth = false

    /// View ▸ Show / Hide Sidebar (⌃⌘S) is `toggleSidebar:` — NSSplitViewController implements it.
    var isSidebarCollapsed: Bool { sidebarItem.isCollapsed }

    func focusActivePane() { contentController.focusActivePane() }
}
