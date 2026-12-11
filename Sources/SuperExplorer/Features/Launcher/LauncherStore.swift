import AppKit
import Observation
import SuperExplorerCore

/// What the launcher knows, for the whole app (every window shows the same sets): the saved sets per folder (settings
/// namespace `launcher`), the default apps found on this Mac, and — under `SE_E2E=1` — the launches a test asked for.
///
/// - The default set is derived, never saved: it lives on the home folder in the rules and is rebuilt from what is installed.
///   Only a set the user chose writes `launcher.json`.
/// - A folder that is renamed or moved takes its set with it (`FileJournal.didRecord`, `.move` / `.rename`) — `LauncherFollow`.
///   U1's `FollowMoves.register("launcher")` replaces this subscription when that lands (rebasing is idempotent).
@Observable
final class LauncherStore {
    static let shared = LauncherStore()

    /// The sets the user saved, by folder path.
    private(set) var sets: [String: LauncherSet] = [:]
    /// The apps Hap-style defaults stand for on this Mac (Terminal, and whichever of Xcode, VS Code, Fork, Tower are installed).
    private(set) var defaultItems: [LauncherItem] = []

    /// One launch an e2e run asked for instead of starting anything.
    struct Launch: Equatable {
        enum Target: Equatable {
            case app(path: String)
            case command(command: String, script: String)
        }
        var folder: String
        var target: Target
    }
    private(set) var launches: [Launch] = []
    /// What folders hold, as far as the "show when" conditions ask: per folder the patterns that were checked and the ones its names
    /// matched (never the names — a 100,000-file folder costs two small sets). Read off the main thread by `refreshFit`.
    struct Fit: Equatable {
        var evaluated: Set<String>
        var matched: Set<String>
    }
    private(set) var fitCache: [String: Fit] = [:]

    @ObservationIgnored private var started = false
    @ObservationIgnored private var lastJournalID = 0
    @ObservationIgnored private var home: String { AppServices.shared.environment.home.path }

    private init() {}

    // MARK: start

