import AppKit
import Observation
import SuperExplorerCore

/// View ▸ Hide Status Bar / Show Status Bar (⌘/, Finder's). One choice for every window, remembered (settings namespace
/// `status-bar` = `{hidden}`), as Finder's is.
///
/// A hidden bar costs nothing: the shell hides the split item's accessory (the list gets the room back and the system
/// takes its scroll-edge effect away), `StatusBarView` builds no content while it is hidden, and `StatusBarModel` stops
/// following the pane — no measuring copies, no sums, no free-space reads.
@Observable
final class StatusBarVisibility {
    static let shared = StatusBarVisibility()

    private struct Saved: Codable { var hidden = false }
    private static let namespace = "status-bar"

    private(set) var isHidden: Bool

    private init() {
        isHidden = AppServices.shared.settings.get(Self.namespace, fallback: Saved()).hidden
    }

    func toggle() {
        isHidden.toggle()
        try? AppServices.shared.settings.set(Self.namespace, Saved(hidden: isHidden))
    }
}
