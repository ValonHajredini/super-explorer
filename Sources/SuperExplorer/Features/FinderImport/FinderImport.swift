import AppKit
import Observation
import SuperExplorerCore

/// **Import Favorites from Finder** (FI1): asks once whether the folders of Finder's sidebar should come into this one. Somebody who updates is
/// asked at the first launch of the new version; somebody new right after Welcome. File ▸ Import Favorites from Finder… asks again.
@MainActor
@Observable
final class FinderImport {
    static let shared = FinderImport()
    /// Posted (main thread) when the dialog has closed: Getting Started waits for it after a first run.
    static let didClose = Notification.Name("SuperExplorer.FinderImport.didClose")

    struct Row: Identifiable, Equatable {
        let folder: PinnedFolder
        var isTicked: Bool
        var id: String { folder.key }
    }

    /// The folders in the dialog.
    private(set) var rows: [Row] = []
    var tickedCount: Int { rows.count(where: \.isTicked) }

    @ObservationIgnored private(set) var record: FinderImportRecord?
    /// What Finder's list held at launch (`nil` = not read, or it cannot be).
    @ObservationIgnored private var found: [FinderFavorite]?
    @ObservationIgnored private var isRead = false
    @ObservationIgnored private var windowsAreUp = false
    @ObservationIgnored private var welcomeComesFirst = false
    @ObservationIgnored private let reader: any FinderFavoritesReading
    @ObservationIgnored private var home: URL { AppServices.shared.environment.home }

    private init() {
        let services = AppServices.shared
        reader = services.environment.isE2E ? FakeFinderFavorites(userData: services.environment.userData) : SystemFinderFavorites()
        record = services.settings.get(FinderImportRecord.namespace)
    }

    private func offer(_ found: [FinderFavorite]) -> [PinnedFolder] {
        FinderFavorites.offer(found, pinned: FavoritesStore.shared.pinned)
    }

    // MARK: asking by itself, once

    /// At launch, before the first window. Reads Finder's list only while the question is still open.
    func start(welcomeComesFirst: Bool) {
        guard record == nil else { return }
        self.welcomeComesFirst = welcomeComesFirst
        Task {
            found = await reader.favorites()
            isRead = true
            step()
        }
    }

    /// The saved windows are back and have found their order: a dialog that came earlier would end up behind them.
    func windowsCameUp() {
        windowsAreUp = true
        step()
    }

    /// The dialog follows Welcome, which is closing: what waits for Welcome to be over (folder walks, Getting Started) waits for this too.
    var followsWelcome: Bool {
        if FinderImportWindowController.shared.isOpen { return true }
        guard record == nil, let found else { return false }
        return !offer(found).isEmpty
    }

    func welcomeClosed() {
        guard welcomeComesFirst else { return }
        welcomeComesFirst = false
        step()
    }

    private func step() {
        switch FinderImportDecision.decide(
            record: record, isRead: isRead, offered: found.map { offer($0).count }, windowsAreUp: windowsAreUp, welcomeComesFirst: welcomeComesFirst)
        {
        case .ask: show(offer(found ?? []))
        case .recordNothingNew:
            write(.nothingNew)
            NotificationCenter.default.post(name: Self.didClose, object: self)  // nobody has to wait for a dialog that will not come
        case .wait, .nothing: break
        }
    }

    // MARK: File ▸ Import Favorites from Finder…

    func askNow(over window: NSWindow?) {
        if FinderImportWindowController.shared.isOpen {
            FinderImportWindowController.shared.show(rows: rows.count)
            return
        }
        Task {
            let found = await reader.favorites()
            let folders = offer(found ?? [])
            if !folders.isEmpty {
                show(folders)
            } else if found == nil {
                PlainAlert.present(
                    on: window, title: String(localized: "Finder’s favorites can’t be read."),
                    detail: String(localized: "You can still drag folders into the sidebar, or choose File ▸ Add to Sidebar."),
                    buttons: [String(localized: "OK")]) { _ in }
            } else {
                PlainAlert.present(
                    on: window, title: String(localized: "Your Finder favorites are already in the sidebar."),
                    detail: String(localized: "There is nothing to import."), buttons: [String(localized: "OK")], style: .informational) { _ in }
            }
        }
    }

    // MARK: the dialog

    private func show(_ folders: [PinnedFolder]) {
        rows = folders.map { Row(folder: $0, isTicked: FinderFavorites.startsTicked($0, home: home)) }
        if record == nil { write(.shown) }  // on screen counts as asked, as for Welcome: it never comes twice by itself
        FinderImportWindowController.shared.show(rows: rows.count)
    }

    func setTicked(_ on: Bool, _ id: Row.ID) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].isTicked = on
    }

    /// "~/Documents/Work".
    func place(of row: Row) -> String { PaletteModel.displayPath(row.folder.path, home: home.path) }
    func symbol(of row: Row) -> String { SidebarSymbols.folder(row.folder.path, home: home) }

    func importTicked() {
        guard tickedCount > 0 else { return }
        FavoritesStore.shared.importFolders(rows.filter(\.isTicked).map(\.folder))
        write(.imported)
        FinderImportWindowController.shared.close()
    }

    /// Not Now, Esc, ⌘W and the red button.
    func windowClosed() {
        if record?.answer == .shown { write(.declined) }
        NotificationCenter.default.post(name: Self.didClose, object: self)
    }

    private func write(_ answer: FinderImportRecord.Answer) {
        let next = FinderImportRecord(answer: answer)
        record = next
        try? AppServices.shared.settings.set(FinderImportRecord.namespace, next)
    }
}
