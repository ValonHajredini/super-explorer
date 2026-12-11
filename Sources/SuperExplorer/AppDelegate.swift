import AppKit
import SuperExplorerCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let services = AppServices.shared
    private var e2eDriver: E2EDriver?

    /// Everything a window needs exists BEFORE the first window does: AppKit restores the saved windows right after this method
    /// and before `applicationDidFinishLaunching`, and a restored window is built from the registry like any other.
    func applicationWillFinishLaunching(_ notification: Notification) {
        let env = services.environment

        if let appearance = env.appearance {
            NSApp.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
        }
        if env.isE2E {
            // never a Dock icon, never focus: the app is driven in-process (see main.swift for the restoration exception)
            if !env.restoresWindows { NSApp.setActivationPolicy(.accessory) }
            // SwiftUI builds its accessibility tree only for assistive clients; the driver is one
            LegacyAX.setValue(true as NSNumber, forAttribute: "AXEnhancedUserInterface", on: NSApp)
            LegacyAX.setValue(true as NSNumber, forAttribute: "AXManualAccessibility", on: NSApp)
        }

        FeatureLoader.loadAll(into: services.registry)
        NSApp.mainMenu = MenuBuilder.buildMainMenu(registry: services.registry, dispatcher: .shared)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let env = services.environment

        // restored windows (`restoreWindow`) already exist by now; open the default one only if there are none
        if services.windows.controllers.isEmpty { openWindow(at: env.startPath) }

        if env.isE2E, let socket = env.e2eSocketPath {
            e2eDriver = E2EDriver(socketPath: socket)
            e2eDriver?.start()
            e2eDriver?.watchParent()
        }
    }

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

    func applicationWillTerminate(_ notification: Notification) {
        e2eDriver?.stop()
    }
}

extension AppDelegate: NSWindowRestoration {
    /// After a relaunch AppKit asks for each saved window by identifier: make it again, at the folder it was showing (or the
    /// start folder when that is gone). Its frame, full-screen state and the rest are restored by AppKit.
    static func restoreWindow(
        withIdentifier identifier: NSUserInterfaceItemIdentifier, state: NSCoder,
        completionHandler: @escaping (NSWindow?, (any Error)?) -> Void
    ) {
        guard identifier == BrowserWindowController.windowIdentifier else { return completionHandler(nil, nil) }
        let services = AppServices.shared
        var start = services.environment.startPath
        if let saved = state.decodeObject(of: NSString.self, forKey: BrowserWindow.folderKey) as String? {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: saved, isDirectory: &isDirectory), isDirectory.boolValue {
                start = PathUtil.url(saved)
            }
        }
        let controller = BrowserWindowController(startPath: start, services: services)
        controller.present()
        completionHandler(controller.window, nil)
    }
}
