import AppKit
import Observation
import SuperExplorerCore
import UniformTypeIdentifiers

/// The state of one Get Info window — or of the Inspector, which retargets the same model as the selection moves. It reads the
/// item (or items) off the main thread, keeps them current while the window is open (the file changes on disk, is renamed,
/// moved, trashed), counts a folder in the background, and does the edits the window offers (rename, comment, lock,
/// permissions, the app to open with). The window is a view of it (`GetInfoView`).
///
/// One item: `facts` and the sections' data. Several items: `summary`. Nothing: the model is idle.
@Observable
final class GetInfoModel {
    nonisolated enum SizeState: Equatable, Sendable {
        case none
        /// A folder is being counted; `items` is how many entries the walk has met so far.
        case calculating(items: Int)
        case done(FolderTotals)
    }

    /// An app that can open the file shown in "Open with".
    nonisolated struct OpenWithApp: Identifiable, Equatable, Sendable {
        let url: URL
        let name: String
        let bundleIdentifier: String
        let isDefault: Bool
        var id: String { url.path }
    }

    /// What the window says about several items at once.
    nonisolated struct Summary: Equatable, Sendable {
        var count = 0
        /// Items actually read (the first `summaryLimit`).
        var counted = 0
        var kinds = ""
        var fileLogical: Int64 = 0
        var fileAllocated: Int64 = 0
        var folderCount = 0
        var parent: URL?
        /// The first items, for the stack of icons in the header.
        var iconURLs: [URL] = []
    }

    nonisolated static let summaryLimit = 5000

    // MARK: what the window shows

    var targets: [URL] = []
    /// The one item (nil while it loads, for several items, and once it is gone).
    var facts: GetInfoFacts?
    var summary: Summary?
    var sizeState: SizeState = .none
    var metadata = GetInfoMetadata()
    var metadataLoaded = false
    var preview: NSImage?
    var comment = ""
    var apps: [OpenWithApp] = []
    /// The app chosen for this file only (`com.apple.LaunchServices.OpenWith`), when there is one.
    var chosenAppID: String?
    var isGone = false
    /// The first load of the item has finished (the window knows whether to say "no longer there").
    var hasLoaded = false

    /// Why the last edit (comment, lock, permissions, app) did not happen, in plain words; cleared by the next one that works.
    var editError: String?
    /// The section that edit belongs to: the line shows under that section only.
    var editErrorSection: GetInfoSection?

    /// What the text fields hold while the person edits them.
    var nameDraft = ""
    var commentDraft = ""
    @ObservationIgnored var isEditingName = false
    @ObservationIgnored var isEditingComment = false
    /// A rename typed in the window is being asked about (a sheet is up) or carried out: Return and the field losing focus to that
    /// sheet must not start a second one.
    @ObservationIgnored var isResolvingName = false

    @ObservationIgnored weak var window: NSWindow?
    /// The window title changed ("Report.pdf Info").
    @ObservationIgnored var onTitleChange: ((String) -> Void)?
    /// The content is this tall now (points): the window grows or shrinks to it until the person resizes it themselves.
    @ObservationIgnored var onContentHeight: ((CGFloat) -> Void)?
    @ObservationIgnored var contentHeight: CGFloat = 0
    /// The item was deleted or trashed: Finder closes the window; the Inspector keeps showing the selection.
    @ObservationIgnored var onGone: (() -> Void)?
    /// The item is somewhere else now (renamed, moved): the coordinator re-keys the window.
    @ObservationIgnored var onRetarget: (() -> Void)?

    // MARK: counters the test driver reads

    @ObservationIgnored var commentsSaved = 0
    /// "Change All…" confirmed (under e2e nothing is changed in LaunchServices, only written here).
    @ObservationIgnored var changeAllRequests: [String] = []
    @ObservationIgnored var reloads = 0
    @ObservationIgnored var walks = 0
    @ObservationIgnored var walksCancelled = 0

    // MARK: private work

