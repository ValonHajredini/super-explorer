import AppKit
import Observation
import SuperExplorerCore

/// The list's memory (`ListViewSettings`): how each folder is sorted and which columns it shows. One per app, shared by every
/// window and pane, persisted as the `list-view` settings namespace. `@Observable`, so a list follows a column being switched on
/// from a menu or command just like one switched on in another window.
@Observable
final class ListSettingsStore {
    static let shared = ListSettingsStore()
    static let namespace = "list-view"

    private(set) var settings: ListViewSettings

    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var pendingSave: Task<Void, Never>?

    private init() {
        settings = AppServices.shared.settings.get(Self.namespace, fallback: ListViewSettings())
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ListSettingsStore.shared.flush() }
        }
    }

    // MARK: what the user chose

    func remember(sort: SortSpec, for folder: URL) {
        guard settings.folders[folder.path]?.sort != sort || settings.lastUsed.sort != sort else { return }
        settings.remember(sort: sort, for: folder.path)
        save(now: true)
    }

    /// `now: false` while a column is being dragged wider: the file is written once the mouse has rested.
    func remember(columns: ListColumnLayout, for folder: URL, now: Bool = true) {
        guard settings.folders[folder.path]?.columns != columns || settings.lastUsed.columns != columns else { return }
        settings.remember(columns: columns, for: folder.path)
        save(now: now)
    }

    func toggleColumn(_ column: ListColumnID, for folder: URL) {
        var layout = settings.columns(for: folder.path)
        layout.setVisible(!layout.isVisible(column), column)
        remember(columns: layout, for: folder)
    }

    /// A folder was renamed or moved (F1's `files:changed` follow): its choices go with it.
    func rebase(from old: URL, to new: URL) {
        settings.rebase(from: old.path, to: new.path)
        save(now: true)
    }

    /// Folders renamed or moved together, an undo's too (U1's `FollowMoves`): their choices go with them, one write for all.
    func followMoves(_ moves: [PathMove]) {
        var next = settings
        next.followMoves(moves)
        guard next != settings else { return }
        settings = next
        save(now: true)
    }

    // MARK: persistence

    private func save(now: Bool) {
        dirty = true
        pendingSave?.cancel()
        if now {
            flush()
            return
        }
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    func flush() {
        pendingSave?.cancel()
        guard dirty else { return }
        dirty = false
        try? AppServices.shared.settings.set(Self.namespace, settings)
    }
}