    /// Load the sets, look up the default apps and follow renamed folders. Idempotent; called once at launch by `LauncherFeature`.
    func start() {
        guard !started else { return }
        started = true
        let settings: LauncherSettings? = AppServices.shared.settings.get("launcher")
        sets = settings?.sets ?? [:]
        refreshDefaults()
        lastJournalID = AppServices.shared.journal.last?.id ?? 0
        NotificationCenter.default.addObserver(forName: FileJournal.didRecord, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.journalChanged() }
        }
        // an app installed while Super Explorer runs shows up in the defaults the next time it comes forward
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                LauncherApps.shared.forgetMissing()
                self?.refreshDefaults()
            }
        }
        if AppServices.shared.environment.isE2E == false { LauncherLaunch.sweepLeftovers() }
    }

    private func refreshDefaults() {
        let apps = LauncherApps.shared
        let only = AppServices.shared.environment.launcherDefaultIDs  // e2e: a fixed set, never this Mac's own apps
        let items = LauncherDefaults.items { candidate in
            if let only, !only.contains(candidate.id) { return nil }
            return apps.installedPath(for: candidate)
        }
        if items != defaultItems { defaultItems = items }
    }

    // MARK: asking

    /// The set that applies to `folder`: the nearest saved one, else the default.
    func resolved(for folder: URL) -> LauncherResolved {
        LauncherRules.resolve(for: folder.path, saved: sets, defaultItems: defaultItems, home: home)
    }

    /// What the folder would use if it had no set of its own.
    func inherited(for folder: URL) -> LauncherResolved {
        LauncherRules.inherited(for: folder.path, saved: sets, defaultItems: defaultItems, home: home)
    }

    /// The folder's own saved set, if it has one.
    func ownSet(for folder: URL) -> LauncherSet? { sets[LauncherKey.normalize(folder.path)] }

    /// The seam P1 (the preview pane's folder card) and anything else that describes a folder's apps reads: which apps a folder
    /// uses, where they come from ("Apps for this folder — uses the launcher from <folder>") and the label under the bar.
    /// `apps` are only the ones installed on this Mac, in order; fit conditions are not applied (they depend on the folder's contents).
    struct Description {
        var folder: String
        /// The folder the set that applies lives on (home for the default set).
        var source: String
        var isDefault: Bool
        var isInherited: Bool
        var apps: [Item]
        var originText: String
        /// The name inside `originText` that is shown in bold.
        var originName: String

        struct Item: Equatable {
            var title: String
            /// The app's path, nil for a command.
            var appPath: String?
            var isCommand: Bool
        }
    }

    func describe(folder: URL) -> Description {
        let resolved = resolved(for: folder)
        let origin = LauncherOrigin.label(for: folder.path, resolved: resolved, rootName: String(localized: "Macintosh HD"))
        let items = resolved.items.compactMap { item -> Description.Item? in
            if let command = item.commandTitle { return .init(title: command, appPath: nil, isCommand: true) }
            guard let app = LauncherApps.shared.app(for: item) else { return nil }
            return .init(title: app.name, appPath: app.url.path, isCommand: false)
        }
        return Description(
            folder: folder.path, source: resolved.folder, isDefault: resolved.isDefault,
            isInherited: LauncherKey.normalize(folder.path) != LauncherKey.normalize(resolved.folder), apps: items, originText: origin.text,
            originName: origin.name)
    }

    // MARK: changing

    /// Replace the saved sets (the setup sheet's Save) and write them down.
    func setSets(_ next: [String: LauncherSet]) {
        guard next != sets else { return }
        sets = next
        save()
    }

    private func save() {
        do {
            try AppServices.shared.settings.set("launcher", LauncherSettings(sets: sets))
        } catch {
            NSLog("launcher: could not save: \(error)")
        }
    }

    // MARK: following moves

    /// The notification arrives on the main queue a moment after the entry was recorded: read what the journal has that is new.
    private func journalChanged() {
        for entry in AppServices.shared.journal.entries where entry.id > lastJournalID {
            lastJournalID = entry.id
            followMoves(of: entry)
        }
    }

    private func followMoves(of entry: JournalEntry) {
        guard entry.op == .move || entry.op == .rename else { return }
        let moves = entry.items.compactMap { item -> LauncherMove? in
            guard let from = item.from, let to = item.to else { return nil }
            return LauncherMove(from: from.path, to: to.path)
        }
        guard !moves.isEmpty, let next = LauncherFollow.rebased(sets, moves) else { return }
        sets = next
        save()
    }

    // MARK: what folders hold

    /// The patterns the folder's names matched when it was last read (empty until the first read finished).
    func matched(in folder: URL) -> Set<String> { fitCache[folder.path]?.matched ?? [] }

    /// Has a read that covered all of `patterns` finished for the folder?
    func covers(_ patterns: Set<String>, in folder: URL) -> Bool { patterns.isSubset(of: fitCache[folder.path]?.evaluated ?? []) }

    @ObservationIgnored private var fitReads: [String: (patterns: Set<String>, again: Bool)] = [:]

    /// Read the folder again and check `patterns` (and whatever it was asked before) against its names; observers of `fitCache` run
    /// when the answer differs. One read per folder at a time: a request that arrives meanwhile is read right after it.
    func refreshFit(in folder: URL, patterns: Set<String>) {
        let path = folder.path
        if let running = fitReads[path] {
            fitReads[path] = (running.patterns.union(patterns), true)
            return
        }
        fitReads[path] = (patterns, false)
        Task { @MainActor [weak self] in
            guard let self else { return }
            while let job = self.fitReads[path] {
                self.fitReads[path] = (job.patterns, false)
                let wanted = job.patterns.union(self.fitCache[path]?.evaluated ?? [])
                let matched = await LauncherNames.matched(in: folder, patterns: Array(wanted))
                let fit = Fit(evaluated: wanted, matched: matched)
                if self.fitCache[path] != fit {
                    if self.fitCache.count >= 64, self.fitCache[path] == nil, let oldest = self.fitCache.keys.first { self.fitCache.removeValue(forKey: oldest) }
                    self.fitCache[path] = fit
                }
                if self.fitReads[path]?.again != true { self.fitReads[path] = nil }
            }
        }
    }

    // MARK: e2e recording

    func recordLaunch(_ launch: Launch) { launches.append(launch) }
}
