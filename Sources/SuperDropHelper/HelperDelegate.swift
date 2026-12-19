import AppKit
import SuperExplorerCore

/// NB3b — "Super Drop", the small program that stays in the menu bar and keeps this computer reachable while Super Explorer is closed.
/// It is a login item inside the app (`Contents/Library/LoginItems/Super Drop.app`), registered only after the person said yes.
final class HelperDelegate: NSObject, NSApplicationDelegate {
    private var controller: HelperController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let environment = AppEnvironment(env: ProcessInfo.processInfo.environment)
        let controller = HelperController(environment: environment)
        self.controller = controller
        controller.start()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        controller?.willTerminate()
        return .terminateNow
    }

    /// The helper has no window and no Dock icon: nothing to reopen.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { false }
}
