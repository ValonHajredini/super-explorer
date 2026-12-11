import AppKit
import SwiftUI

/// The Settings window (App menu ▸ Settings…, ⌘,). Its tabs are the `settingsPanes` contributions; until a feature adds one it
/// shows a placeholder. One window per app, reused.
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    private init() {
        let hosting = NSHostingController(rootView: SettingsView(panes: AppRegistry.shared.settingsPanes.items))
        let window = NSWindow(contentViewController: hosting)
        window.title = String(localized: "Settings")
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.setAccessibilityIdentifier("settings-window")
        window.center()
        super.init(window: window)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func show() {
        // contributions may have been added since the window was made
        (window?.contentViewController as? NSHostingController<SettingsView>)?.rootView = SettingsView(panes: AppRegistry.shared.settingsPanes.items)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    let panes: [SettingsPaneContribution]

    var body: some View {
        Group {
            if panes.isEmpty {
                Text("There is nothing to set up yet.")
                    .foregroundStyle(.secondary)
                    .frame(width: 420, height: 140)
                    .accessibilityIdentifier("settings.empty")
            } else {
                TabView {
                    ForEach(panes) { pane in
                        pane.view()
                            .tabItem { Label(pane.title, systemImage: pane.symbol) }
                            .accessibilityIdentifier("settings.pane.\(pane.id)")
                    }
                }
                .frame(width: 520, height: 320)
            }
        }
    }
}

extension SettingsPaneContribution: Identifiable {}