    @ObservationIgnored var bookmark: Data?
    /// The volume the item was on when it was first read. The window never leaves it by itself: what a bookmark or the path
    /// answers on another volume is not our item (`GetInfoLocator.locate`). Only this app's own move takes the window along.
    @ObservationIgnored var volume: GetInfoVolume?
    @ObservationIgnored var reloadTask: Task<Void, Never>?
    @ObservationIgnored var reloadPending = false
    @ObservationIgnored var walkTask: Task<Void, Never>?
    /// Which walk is the current one (a newer one, or a cancel, makes an older one's answer moot).
    @ObservationIgnored var walkSerial = 0
    /// A count is running right now.
    @ObservationIgnored var isWalking = false
    /// The folder changed while a count was running: count once more when it is over.
    @ObservationIgnored var walkPending = false
    /// A count is waiting for its moment (`scheduleWalk`).
    @ObservationIgnored var walkScheduled = false
    /// How long the last count took: the next one waits at least that long, so a folder that changes all the time is not counted
    /// without a break.
    @ObservationIgnored var lastWalkSeconds: Double = 0
    @ObservationIgnored var detailTasks: [Task<Void, Never>] = []
    @ObservationIgnored var appsTask: Task<Void, Never>?
    /// The "Open with" list must be read again at the item's new path (a retarget dropped the answer on its way).
    @ObservationIgnored var appsStale = false
    @ObservationIgnored var parentTokens: [DirectoryWatcher.Token] = []
    @ObservationIgnored var treeWatcher: SearchTreeWatcher?
    @ObservationIgnored var journalObserver: NSObjectProtocol?
    @ObservationIgnored var volumeObservers: [NSObjectProtocol] = []
    @ObservationIgnored var generation = 0
    @ObservationIgnored var loadedModified: Date?

    var services: AppServices { .shared }

