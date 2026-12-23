import AppKit
import SuperExplorerCore
import SwiftUI

/// **Settings (K2; Hap's E14.3).** App menu ▸ Settings… (⌘,): General (where new windows and tabs open, the default view, hidden files)
/// and Sidebar (which sections show). Kept in settings namespace `preferences`, applied at once.
final class SettingsFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.settingsPanes.add(
            SettingsPaneContribution(
                id: "general", order: 10, title: String(localized: "General"), symbol: "gearshape",
                view: { AnyView(GeneralSettingsView()) },
                willShow: {
                    Task { await PreferencesStore.shared.verifyFolder() }
                    FileViewerStore.shared.refresh()  // X7: the Mac's "Show in Finder" may have changed while the window was closed
                }))
        app.settingsPanes.add(
            SettingsPaneContribution(
                id: "sidebar", order: 30, title: String(localized: "Sidebar"), symbol: "sidebar.left",
                view: { AnyView(SidebarSettingsView()) }))

        // a chosen folder the app renames or moves stays the chosen folder
        FollowMoves.shared.register("settings") { moves in PreferencesStore.shared.update { $0.follow(moves) } }

        // …and one that went away or came back while we were not looking is noticed when the app comes forward
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { _ = Task { await PreferencesStore.shared.verifyFolder() } }
        }

        app.testState.add(TestStateContribution(id: "settings") { snapshot() })
    }

    private static func snapshot() -> [String: Any] {
        let store = PreferencesStore.shared
        let preferences = store.preferences
        let controller = SettingsWindowController.shared
        let window = controller.window
        return [
            "newWindows": preferences.newWindows.rawValue, "newTabs": preferences.newTabs.rawValue, "folder": preferences.folder ?? "",
            "defaultView": preferences.defaultView ?? "", "showHidden": preferences.showHidden,
            "hiddenSections": preferences.hiddenSections.sorted(), "folderMissing": store.folderMissing,
            "folderAsks": store.folderAsks, "isOpen": window?.isVisible == true,
            "windowNumber": window?.isVisible == true ? window?.windowNumber ?? 0 : 0, "pane": controller.selectedPaneID ?? "",
        ]
    }
}
