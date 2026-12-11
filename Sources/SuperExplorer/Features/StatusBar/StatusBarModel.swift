import AppKit
import Observation
import SuperExplorerCore

/// What one window's status bar knows that is not simply "read the pane": the selection's total size and the disk text's
/// numbers. One per window (`model(for:)`), made by the layout and read by the items and the test state.
///
/// - **The selection's size is never added up on the main thread when it could stall it.** A small selection of a small
///   folder is summed on the spot; a big one (⌘A on 100,000 items) goes to a background task, started 40 ms after the last
///   change and cancelled by the next one, so holding ⇧↓ in a huge folder runs one sum, not one per key repeat.
///   Until the answer is in, the size is left out ("100,000 selected") — never a wrong one.
/// - **The volume** is `VolumesStore`'s (the sidebar's Locations / disk card): this model only asks it to read the free space
///   again — when the pane goes somewhere, after every file operation (`FileJournal.didRecord`) and when the window
///   becomes key — because the sidebar's own refresh stops while the sidebar is hidden.
@Observable
final class StatusBarModel {
    /// What is summed on the spot: more selected paths or listed entries than this go to the background.
    static let inlineLimit = 5_000
    static let debounce: Duration = .milliseconds(40)

    private static let models = NSMapTable<WindowContext, StatusBarModel>.weakToStrongObjects()

    static func model(for context: WindowContext) -> StatusBarModel {
        if let existing = models.object(forKey: context) { return existing }
        let model = StatusBarModel(context: context)
        models.setObject(model, forKey: context)
        return model
    }

    /// The model of a window that has one (the test state asks, it must not make one).
    static func existing(for context: WindowContext) -> StatusBarModel? { models.object(forKey: context) }

    // MARK: state

    /// The selection added up; nil while nothing is selected or the sum is still being made.
    private(set) var selectionSummary: SelectionSummary?
    /// A sum is on its way (a big selection).
    private(set) var isSizing = false
    /// How many sums were started in the background (the test state shows it: a small selection never starts one).
    @ObservationIgnored private(set) var backgroundSums = 0
    /// How many times the free space was asked for (navigation, file operations, the window becoming key) — the test state shows it.
    @ObservationIgnored private(set) var volumeRefreshes = 0
    /// Where each crumb button is, in the crumbs row's own coordinates (e2e only — SwiftUI buttons have no frame the driver can read).
    @ObservationIgnored var crumbFrames: [String: CGRect] = [:]
    /// The wording the layout chose, and what it measured — published for the test state, not read by any view.
    @ObservationIgnored var layoutReport = StatusLayoutReport()

    // MARK: wiring

    @ObservationIgnored private weak var context: WindowContext?
    @ObservationIgnored private var loop: ObservationLoop?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var sizeTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var lastVolumeFolder: URL?
    @ObservationIgnored private var refreshingVolume = false
    @ObservationIgnored private var refreshVolumeAgain = false
    /// What FS1 told us changed: reading it in the loop's body makes a new measurement re-sum the selection.
    private var folderSizesVersion = 0
    @ObservationIgnored private var requestedMeasurement = Set<URL>()

    private init(context: WindowContext) {
        self.context = context
    }