    init() {
        // posted on the main thread right after the entry was appended, so `journal.last` is the entry this note is about
        journalObserver = NotificationCenter.default.addObserver(
            forName: FileJournal.didRecord, object: AppServices.shared.journal, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let entry = self.services.journal.last else { return }
                self.journalDidRecord(entry)
            }
        }
        observeVolumes()
    }

    // MARK: targets

    var isSummary: Bool { targets.count > 1 }

    /// Show these items: one (its facts), several (their summary) or none. The same target again changes nothing.
    func setTargets(_ urls: [URL]) {
        let normalized = urls.map(\.fileNormalized)
        guard normalized != targets else { return }
        stopWork()
        commitPending()
        targets = normalized
        facts = nil
        summary = nil
        sizeState = .none
        metadata = GetInfoMetadata()
        metadataLoaded = false
        preview = nil
        comment = ""
        apps = []
        chosenAppID = nil
        isGone = false
        hasLoaded = false
        bookmark = nil
        volume = nil
        loadedModified = nil
        generation += 1
        switch normalized.count {
        case 0: break
        case 1: startSingle()
        default: startSummary()
        }
        announceTitle()
    }

    /// The same item at another path (renamed or moved): the window stays, its watchers move with it.
    func retarget(to url: URL) {
        let new = url.fileNormalized
        guard targets.count == 1, targets[0] != new else { return }
        let wasCounting = isWalking || walkPending || walkScheduled
        targets = [new]
        // every answer still on its way was asked at the old path and is dropped (`generation`): ask again at the new one — the
        // details (`loadedModified` forgotten), the apps, and a count that was running (else "Calculating…" would never end)
        generation += 1
        cancelWalk()
        for task in detailTasks { task.cancel() }
        detailTasks = []
        if appsTask != nil { appsStale = true }
        appsTask?.cancel()
        appsTask = nil
        loadedModified = nil
        unwatch()
        watchSingle(new)
        reloadNow()
        if wasCounting, facts?.needsWalk == true {
            if case .done = sizeState { startWalk(new, refresh: true) } else { startWalk(new) }
        }
        onRetarget?()
    }

    /// The title the window wears.
    var title: String {
        if let facts { return GetInfoFormat.windowTitle(name: facts.name) }
        if targets.count > 1 { return GetInfoFormat.windowTitle(name: GetInfoFormat.summaryTitle(count: targets.count)) }
        if let first = targets.first { return GetInfoFormat.windowTitle(name: first.lastPathComponent) }
        return String(localized: "Info")
    }

    func announceTitle() { onTitleChange?(title) }

    func contentHeightChanged(_ height: CGFloat) {
        contentHeight = height
        if hasLoaded { onContentHeight?(height) }
    }

    /// Ends everything the model started: tasks, watchers, the journal observer. Call when the window closes.
    func stop() {
        commitPending()
        stopWork()
        if let journalObserver { NotificationCenter.default.removeObserver(journalObserver) }
        journalObserver = nil
        for observer in volumeObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        volumeObservers = []
    }

    func stopWork() {
        generation += 1
        reloadTask?.cancel()
        reloadTask = nil
        reloadPending = false
        cancelWalk()
        for task in detailTasks { task.cancel() }
        detailTasks = []
        appsTask?.cancel()
        appsTask = nil
        appsStale = false
        unwatch()
    }

    /// Stops the running count (and any that was waiting): its answer, if one still comes, is not used.
    func cancelWalk() {
        walkTask?.cancel()
        walkTask = nil
        walkSerial += 1
        isWalking = false
        walkPending = false
        walkScheduled = false
    }

    func unwatch() {
        for token in parentTokens { token.cancel() }
        parentTokens = []
        treeWatcher?.stop()
        treeWatcher = nil
    }

    // MARK: the sections the window shows

    /// The sections of a single item, top to bottom (More Info and Preview only when the file has something to put there).
    var shownSections: [GetInfoSection] {
        if isSummary { return GetInfoSection.summary }
        guard let facts else { return [] }
        return GetInfoSection.shown(for: facts, hasMoreInfo: !GetInfoMoreInfo.lines(for: metadata).isEmpty, hasPreview: preview != nil)
    }

    /// The Size row of one item or of the summary.
    var sizeText: GetInfoFormat.SizeText? {
        if let facts {
            if facts.needsWalk {
                switch sizeState {
                case .none: return GetInfoFormat.calculating(itemsSoFar: 0)
                case .calculating(let items): return GetInfoFormat.calculating(itemsSoFar: items)
                case .done(let totals): return GetInfoFormat.folderSize(totals)
                }
            }
            return GetInfoFormat.fileSize(logical: facts.logicalSize, allocated: facts.allocatedSize)
        }
        if let summary {
            switch sizeState {
            case .calculating(let items): return GetInfoFormat.calculating(itemsSoFar: items)
            case .none: return GetInfoFormat.calculating(itemsSoFar: 0)
            case .done(let folders):
                let totals = FolderTotals(
                    items: folders.items, logicalBytes: summary.fileLogical + folders.logicalBytes,
                    allocatedBytes: summary.fileAllocated + folders.allocatedBytes, unreadableFolders: folders.unreadableFolders)
                let onDisk = totals.allocatedBytes == 0 ? String(localized: "Zero bytes") : GetInfoFormat.shortSize(totals.allocatedBytes)
                var primary = String(localized: "\(onDisk) on disk")
                if totals.isPartial { primary += " — " + String(localized: "some folders couldn’t be read") }
                return GetInfoFormat.SizeText(primary: primary, secondary: totals.logicalBytes > 0 ? GetInfoFormat.exactBytes(totals.logicalBytes) : nil)
            }
        }
        return nil
    }

    /// The size as one short phrase for the header line ("184 KB", "1.2 GB"), `nil` while a folder is being counted.
    var headerSize: String? {
        guard let facts else { return nil }
        if facts.needsWalk {
            if case .done(let totals) = sizeState { return GetInfoFormat.shortSize(totals.allocatedBytes) }
            return nil
        }
        return GetInfoFormat.shortSize(facts.logicalSize)
    }

    /// The text of the current Size row as the driver reports it.
    var sizeSummaryText: String {
        guard let text = sizeText else { return "" }
        return [text.primary, text.secondary].compactMap { $0 }.joined(separator: "\n")
    }

    var user: GetInfoPermissions.User { .current }
}
