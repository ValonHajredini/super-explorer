import AppKit
import SuperExplorerCore

/// TM9 (see `WindowKeeper`): the feature registers the test state and the e2e-only Dock seams; the real hooks are one-liners in
/// `TerminalCloseGuard`, `BrowserWindowController`, `WindowManager.show` and `AppDelegate` (Dock click and Dock menu).
///
/// Test seams (only with `SE_E2E=1`; a Dock click cannot be made by a test):
/// - the command `windows.e2e-dock-reopen` calls `applicationShouldHandleReopen(_:hasVisibleWindows:)` exactly as AppKit does (the flag
///   is true while a browser window is on screen);
/// - the command `windows.e2e-dock-pick-N` (N = 1…3) chooses the Nth line of the Dock menu — the real `NSMenuItem` the delegate made.
final class WindowKeeperFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.testState.add(TestStateContribution(id: "windowkeeper") { WindowKeeper.shared.testState })

        guard AppServices.shared.environment.isE2E else { return }
        let reopen: @MainActor () -> Void = {
            let visible = AppServices.shared.windows.controllers.contains { !$0.isPutAway && $0.window?.isVisible == true }
            _ = NSApp.delegate?.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: visible)
        }
        app.commands.add(
            Command(id: "windows.e2e-dock-reopen", order: 905, title: "E2E Dock Reopen", runWithoutWindow: reopen, run: { _ in reopen() }))
        for number in 1...3 {
            let pick: @MainActor () -> Void = {
                guard let menu = NSApp.delegate?.applicationDockMenu?(NSApp), menu.items.indices.contains(number - 1) else { return }
                let item = menu.items[number - 1]
                if let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
            }
            app.commands.add(
                Command(
                    id: "windows.e2e-dock-pick-\(number)", order: 906 + number, title: "E2E Dock Menu Line \(number)", runWithoutWindow: pick,
                    run: { _ in pick() }))
        }
    }
}

extension AppDelegate {
    /// A line of the Dock menu that brings a put-away window back.
    @objc func bringBackPutAwayWindow(_ sender: NSMenuItem) {
        guard let controller = sender.representedObject as? BrowserWindowController else { return }
        NSApp.activate()
        WindowManager.show(controller)
    }

    /// The put-away windows' lines, then a divider — above "New Window".
    func addPutAwayLines(to menu: NSMenu) {
        let entries = WindowKeeper.shared.dockEntries
        guard !entries.isEmpty else { return }
        for controller in entries {
            let item = NSMenuItem(title: WindowKeeper.dockTitle(of: controller), action: #selector(bringBackPutAwayWindow(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = controller
            menu.addItem(item)
        }
        menu.addItem(.separator())
    }
}
