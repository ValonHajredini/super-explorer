import AppKit
import SuperExplorerCore

/// What happens in the app when the store has new answers: the list's Size cells are drawn again, a list that is sorted by Size sorts
/// again (not on every answer: at most once per `FolderSizePolicy.sortInterval`, so rows move in steps), and the status bar adds its
/// selection up again.
final class FolderSizeCoordinator {
    static let shared = FolderSizeCoordinator()

    private let controllers = NSHashTable<FolderSizeDemandController>.weakObjects()
    private var observer: NSObjectProtocol?
    private var lastSort: TimeInterval = 0
    private var sortScheduled = false
    /// How many times a list was told to sort again (e2e: sorting by Size re-sorts as sizes arrive, but not once per folder).
    private(set) var resorts = 0

    private init() {
        observer = NotificationCenter.default.addObserver(forName: FolderSizeStore.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.answersChanged() }
        }
    }

    func register(_ controller: FolderSizeDemandController) { controllers.add(controller) }

    var sortingPanes: Bool { controllers.allObjects.contains(where: \.sortsBySize) }
    private var largestSortedList: Int { controllers.allObjects.map(\.sortedListCount).max() ?? 0 }

    private func answersChanged() {
        if FolderSizeSettings.shared.showInList { ListViewHooks.shared.invalidateRowStyles() }
        NotificationCenter.default.post(name: StatusBarSeams.folderSizesDidChange, object: nil)
        for controller in controllers.allObjects { controller.answersChanged() }
        if FolderSizeSettings.shared.showInList, sortingPanes { resortSoon() }
    }

    /// The list's order depends on sizes: compute it again, now or when the interval since the last time has passed.
    func resortSoon() {
        guard !sortScheduled else { return }
        let interval = FolderSizePolicy.sortInterval(forCount: largestSortedList)
        let now = ProcessInfo.processInfo.systemUptime
        let wait = max(0, lastSort + interval - now)
        if wait <= 0 {
            resortNow()
            return
        }
        sortScheduled = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            self?.sortScheduled = false
            self?.resortNow()
        }
    }

    func resortNow() {
        lastSort = ProcessInfo.processInfo.systemUptime
        resorts += 1
        NotificationCenter.default.post(name: PaneEntries.folderSizesDidChange, object: nil)
    }
}
