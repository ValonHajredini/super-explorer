import Observation
import SuperExplorerCore

/// "Follow folder" (TM2): one switch for the app, on until the user turns it off (`<userData>/settings/terminal.json`).
@Observable
final class TerminalSettings {
    static let shared = TerminalSettings()

    private(set) var follow: Bool

    private init() {
        follow = AppServices.shared.settings.get(TerminalPreferences.namespace, fallback: TerminalPreferences()).follow
    }

    func setFollow(_ on: Bool) {
        guard on != follow else { return }
        follow = on
        try? AppServices.shared.settings.set(TerminalPreferences.namespace, TerminalPreferences(follow: on))
    }
}
