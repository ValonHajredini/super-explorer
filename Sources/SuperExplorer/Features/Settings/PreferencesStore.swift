import AppKit
import Observation
import SuperExplorerCore

/// The one copy of the user's settings (`AppPreferences`, K2), shared by every window: read once, saved on every change, and applied at
/// once to what is already open.
@Observable
final class PreferencesStore {
    static let shared = PreferencesStore()

    private(set) var preferences: AppPreferences
    /// The folder chosen for new windows was not there at the last look: they open in the current folder meanwhile.
    private(set) var folderMissing = false
    /// How many times the folder picker was asked for (the test driver).
    @ObservationIgnored private(set) var folderAsks = 0

    private init() {
        preferences = AppServices.shared.settings.get(AppPreferences.namespace, fallback: AppPreferences())
    }

    func update(_ change: (inout AppPreferences) -> Void) {
        var next = preferences
        change(&next)
        guard next != preferences else { return }
        preferences = next
        try? AppServices.shared.settings.set(AppPreferences.namespace, next)
    }

    /// "Show hidden files": every pane that is open follows at once, and new windows start with it. ⇧⌘. still works pane by pane.
    func setShowHidden(_ on: Bool) {
        update { $0.showHidden = on }
        for controller in AppServices.shared.windows.controllers {
            let model = controller.context.model
            for pane in model.state.tabs.flatMap(\.panes) where pane.showHidden != on { model.setShowHidden(pane.id, on) }
        }
    }

    /// The view a new window or tab starts in (`AppPreferences.viewMode`, over the views this app has).
    func viewMode(inheriting inherited: String?) -> String {
        preferences.viewMode(inheriting: inherited, available: Self.views.map(\.id))
    }

    /// The views "Default view" offers, in the order of the toolbar's switch.
    static var views: [ViewContribution] { AppRegistry.shared.views.items.filter { !$0.isHidden && !$0.isPlaceholder } }

    /// Look (off the main thread) whether the chosen folder is still there. Answers `true` when there is no chosen folder to miss.
    @discardableResult
    func verifyFolder() async -> Bool {
        guard let folder = preferences.chosenFolder else {
            folderMissing = false
            return true
        }
        let exists = await SessionFolders.exists(folder)
        // another folder was chosen while the disk was asked: this answer is nobody's
        if preferences.chosenFolder == folder { folderMissing = !exists }
        return exists
    }

    /// The system's folder panel, as a sheet of the Settings window. Cancel changes nothing.
    func chooseFolder(in window: NSWindow?) {
        folderAsks += 1
        let start = preferences.folder.map(PathUtil.url) ?? AppServices.shared.environment.home
        PreferencesFolderPicker.choose(startingIn: start, window: window) { [weak self] url in
            guard let self, let url else { return }
            update { $0.choose(folder: url) }
            folderMissing = false
        }
    }
}

extension SessionFolders {
    @concurrent
    static func exists(_ url: URL) async -> Bool { isFolder(url) }
}

/// Test seam (`SE_E2E=1` only): a sheet cannot be clicked by the driver, so the panel is replaced by the file
/// `<SE_USER_DATA>/e2e-settings-pick.json` — `{"path": "/folder"}` is "the user chose that folder", read once and deleted; no file is
/// "the user cancelled" (the same way the Drop Stack's picker works).
enum PreferencesFolderPicker {
    static func choose(startingIn folder: URL, window: NSWindow?, completion: @escaping (URL?) -> Void) {
        let environment = AppServices.shared.environment
        if environment.isE2E {
            let file = environment.userData.appendingPathComponent("e2e-settings-pick.json")
            let picked = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0)["path"] }
            try? FileManager.default.removeItem(at: file)
            completion(picked.map { URL(fileURLWithPath: $0) })
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.message = String(localized: "Choose the folder new windows and tabs open in.")
        panel.prompt = String(localized: "Choose")
        if let window {
            panel.beginSheetModal(for: window) { completion($0 == .OK ? panel.url : nil) }
        } else {
            completion(panel.runModal() == .OK ? panel.url : nil)
        }
    }
}
