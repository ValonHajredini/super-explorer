import AppKit

/// Does the user see this tab? Asked by whatever need not work for a tab in the background (X28): painting a terminal, measuring folders,
/// reading the free space.
///
/// `NSWindow.isVisible` does not answer it: it is **true for a tab behind another one** (measured on macOS 27 — the window is not ordered out).
/// The occlusion state does, and knows of covered windows, too, but there are Macs where it never says "visible" (a VM's, measured): use that
/// one only for something that may just as well stand still.
extension NSWindow {
    /// The showing tab of a window that is on screen: not a tab behind another one, not put away (TM9), not minimised.
    var isShown: Bool {
        guard isVisible, !isMiniaturized else { return false }
        return tabGroup?.selectedWindow.map { $0 === self } ?? true
    }

    /// Runs `changed` whenever `isShown` may have changed — another tab was chosen, the window went or came back —, for as long as what
    /// this returns is kept. (AppKit changes both on the main thread.)
    func observeShown(_ changed: @escaping @MainActor () -> Void) -> [NSKeyValueObservation] {
        [
            observe(\.tabGroup?.selectedWindow) { _, _ in MainActor.assumeIsolated { changed() } },
            observe(\.isVisible) { _, _ in MainActor.assumeIsolated { changed() } },
        ]
    }
}
