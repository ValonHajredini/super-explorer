import AppKit
import SuperExplorerCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let services = AppServices.shared
    private var e2eDriver: E2EDriver?

    /// Everything a window needs exists BEFORE the first window does: features are registered and the menu bar is built here, so
    /// a window made in `applicationDidFinishLaunching` (a restored one included) is built from the registry like any other.
    func applicationWillFinishLaunching(_ notification: Notification) {
        let env = services.environment

        if let appearance = env.appearance {
            NSApp.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
        }
        if env.isE2E {
            // never a Dock icon, never focus: the app is driven in-process
            NSApp.setActivationPolicy(.accessory)
            // SwiftUI builds its accessibility tree only for assistive clients; the driver is one
            LegacyAX.setValue(true as NSNumber, forAttribute: "AXEnhancedUserInterface", on: NSApp)
            LegacyAX.setValue(true as NSNumber, forAttribute: "AXManualAccessibility", on: NSApp)
        }

        FeatureLoader.loadAll(into: services.registry)
        NSApp.mainMenu = MenuBuilder.buildMainMenu(registry: services.registry, dispatcher: .shared)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let env = services.environment

        // every window and tab of the last run comes back (Features/Windows); a first run — or a session that cannot be read —
        // opens one window on the start folder
        if let session = SessionRecorder.shared.load(), WindowManager.restore(session) {
            // restored
        } else {
            openWindow(at: env.startPath)
        }

        if env.isE2E, let socket = env.e2eSocketPath {
            e2eDriver = E2EDriver(socketPath: socket)
            e2eDriver?.start()
            e2eDriver?.watchParent()
        }
    }

    /// Windows come back from `session.json` (Features/Windows), not from AppKit's restoration: every window is `isRestorable = false`.
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    @objc func showSettings(_ sender: Any?) { SettingsWindowController.shared.show() }

    @discardableResult
    func openWindow(at path: URL) -> BrowserWindowController {
        let controller = BrowserWindowController(startPath: path, services: services)
        controller.present()
        return controller
    }

    /// Like Finder, the app stays alive without a window; the Dock icon (reopen) brings one back.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { openWindow(at: services.environment.startPath) }
        return true
    }

    /// Quitting: write the session while every window is still there (windows closing at exit are not the user's doing).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        SessionRecorder.shared.saveForTermination()
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        e2eDriver?.stop()
    }
}
