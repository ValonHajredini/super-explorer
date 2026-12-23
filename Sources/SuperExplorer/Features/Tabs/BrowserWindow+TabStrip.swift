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
        installTitleBarBackdrop(in: titlebar)
        strip.watchSidebar()  // TB2: the first tab starts where the sidebar ends, live
        return strip
    }

    /// One colour behind the tabs and the toolbar, across the window.
    ///
    /// On macOS 26+ the title bar is see-through and the glass of the sidebar and of the inspector runs up behind it to the window's
    /// top edge, whatever `allowsFullHeightLayout` says: the part of the title bar over them took their tint, so a tab that crossed
    /// the sidebar's edge was drawn in two colours. The backdrop is the window's own background material (what shows behind the
    /// title bar everywhere else), put at the bottom of the system's title bar background view — the title bar view's sibling —
    /// so the light tint the system lays over a title bar still lies over it. Measured: inside the title bar view itself, or beside
    /// the background view, it covered that tint and the bar turned as dark as the list. macOS 15 draws an opaque title bar of
    /// its own: nothing to add there.
    private func installTitleBarBackdrop(in titlebar: NSView) {
        guard #available(macOS 26, *) else { return }
        // found by its place, not by a private name: the bottom-most of the views that lie BELOW the title bar view (one that
        // lies above it — the decoration view — would put the backdrop over the tabs). Without one the backdrop goes into the
        // title bar view itself: still one colour, a shade darker
        let background = titlebar.superview?.subviews.prefix { $0 !== titlebar }.first
        let host = background ?? titlebar
        let backdrop = TitleBarBackdropView(frame: host.bounds)
        backdrop.material = .contentBackground
        backdrop.blendingMode = .withinWindow
        backdrop.autoresizingMask = [.width, .height]
        backdrop.setAccessibilityElement(false)
        host.addSubview(backdrop, positioned: .below, relativeTo: nil)
    }
}

/// The title bar's backdrop takes no click: a press on the bar's empty part is the title bar's own (drag the window, double-click).
private final class TitleBarBackdropView: NSVisualEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
