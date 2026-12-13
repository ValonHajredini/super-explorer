import AppKit

extension BrowserWindow {
    /// AppKit's own tab bar is a title bar accessory it adds under the toolbar (for two or more tabs, or View ▸ Show Tab Bar).
    /// The app draws the tabs itself (`TabStripView`, in the title bar), so that accessory is kept hidden. It is the only
    /// `.bottom` accessory a browser window gets; the app adds none.
    override func addTitlebarAccessoryViewController(_ childViewController: NSTitlebarAccessoryViewController) {
        super.addTitlebarAccessoryViewController(childViewController)
        if childViewController.layoutAttribute == .bottom, ProcessInfo.processInfo.environment["SE_TBX"] != "nohide" { childViewController.isHidden = true }
    }

    override func insertTitlebarAccessoryViewController(_ childViewController: NSTitlebarAccessoryViewController, at index: Int) {
        super.insertTitlebarAccessoryViewController(childViewController, at: index)
        if childViewController.layoutAttribute == .bottom, ProcessInfo.processInfo.environment["SE_TBX"] != "nohide" { childViewController.isHidden = true }
    }

    /// Is AppKit's bar showing after all? (The test driver reports it: it must never be.)
    var showsSystemTabBar: Bool {
        titlebarAccessoryViewControllers.contains { $0.layoutAttribute == .bottom && !$0.isHidden }
    }

    /// Put the strip in the title bar's own row, across the window and under the traffic lights.
    ///
    /// A plain subview of the title bar view (the close button's `superview`), not a `.left` accessory: the app's binary is stamped
    /// with SDK 26 (SwiftPM stamps the deployment target), and AppKit then gives such an accessory BOTH rows of the `.expanded`
    /// title bar, over the toolbar. A frame pinned to the top row behaves the same whatever the stamp.
    func installTabStrip(for controller: BrowserWindowController) -> TabStripView {
        let strip = TabStripView(controller: controller)
        guard let close = standardWindowButton(.closeButton), let titlebar = close.superview else { return strip }
        let height = TabStripView.height
        strip.frame = NSRect(x: 0, y: titlebar.bounds.height - height, width: titlebar.bounds.width, height: height)
        strip.autoresizingMask = [.width, .minYMargin]
        titlebar.addSubview(strip, positioned: .below, relativeTo: close)
        return strip
    }
}
