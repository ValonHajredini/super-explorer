import AppKit
import SuperExplorerCore

/// The app-wide services, created once. Reach them as `AppServices.shared` (they are not contribution points).
final class AppServices {
    static let shared = AppServices()

    let environment: AppEnvironment
    let settings: SettingsStore
    let directories: DirectoryStore
    let icons = IconProvider()
    let opener: OpenService
    let windows = WindowRegistry()
    let registry = AppRegistry.shared

    private init() {
        let env = AppEnvironment(env: ProcessInfo.processInfo.environment)
        environment = env
        settings = SettingsStore(userData: env.userData)
        directories = DirectoryStore(watchStartDelayMilliseconds: env.watchStartDelayMilliseconds)
        opener = OpenService(recordOnly: env.isE2E)
    }
}

/// The open windows and which one commands, menus and the test driver mean by "the window".
final class WindowRegistry {
    private(set) var controllers: [BrowserWindowController] = []
    private var lastFocused: BrowserWindowController?

    /// The key window's controller; else the main window's; else the last one that was focused (an e2e app is never
    /// the active app, so it has no key window); else the first.
    var focused: BrowserWindowController? {
        if let key = NSApp.keyWindow?.windowController as? BrowserWindowController { return key }
        if let main = NSApp.mainWindow?.windowController as? BrowserWindowController { return main }
        return lastFocused ?? controllers.first
    }

    func add(_ controller: BrowserWindowController) {
        controllers.append(controller)
        lastFocused = controller
    }

    func remove(_ controller: BrowserWindowController) {
        controllers.removeAll { $0 === controller }
        if lastFocused === controller { lastFocused = controllers.last }
    }

    func markFocused(_ controller: BrowserWindowController) { lastFocused = controller }
}
