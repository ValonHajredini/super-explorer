import Foundation
import Observation
import SuperExplorerCore

/// The icon size the status bar's slider sets: one value for every icon view of the app, remembered between launches
/// (settings namespace `icon-view`). `@Observable`, so the slider, the grid and the test state all follow it.
@Observable
final class IconViewPreferences {
    static let shared = IconViewPreferences()

    private(set) var iconSize: CGFloat

    @ObservationIgnored private var pendingSave: Task<Void, Never>?

    private init() {
        let stored = AppServices.shared.settings.get(IconViewSettings.namespace, fallback: IconViewSettings())
        iconSize = IconGridMetrics.clamp(CGFloat(stored.iconSize))
    }

    var metrics: IconGridMetrics { IconGridMetrics(iconSize: iconSize) }

    /// Set the size (clamped to the slider's range) and remember it shortly after the last change — a slider drag calls this
    /// at the display rate, and one file write per tick would be a waste.
    func setIconSize(_ value: CGFloat) {
        let clamped = IconGridMetrics.clamp(value)
        guard clamped != iconSize else { return }
        iconSize = clamped
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        try? AppServices.shared.settings.set(IconViewSettings.namespace, IconViewSettings(iconSize: Double(iconSize)))
    }
}
