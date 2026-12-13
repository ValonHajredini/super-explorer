import AppKit
import SwiftUI

/// sidebar | content | inspectors (the preview pane): the standard Liquid Glass layout of a macOS 26 app. The sidebar is the system's
/// sidebar (`NSSplitViewItem(sidebarWithViewController:)`); it and the inspectors start below the toolbar, because the title
/// bar's row belongs to the tab strip (TB1). The content extends
/// UNDER it (`automaticallyAdjustsSafeAreaInsets`) and the status bar is a bottom-aligned accessory of the content item,
/// so the system draws its glass / scroll-edge effect — nothing here imitates glass. The inspectors (the preview pane) are
/// `NSSplitViewItem(inspectorWithViewController:)` items to the right of the content: the same system glass, full height.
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
        sidebarItem.allowsFullHeightLayout = false  // below the tabs and the toolbar, which span the window (TB1)
        // the content runs under the floating sidebar and the toolbar; its safe area tells the views where the chrome is
        contentItem.automaticallyAdjustsSafeAreaInsets = true
        addSplitViewItem(sidebarItem)
        // an inspector never squeezes the panes below one column of the list (Hap's Q2.2: the panes keep their minimum)
        contentItem.minimumThickness = Metrics.contentMinWidth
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

        // docked panes on the right (the preview pane); each controller sizes, collapses and remembers itself
        for inspector in context.registry.inspectors.items {
            let controller = inspector.make(context)
            let item = NSSplitViewItem(inspectorWithViewController: controller)
            item.allowsFullHeightLayout = false
            item.holdingPriority = NSLayoutConstraint.Priority(NSLayoutConstraint.Priority.defaultLow.rawValue + 1)  // the panes absorb a window resize
            addSplitViewItem(item)
            (controller as? InspectorHosting)?.attached(to: item, in: self)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// The window's edge is being dragged (`BrowserWindowController.windowWillResize`): inspectors may step aside first.
    func windowWillResize(toWidth width: CGFloat, from current: CGFloat) {
        for item in splitViewItems { (item.viewController as? InspectorHosting)?.windowWillResize(toWidth: width, from: current) }
    }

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
