import AppKit
import SuperExplorerCore

/// Opens System Settings ▸ Privacy & Security on the pane that lets Super Explorer into a folder (R1). The URLs are `PrivacyPane.url`
/// — fixed in Core, never built from a folder path or a file name. Under `SE_E2E=1` nothing is opened (System Settings would take
/// the focus of the developer's Mac): the request is recorded and the test reads it from the driver's state.
enum PrivacySettings {
    /// What was asked for under e2e, in order (the panes' URLs).
    private(set) static var recorded: [String] = []

    static func open(_ pane: PrivacyPane) {
        if AppServices.shared.environment.isE2E {
            recorded.append(pane.url.absoluteString)
            return
        }
        NSWorkspace.shared.open(pane.url)
    }
}