    /// Start following the window (idempotent). Called when the layout appears.
    func start() {
        guard loop == nil else { return }
        loop = ObservationLoop { [weak self] in self?.update() }

        let center = NotificationCenter.default
        observers.append(
            center.addObserver(forName: FileJournal.didRecord, object: AppServices.shared.journal, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshVolume() }
            })
        observers.append(
            center.addObserver(forName: StatusBarSeams.folderSizesDidChange, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.folderSizesVersion += 1 }
            })
        if let window = context?.window {
            observers.append(
                center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                    Task { @MainActor in self?.refreshVolume() }
                })
        }
    }

    // MARK: following the pane

    /// Runs now and whenever something it reads changes: the active pane (selection, folder), what it lists and FS1's numbers.
    private func update() {
        guard let context else { return }
        let pane = context.model.activePane
        let entries = context.model.paneEntries(pane.id).entries
        _ = folderSizesVersion
        // FS1 may be installed after the window exists: reading it here makes that re-sum the selection
        let source = StatusBarSeams.shared.folderSizes

        scheduleSize(selection: pane.selection, entries: entries, source: source)
        if lastVolumeFolder != pane.path {
            lastVolumeFolder = pane.path
            refreshVolume()
        }
    }

    // MARK: the selection's size

    private func scheduleSize(selection: [URL], entries: [FileEntry], source: (any FolderSizeSource)?) {
        sizeTask?.cancel()
        generation += 1
        let mine = generation
        guard !selection.isEmpty else {
            selectionSummary = nil
            isSizing = false
            requestedMeasurement = []
            return
        }

        if max(selection.count, entries.count) <= Self.inlineLimit {
            let summary = SelectionSize.summarize(selection: selection, entries: entries, folderSize: { source?.measuredSize(of: $0) })
            selectionSummary = summary
            isSizing = false
            if let summary { ask(source, toMeasure: summary) }
            return
        }

        backgroundSums += 1
        isSizing = true
        sizeTask = Task { [weak self] in
            try? await Task.sleep(for: Self.debounce)
            guard !Task.isCancelled, let self, mine == self.generation else { return }
            // whatever was shown belongs to the old selection
            self.selectionSummary = nil
            let summary = await Self.summarize(selection: selection, entries: entries, source: source)
            guard !Task.isCancelled, mine == self.generation, let summary else { return }
            self.selectionSummary = summary
            self.isSizing = false
            self.ask(source, toMeasure: summary)
        }
    }

    @concurrent
    private nonisolated static func summarize(selection: [URL], entries: [FileEntry], source: (any FolderSizeSource)?) async -> SelectionSummary? {
        SelectionSize.summarize(
            selection: selection, entries: entries, folderSize: { source?.measuredSize(of: $0) }, isCancelled: { Task.isCancelled })
    }

    /// Tell FS1 which selected folders nobody has measured (once per folder until the selection changes to something else).
    private func ask(_ source: (any FolderSizeSource)?, toMeasure summary: SelectionSummary) {
        guard let source, !summary.unmeasuredSample.isEmpty else { return }
        let fresh = summary.unmeasuredSample.filter { requestedMeasurement.insert($0).inserted }
        if !fresh.isEmpty { source.requestMeasurement(of: fresh) }
    }

    // MARK: the volume

    /// Read the free space of the volume the active pane is on again (coalesced: one read at a time, one more if asked meanwhile).
    func refreshVolume() {
        volumeRefreshes += 1
        guard let folder = context?.model.activePane.path else { return }
        if refreshingVolume {
            refreshVolumeAgain = true
            return
        }
        refreshingVolume = true
        Task { [weak self] in
            var folder = folder
            repeat {
                self?.refreshVolumeAgain = false
                await VolumesStore.shared.refreshCapacity(for: folder)
                if let latest = self?.context?.model.activePane.path { folder = latest }
            } while self?.refreshVolumeAgain == true
            self?.refreshingVolume = false
        }
    }

    // MARK: what the items show

    /// Does the pane list a folder's files? Not while something else draws the pane (search results count themselves) and
    /// not for a view that lists no files (a terminal).
    func listsFolder(_ pane: PaneState) -> Bool {
        guard let registry = context?.registry else { return true }
        if registry.view(for: pane.viewMode)?.isHidden == true { return false }
        return !registry.paneOverrides.items.contains { $0.when(pane) }
    }

    /// The path crumbs show for exactly one selected item (Hap): the URL of that item.
    func crumbTarget(_ pane: PaneState) -> URL? {
        guard listsFolder(pane), pane.selection.count == 1 else { return nil }
        return pane.selection[0]
    }
}

/// What the layout decided and measured, for the test state.
struct StatusLayoutReport {
    var wording: StatusFit.Wording = .full
    var barWidth: CGFloat = 0
    var widths: StatusFit.Widths?
    var centerUsed = false
}
