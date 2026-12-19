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
        // folders handed over while the app was starting (Dock drop, `open -a`) open now, as tabs of the window that is back (R1)
        OpenFromOutside.shared.sessionRestored()

        if env.isE2E, let socket = env.e2eSocketPath {
            e2eDriver = E2EDriver(socketPath: socket)
            e2eDriver?.start()
            e2eDriver?.watchParent()
        }
    }

    /// Windows come back from `session.json` (Features/Windows), not from AppKit's restoration: every window is `isRestorable = false`.
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    @objc func showSettings(_ sender: Any?) { SettingsWindowController.shared.show() }

    /// A folder dropped on the Dock icon, `open -a "Super Explorer" <path>`, Finder ▸ Open With ▸ Super Explorer: new tabs of the front
    /// window (Features/OpenFromOutside, R1). It can arrive before `applicationDidFinishLaunching`: the feature queues until the session is back.
    func application(_ application: NSApplication, open urls: [URL]) { OpenFromOutside.shared.receive(urls) }

    @discardableResult
    func openWindow(at path: URL) -> BrowserWindowController {
        let controller = BrowserWindowController(model: WindowManager.model(at: path, like: nil), services: services)
        controller.present()
        return controller
    }

    /// Like Finder, the app stays alive without a window; the Dock icon (reopen) brings one back.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // no browser window = nothing to come back to: an auxiliary window that is still open (the picture viewer, X17) does not count.
        // Windows that were put away (TM9: a program still runs in one of their terminals) come back before a new one is made
        let keeper = WindowKeeper.shared
        let open = AppServices.shared.windows.controllers.filter { !$0.isPutAway }.count
        switch WindowKeeperRules.reopenAction(hasVisibleWindows: flag, openWindows: open, putAway: keeper.putAwayGroups.count) {
        case .nothing: break
        case .bringBack: keeper.bringBackAll()
        case .newWindow: WindowManager.newWindow(from: nil)
        }
        return true
    }

    /// The Dock icon's own menu, above the system's lines: New Window, as Finder has "New Finder Window".
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        addPutAwayLines(to: menu)  // TM9: windows that were put away, above New Window
        let item = NSMenuItem(title: String(localized: "New Window"), action: #selector(newWindowFromDock), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return menu
    }

    @objc private func newWindowFromDock() {
        NSApp.activate()
        CommandDispatcher.shared.run(commandID: "window.new")
    }

    /// Quitting: write the session while every window is still there (windows closing at exit are not the user's doing).
    ///
    /// ⌘Q while files are being copied: every transfer is cancelled like its Cancel button would (the item in progress is removed again,
    /// nothing half-written stays behind) and the quit waits for that — at most 5 s, then it goes ahead.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // a terminal that is running something asks first (TM2); "Close" quits again
        guard TerminalCloseGuard.shared.shouldTerminate() else { return .terminateCancel }
        SessionRecorder.shared.saveForTermination()
        guard TransferCenter.shared.hasTransfers else { return .terminateNow }
        Task {
            await TransferCenter.shared.cancelAllAndWait(timeout: .seconds(5))
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        e2eDriver?.stop()
    }
}
