import AppKit
import SuperExplorerCore

/// ⌘N, ⌘T, the tab bar's "+" and a Dock click with no window: a window or tab that names no folder opens where the settings say (K2).
/// Opening a folder by name ("Open in New Tab", ⌘-double-click, a folder dropped on the Dock) does not come through here.
extension WindowManager {
    static func newTab(from context: WindowContext) {
        atNewWindowFolder(from: context) { openTab(at: $0, from: open(context.controller)) }
    }

    /// `context` = the window it is opened from; `nil` = none.
    static func newWindow(from context: WindowContext?) {
        atNewWindowFolder(from: context) { openWindow(at: $0, from: open(context?.controller)) }
    }

    /// `controller` while its window is still one of ours (the chosen folder is looked at before the tab opens, and a window can close
    /// meanwhile).
    private static func open(_ controller: BrowserWindowController?) -> BrowserWindowController? {
        AppServices.shared.windows.controllers.first { $0 === controller }
    }

    private static func atNewWindowFolder(from context: WindowContext?, _ show: @escaping (URL) -> BrowserWindowController) {
        let store = PreferencesStore.shared
        let environment = AppServices.shared.environment
        let preferences = store.preferences
        let current = context?.model.activePane.path ?? environment.startPath

        guard let folder = preferences.chosenFolder else {
            _ = show(preferences.newWindowFolder(current: current, home: environment.home, folderMissing: false))
            return
        }
        // a chosen folder is looked at first, off the main thread (it may be on a disk that is slow to answer)
        Task {
            let exists = await store.verifyFolder()
            let controller = show(preferences.newWindowFolder(current: current, home: environment.home, folderMissing: !exists))
            if !exists {
                let name = folder.lastPathComponent
                VanishedHostController.show(String(localized: "“\(name)” is gone. Opened the current folder instead."), in: controller.context)
            }
        }
    }
}
