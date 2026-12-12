import Observation
import SuperExplorerCore

/// View ▸ Hide Drop Stack / Show Drop Stack (DS2): one choice for every window, remembered (settings namespace `dropstack-card` =
/// `{hidden}`); shown by default. Off means no card and no "Add to Drop Stack" anywhere — nothing can be collected into a list the
/// user cannot see. What is already collected stays saved and is there again when the Drop Stack is turned on.
@MainActor
@Observable
final class DropStackVisibility {
    static let shared = DropStackVisibility()

    private struct Saved: Codable { var hidden = false }
    private static let namespace = "dropstack-card"

    private(set) var isHidden: Bool

    private init() {
        isHidden = AppServices.shared.settings.get(Self.namespace, fallback: Saved()).hidden
    }

    func toggle() {
        isHidden.toggle()
        try? AppServices.shared.settings.set(Self.namespace, Saved(hidden: isHidden))
    }
}
