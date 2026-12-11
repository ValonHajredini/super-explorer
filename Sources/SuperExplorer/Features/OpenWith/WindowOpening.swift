import Foundation

/// The seam to the window / tab machinery (N2) for Open in New Tab / Open in New Window. Both are `nil` until N2 sets them, and the two
/// context-menu lines (and their commands `file.open-in-new-tab` / `file.open-in-new-window`) stay hidden while they are:
///
///     WindowOpening.newTab = { window, url in window.openInNewTab(url) }
///     WindowOpening.newWindow = { window, url in window.openInNewWindow(url) }
///
/// One line each, in the tabs feature's `register(in:)`. `window` is the window the menu was opened in.
enum WindowOpening {
    static var newTab: (@MainActor (WindowContext, URL) -> Void)?
    static var newWindow: (@MainActor (WindowContext, URL) -> Void)?
    /// What the e2e recorder was asked (see `OpenWithFeature`'s test seam).
    static var recorded: [(kind: String, path: String)] = []
}
