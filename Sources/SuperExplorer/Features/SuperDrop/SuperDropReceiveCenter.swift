import AppKit
import Observation
import SuperExplorerCore

/// NB9 (rule book §16.6): where received files go. One choice for the app (Settings ▸ Super Drop ▸ "Save received files to"); every place NB2–NB8 used Downloads asks
/// `folder()` now: the free-space check, the volume's file-size limit, the staging holder, the land, the quarantine, NB6's holders and the journal. **The app writes
/// the choice** (`superdrop-receive`); the login helper reads it. A folder that is gone, not a folder or not writable: Downloads, and the person is told (once).
@MainActor
@Observable
final class SuperDropReceiveCenter {
    static let shared = SuperDropReceiveCenter()

    @ObservationIgnored let store: SuperDropReceiveStore
    /// The choice as saved (a path and a bookmark), and what it comes to now.
    private(set) var choice: SuperDropReceiveChoice
    private(set) var resolution: SuperDropReceiveResolution
    /// How many times a transfer found the chosen folder unusable and went to Downloads (test state).
    private(set) var fallbacks = 0
    /// How many times the folder was asked for (test state).
    private(set) var asks = 0

    private init() {
        store = SuperDropReceiveStore(settings: AppServices.shared.settings)
        let environment = AppServices.shared.environment
        let saved = store.choice()
        choice = saved
        resolution = SuperDropReceiveFolder.resolve(saved, downloads: SuperDropReceiving.downloadsFolder(environment: environment))
    }

    private var downloads: URL { SuperDropReceiving.downloadsFolder(environment: AppServices.shared.environment) }

    /// The folder a transfer going to start now is written to. Looks at the disk again, so a folder that vanished a second ago is already Downloads.
    func folder() -> URL {
        asks += 1
        let before = resolution
        refresh()
        if resolution.unusable != nil { fallbacks += 1 }
        _ = before
        return resolution.folder
    }

    /// Read the choice (the helper or a test may have changed the file) and the disk again.
    func refresh() {
        choice = store.choice()
        let now = SuperDropReceiveFolder.resolve(choice, downloads: downloads)
        if now != resolution { resolution = now }
    }

    /// "Save received files to" ▸ a folder.
    func choose(_ folder: URL) {
        let made = SuperDropReceiveFolder.choice(for: folder)
        store.save(made)
        refresh()
    }

    /// "Save received files to" ▸ Other…: the system's folder panel as a sheet of the Settings window (under e2e the file `<SE_USER_DATA>/e2e-superdrop-receive-pick.json`,
    /// `{"path": "/folder"}`, read once and deleted; none = Cancel). Cancel changes nothing.
    func chooseFolder(in window: NSWindow?) {
        let environment = AppServices.shared.environment
        asksForFolder += 1
        if environment.isE2E {
            let file = environment.userData.appendingPathComponent("e2e-superdrop-receive-pick.json")
            let picked = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0)["path"] }
            try? FileManager.default.removeItem(at: file)
            if let picked { choose(URL(fileURLWithPath: picked, isDirectory: true)) }
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = resolution.folder
        panel.message = String(localized: "Choose the folder received files are saved in.")
        panel.prompt = String(localized: "Choose")
        let done: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            if response == .OK, let url = panel.url { self?.choose(url) }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: done) } else { done(panel.runModal()) }
    }

    /// How often the folder panel was asked for (test state).
    private(set) var asksForFolder = 0

    /// "Save received files to" ▸ Downloads.
    func useDownloads() {
        store.save(SuperDropReceiveChoice())
        refresh()
    }

    /// The line in Settings and on the map: the chosen folder cannot be used and the person was not told yet.
    var notice: (path: String, problem: SuperDropReceiveProblem)? { SuperDropReceiveFolder.notice(for: resolution, choice: choice) }

    var noticeText: String? {
        notice.map { $0.problem.sentence(folderName: URL(fileURLWithPath: $0.path).lastPathComponent) }
    }

    /// The person saw the line and closed it: told once.
    func dismissNotice() {
        store.save(SuperDropReceiveFolder.noting(choice, resolution: resolution))
        refresh()
    }

    /// The name shown for the chosen folder, or "Downloads".
    var title: String { resolution.isChosen ? resolution.folder.lastPathComponent : String(localized: "Downloads") }

    var testState: [String: Any] {
        [
            "path": choice.path ?? NSNull(), "folder": resolution.folder.path, "isChosen": resolution.isChosen,
            "unusable": resolution.unusable.map { ["path": $0.path, "problem": $0.problem.rawValue] } ?? NSNull(),
            "notice": noticeText ?? NSNull(), "toldAbout": choice.toldAbout ?? NSNull(), "fallbacks": fallbacks, "asks": asks, "panelAsks": asksForFolder,
        ]
    }
}
