import Foundation

/// The seam to the window / tab machinery (N2) for Open in New Tab / Open in New Window. Both are `nil` until N2 sets them, and the two
/// context-menu lines (and their commands `file.open-in-new-tab` / `file.open-in-new-window`) stay hidden while they are:
///
///     WindowOpening.newTab = { window, urls in … }      // every selected folder, in selection order (≤ 20)
///     WindowOpening.newWindow = { window, urls in … }   // likewise (≤ 8)
///
/// Set in the tabs feature's `register(in:)`. `window` is the window the menu was opened in; the folders arrive as ONE call so the
/// closure decides the order of the tabs and which one comes to the front.
enum WindowOpening {
    static var newTab: (@MainActor (WindowContext, [URL]) -> Void)?
    static var newWindow: (@MainActor (WindowContext, [URL]) -> Void)?
    /// What the e2e recorder was asked (see `OpenWithFeature`'s test seam).
    static var recorded: [(kind: String, path: String)] = []
}
