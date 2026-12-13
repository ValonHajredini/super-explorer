import Foundation
import Observation

/// View ▸ Show Path Bar: one setting for the whole app (like Finder's), kept in settings namespace `address-bar` (not the old
/// `pathbar`, which was about the bar at the bottom of the window: hiding that one does not hide the address bar). Shown by default —
/// Hap always showed the path. Every window's bar and the menu's checkmark read it, so toggling it in one window updates all.
@Observable
final class PathBarSettings {
    static let shared = PathBarSettings()

    private struct Stored: Codable { var visible: Bool }
    private static let namespace = "address-bar"

    private(set) var isVisible: Bool

    private init() {
        isVisible = AppServices.shared.settings.get(Self.namespace, as: Stored.self)?.visible ?? true
    }

    func toggle() { setVisible(!isVisible) }

    func setVisible(_ visible: Bool) {
        guard visible != isVisible else { return }
        isVisible = visible
        try? AppServices.shared.settings.set(Self.namespace, Stored(visible: visible))
    }
}
