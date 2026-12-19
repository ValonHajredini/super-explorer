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
    /// What every file operation records into (see `FileJournal`).
    let journal = FileJournal()
    /// The file operations (paste, duplicate, rename, trash…): `Trasher.folder(SE_TRASH_DIR)` under e2e, the real Trash otherwise.
    let fileOperations: FileOperations
    let registry = AppRegistry.shared
    /// Super Drop (NB6): the transfers this computer holds for a computer that went away (rule book §13.4), kept across launches by the staging ledger.
    let superDropBook: SuperDropReceiveBook

    private init() {
        let env = AppEnvironment(env: ProcessInfo.processInfo.environment)
        environment = env
        settings = SettingsStore(userData: env.userData)
        directories = DirectoryStore(watchStartDelayMilliseconds: env.watchStartDelayMilliseconds)
        opener = OpenService(recordOnly: env.isE2E)
        // copies in progress are written down, so what a run that died left in the user's folders goes at the next launch
        let ledger = StagingLedger(file: env.userData.appendingPathComponent("staging.json"))
        fileOperations = FileOperations(
            trasher: env.trashDirectory.map(Trasher.folder) ?? .system,
            protectedFolders: [env.home, FileManager.default.homeDirectoryForCurrentUser.fileNormalized], ledger: ledger)
        let book = SuperDropReceiveBook(finishedFile: env.userData.appendingPathComponent("superdrop/finished.json"))
        superDropBook = book
        let rules = SuperDropNameRules(system: env.superDropReceiverRules ?? .mac)
        // a working folder with a valid record of a paused Super Drop transfer stays (NB6); everything else a run left behind goes as before
        Task.detached(priority: .utility) {
            let result = book.recover(ledger: ledger, rules: rules)
            await MainActor.run { SuperDropExchanges.shared.restore(held: result.recovered) }
        }
        let store = settings
        Task.detached(priority: .utility) { store.closeToOthers() }  // H5
    }
}

/// The open windows and which one commands, menus and the test driver mean by "the window".
final class WindowRegistry {
    private(set) var controllers: [BrowserWindowController] = []
    private var lastFocused: BrowserWindowController?

    /// The key window's controller; else the main window's; else the last one that was focused (an e2e app is never
    /// the active app, so it has no key window) — as the tab that shows in its window; else the first.
    var focused: BrowserWindowController? {
        if let key = NSApp.keyWindow?.windowController as? BrowserWindowController { return key }
        if let main = NSApp.mainWindow?.windowController as? BrowserWindowController { return main }
        // a put-away window (TM9) is not on screen: it is never "the window" a command means
        if let last = lastFocused, !last.isPutAway { return selectedTab(of: last) }
        return controllers.first { !$0.isPutAway }
    }

    // MARK: native window tabs
    // A window tab is a window controller (one `NSWindow`, one `BrowserModel`). Several of them form one visible window:
    // an `NSWindowTabGroup`. `controllers` lists every tab; these helpers see the visible windows.

    /// The tab that is showing in the window `controller` belongs to (the controller itself when it is not in a group).
    func selectedTab(of controller: BrowserWindowController) -> BrowserWindowController {
        if let record = controller.putAwayRecord { return record.selected }  // TM9: a put-away window has no tab group
        let shown = controller.window?.tabGroup?.selectedWindow?.windowController as? BrowserWindowController
        return shown.flatMap { controllers.contains($0) ? $0 : nil } ?? controller
    }

    /// The tabs of the window `controller` belongs to, in tab-bar order (just itself when it has no tab group).
    func tabs(of controller: BrowserWindowController) -> [BrowserWindowController] {
        if let record = controller.putAwayRecord { return record.tabs.filter { controllers.contains($0) } }  // TM9
        guard let group = controller.window?.tabGroup else { return [controller] }
        let tabs = group.windows.compactMap { $0.windowController as? BrowserWindowController }.filter { controllers.contains($0) }
        return tabs.isEmpty ? [controller] : tabs
    }

    /// The visible windows: one entry per tab group, its tabs in tab-bar order. Windows are ordered by when their oldest
    /// tab was created, so the order does not jump around when the user clicks between windows. A window that is put away (TM9) is
    /// not visible and not listed; `allTabGroups` has it too (the session file, the Dock menu).
    var tabGroups: [[BrowserWindowController]] { allTabGroups.filter { $0.first?.isPutAway != true } }

    /// Every open window, put-away ones included.
    var allTabGroups: [[BrowserWindowController]] {
        var seen = Set<ObjectIdentifier>()
        var groups: [[BrowserWindowController]] = []
        for controller in controllers {
            if let record = controller.putAwayRecord {
                guard seen.insert(ObjectIdentifier(record)).inserted else { continue }
            } else if let group = controller.window?.tabGroup {
                guard seen.insert(ObjectIdentifier(group)).inserted else { continue }
            }
            groups.append(tabs(of: controller))
        }
        return groups
    }

    func add(_ controller: BrowserWindowController) {
        controllers.append(controller)
        lastFocused = controller
    }

    func remove(_ controller: BrowserWindowController) {
        controllers.removeAll { $0 === controller }
        focusStamps[ObjectIdentifier(controller)] = nil
        if lastFocused === controller { lastFocused = controllers.last }
    }

    func markFocused(_ controller: BrowserWindowController) {
        lastFocused = controller
        focusCounter += 1
        focusStamps[ObjectIdentifier(controller)] = focusCounter
    }

    /// How recently a window group was in front: the highest stamp of its tabs (0 = never). The session saves windows in this
    /// order, so the window the user was in is the last one — and, unlike the screen's z-order (which AppKit keeps per display), it
    /// means the same thing on every Mac and in every test.
    func recency(of group: [BrowserWindowController]) -> Int {
        group.map { focusStamps[ObjectIdentifier($0)] ?? 0 }.max() ?? 0
    }

    private var focusCounter = 0
    private var focusStamps: [ObjectIdentifier: Int] = [:]
}
