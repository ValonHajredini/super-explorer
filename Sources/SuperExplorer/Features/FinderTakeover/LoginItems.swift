import AppKit
import Observation

/// What the "Open Super Explorer at login" checkbox shows: the system's own status, read again whenever the app comes forward (the user
/// may have changed it in System Settings ▸ General ▸ Login Items) and after every change we make.
@MainActor
@Observable
final class LoginItems {
    static let shared = LoginItems()

    @ObservationIgnored var service: any LoginItemService = SystemLoginItem()
    private(set) var status: LoginItemStatus
    /// The system refused: its words, shown under the checkbox.
    private(set) var failure: String?

    private init() {
        status = service.status
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { LoginItems.shared.refresh() }
        }
    }

    /// Swap the service (e2e: a fake that never registers anything on the developer's Mac).
    func use(_ service: any LoginItemService) {
        self.service = service
        refresh()
    }

    func refresh() { status = service.status }

    /// The checkbox is on while the app is registered (`needsApproval` is shown as on, with the line that says what is missing).
    var isOn: Bool { status == .on || status == .needsApproval }

    func set(_ on: Bool) {
        failure = nil
        do { try service.set(on) } catch { failure = error.localizedDescription }
        refresh()
    }

    func openSystemSettings() { service.openSystemSettings() }
}
