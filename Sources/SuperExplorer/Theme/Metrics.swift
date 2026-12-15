import AppKit

/// Layout numbers for the window (from the Main artboard where macOS has no standard of its own). The STYLE is macOS's: system
/// fonts at standard sizes, system semantic colours, stock controls — never a hand-picked colour or a custom-drawn control.
enum Metrics {
    static let sidebarWidth: CGFloat = 210
    static let sidebarMinWidth: CGFloat = 180
    static let sidebarMaxWidth: CGFloat = 320
    /// The least the panes keep when an inspector (the preview pane) takes room on the right: one column of the list.
    static let contentMinWidth: CGFloat = 320
    /// The window the list had (1100 wide) plus the preview pane's 300: opening the pane at its default width leaves the list as wide as before.
    // 724, not 700: the tab strip's row above the toolbar (TB1) and the toolbar's Finder-sized buttons (X21) make the title bar 76 pt,
    // 24 more than a unified one; the files keep their room
    static let windowSize = NSSize(width: 1400, height: 724)
    static let windowMinSize = NSSize(width: 640, height: 400)

    static let statusBarHeight: CGFloat = 26
    static let rowIconSize: CGFloat = 16
    static let sidebarIconSize: CGFloat = 16
    static let cellSidePadding: CGFloat = 4

    // list columns: Name flexes, the rest are the artboard's grid `minmax(0,1fr) 170px 120px 90px`
    static let nameColumnMinWidth: CGFloat = 200
    static let dateColumnWidth: CGFloat = 170
    static let kindColumnWidth: CGFloat = 120
    static let sizeColumnWidth: CGFloat = 90

    /// The system's standard control font (13 pt).
    static var bodyFont: NSFont { .systemFont(ofSize: NSFont.systemFontSize) }
}
