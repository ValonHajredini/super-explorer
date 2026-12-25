import Foundation

/// A folder's measured size, as the scheduler keeps it: what the walk found (`FolderTotals`, from `FolderSize.measure` — the app's one
/// folder walker) and how fresh it is.
public struct FolderSizeResult: Sendable, Equatable {
    public var totals: FolderTotals
    /// When the answer arrived (the scheduler's clock).
    public var measuredAt: TimeInterval
    /// How long the walk took: what a re-walk costs, which decides how soon a changed folder is walked again.
    public var walkSeconds: TimeInterval
    /// Something inside the folder changed after this answer: it is still shown, until a newer one replaces it.
    public var staleSince: TimeInterval?
    /// A stale answer is walked again from this moment on (when somebody still wants it).
    public var refreshAt: TimeInterval = 0

    public init(totals: FolderTotals, measuredAt: TimeInterval, walkSeconds: TimeInterval) {
        self.totals = totals
        self.measuredAt = measuredAt
        self.walkSeconds = walkSeconds
    }

    public var isStale: Bool { staleSince != nil }
    /// Not one byte of it could be read (a folder nobody may open): the list says `--`, not "Zero bytes".
    public var isUnreadable: Bool { totals.unreadableFolders > 0 && totals.items == 0 }
    /// The number every place that shows "the size of a folder" uses: the bytes of the files' data, like the files' own sizes in the
    /// list (Get Info also shows what the folder takes on the disk).
    public var bytes: Int64 { totals.logicalBytes }
}

/// Which folders get measured, and when: the bookkeeping behind the list's Size column, the status bar's selection total, the disk card
/// and the preview (FS1; Hap's E10.3 `ListSizeScheduler`, in Swift). **Pure** — no clock, no timers, no disk: the caller passes `now`
/// (seconds, any steady clock), asks `plan(now:)` what to start and what to cancel, runs the walks and reports back with `finished`.
///
/// Nothing is measured just because it exists — a folder list can hold thousands of folders and every measurement is a disk walk:
/// - **Selected** folders (tier 0: the folders the selection holds and the folder the disk card shows) come first, then
/// - **Visible** rows (tier 1: one list of folders per pane, top row first), then
/// - **Background** folders (tier 2: the rest of a list that is sorted by Size — an off-screen folder may belong at the top —
///   nearest to the visible window first), only while no wanted folder of the tiers above is still waiting for its first walk.
/// - A folder must be wanted for a moment (`settle`) before its walk starts, so skimming through a list or arrowing through folders
///   measures nothing; a walk for a folder nobody wants any more is cancelled; at most `maxRunning` walks at a time.
/// - A finished answer is kept and shown until a newer one replaces it. A folder that changed (`invalidate`) is measured again once it
///   has been quiet for a moment — after a pause that grows with what a walk costs — and only while it is wanted: the walk for a
///   folder nobody shows is never re-run, and a walk that was running when its folder changed is followed by another.
public struct FolderSizeScheduler: Sendable {
    public struct Options: Sendable, Equatable {
        /// Walks in flight at once.
        public var maxRunning = 3
        /// A visible or background folder must be wanted this long before its walk starts.
        public var visibleSettle: TimeInterval = 0.15
        /// A selected folder waits a little longer: arrowing through a list of folders must not start a walk per row.
        public var selectedSettle: TimeInterval = 0.3
        /// A changed folder is measured again once it has been quiet this long…
        public var refreshDebounce: TimeInterval = 0.5
        /// …or this many times as long as its last walk took, whichever is longer (capped at `ttl`).
        public var refreshCostFactor = 10.0
        /// A folder that changes all the time (a build folder) is still measured again this long after its first change at the latest…
        public var maxStaleDelay: TimeInterval = 30
        /// An answer is trusted this long even if nothing reported a change…
        public var ttl: TimeInterval = 300
        /// …or this many times as long as its walk took, whichever is longer: a list that just sits there is re-walked a small
        /// fraction of the time, not every few minutes for as long as the window is open.
        public var ttlCostFactor = 60.0
        /// Answers kept (the oldest unwanted ones go first).
        public var maxResults = 10_000
        public init() {}
    }

    /// What the caller has to do after `plan`.
    public struct Plan: Sendable, Equatable {
        public var start: [URL] = []
        public var cancel: [URL] = []
        /// Ask again at this moment: something is waiting out its settle time or its refresh pause.
        public var wakeAt: TimeInterval?
        public init() {}
        public var isEmpty: Bool { start.isEmpty && cancel.isEmpty }
    }

    public struct Run: Sendable, Equatable {
        public var startedAt: TimeInterval
        /// The folder changed while it was being walked: the answer is out of date on arrival.
        public var dirty = false
    }

    public var options: Options
    public private(set) var results: [URL: FolderSizeResult] = [:]
    public private(set) var running: [URL: Run] = [:]
    /// Counts every change of `results` (a cache of something derived from them knows when it is stale).
    public private(set) var version = 0

    private struct PaneDemand: Sendable {
        var visible: [URL]
        var listed: [URL]
        var focus: Int
        /// `listed` as a set, and when the pane first gave a list: a background folder settles from then (`since` holds only the
        /// selected and the visible folders — a list can hold 100,000 and must not be walked over on every scroll or arrow key).
        var listedSet: Set<URL>
        var listedSince: TimeInterval
        /// `listed` indices, nearest to `focus` first.
        var order: [Int32]
        /// Where `order` starts looking again: everything before it is settled (fresh) — reset by anything that could change that.
        var cursor = 0
    }

    private var selected: [String: [URL]] = [:]
    private var selectedOwners: [String] = []
    private var panes: [String: PaneDemand] = [:]
    private var paneOwners: [String] = []
    private var selectedSet = Set<URL>()
    private var visibleSet = Set<URL>()
    /// The first moment a folder has been wanted without a break.
    private var since: [URL: TimeInterval] = [:]

    public init(options: Options = Options()) {
        self.options = options
    }

    // MARK: reading

    public func result(of folder: URL) -> FolderSizeResult? { results[folder] }
    public func isRunning(_ folder: URL) -> Bool { running[folder] != nil }
    public func isWanted(_ folder: URL) -> Bool {
        selectedSet.contains(folder) || visibleSet.contains(folder) || panes.values.contains { $0.listedSet.contains(folder) }
    }
    /// Is somebody waiting for this folder's FIRST answer (it has none, and it is wanted)?
    public func isAwaiting(_ folder: URL) -> Bool { results[folder] == nil && isWanted(folder) }

    // MARK: demand

    /// The folders the selection of `owner` (a window) holds, plus the one its disk card shows — most wanted first.
    public mutating func setSelected(owner: String, _ folders: [URL], now: TimeInterval) {
        if folders.isEmpty {
            guard selected.removeValue(forKey: owner) != nil else { return }
            selectedOwners.removeAll { $0 == owner }
        } else {
            if selected[owner] == folders { return }
            if selected[owner] == nil { selectedOwners.append(owner) }
            selected[owner] = folders
        }
        demandChanged(now: now)
    }

    /// The folders `owner` (a pane) lists. `visible`: the ones on screen, top first. `listed`: every folder of the list in display
    /// order, only while the list is sorted by Size (empty otherwise); `focus` = how many of them lie above the visible rows.
    public mutating func setPane(owner: String, visible: [URL], listed: [URL] = [], focus: Int = 0, now: TimeInterval) {
        if visible.isEmpty && listed.isEmpty {
            guard panes.removeValue(forKey: owner) != nil else { return }
            paneOwners.removeAll { $0 == owner }
        } else {
            let focus = listed.isEmpty ? 0 : min(max(focus, 0), listed.count - 1)
            if let old = panes[owner], old.visible == visible, old.listed == listed, old.focus == focus { return }
            if panes[owner] == nil { paneOwners.append(owner) }
            let old = panes[owner]
            // the same list, only scrolled: its set is reused (arrays sharing one buffer compare in O(1)), and a list whose every
            // folder was settled stays so
            let same = old?.listed == listed
            var demand = PaneDemand(
                visible: visible, listed: listed, focus: focus, listedSet: same ? old!.listedSet : Set(listed),
                listedSince: (old?.listed.isEmpty ?? true) ? now : old!.listedSince,
                order: Self.nearestFirst(count: listed.count, focus: focus))
            if same, let old, old.cursor >= old.order.count { demand.cursor = demand.order.count }
            panes[owner] = demand
        }
        demandChanged(now: now)
    }

    /// `owner` wants nothing any more (its window closed, its pane went away).
    public mutating func removeOwner(_ owner: String, now: TimeInterval) {
        var changed = false
        if selected.removeValue(forKey: owner) != nil {
            selectedOwners.removeAll { $0 == owner }
            changed = true
        }
        if panes.removeValue(forKey: owner) != nil {
            paneOwners.removeAll { $0 == owner }
            changed = true
        }
        if changed { demandChanged(now: now) }
    }

    /// 0…n−1 from `focus` outwards: focus, focus + 1, focus − 1, focus + 2… (what is nearest the visible rows is walked first).
    static func nearestFirst(count: Int, focus: Int) -> [Int32] {
        guard count > 0 else { return [] }
        let start = min(max(focus, 0), count - 1)
        var order = [Int32]()
        order.reserveCapacity(count)
        order.append(Int32(start))
        var distance = 1
        while order.count < count {
            if start + distance < count { order.append(Int32(start + distance)) }
            if start - distance >= 0 { order.append(Int32(start - distance)) }
            distance += 1
        }
        return order
    }

    private mutating func demandChanged(now: TimeInterval) {
        selectedSet = Set(selected.values.joined())
        visibleSet = Set(panes.values.lazy.flatMap(\.visible))
        // a folder wanted without a break keeps its first moment; one nobody wants forgets it (it settles again next time)
        var kept = [URL: TimeInterval](minimumCapacity: since.count)
        for set in [selectedSet, visibleSet] {
            for folder in set where kept[folder] == nil { kept[folder] = since[folder] ?? now }
        }
        since = kept
    }

    /// Something made a settled folder due again: every list is looked through from the start.
    private mutating func rescanLists() {
        for key in Array(panes.keys) { panes[key]?.cursor = 0 }
    }

    // MARK: what the rest of the app tells us

    /// A walk ended. `totals == nil` = it was cancelled (nothing is recorded). Returns whether a result changed.
    @discardableResult
    public mutating func finished(_ folder: URL, totals: FolderTotals?, now: TimeInterval) -> Bool {
        guard let run = running.removeValue(forKey: folder) else { return false }
        guard let totals else { return false }
        results[folder] = FolderSizeResult(totals: totals, measuredAt: now, walkSeconds: max(0, now - run.startedAt))
        version += 1
        if run.dirty { markStale(folder, now: now) }
        prune()
        return true
    }

    /// Something inside `changed` happened (a file came, went or changed size): its size, and that of every folder above it, is out of
    /// date. A walk that is running for one of them is followed by another. Nothing is walked here — only what is still wanted, after the
    /// pause, by `plan`.
    public mutating func invalidate(under changed: URL, now: TimeInterval) { invalidate(under: [changed], now: now) }

    /// The same for many places at once: a folder above several of them is marked once.
    public mutating func invalidate(under changed: some Collection<URL>, now: TimeInterval) {
        guard !changed.isEmpty else { return }
        var marked = Set<URL>()
        for place in changed {
            var folder = place.fileNormalized
            while marked.insert(folder).inserted {
                markStale(folder, now: now)
                running[folder]?.dirty = true
                if folder.isFilesystemRoot { break }
                folder = folder.parentFolder
            }
        }
        rescanLists()
    }

    /// Nobody watches `root` any more (its pane went elsewhere): what is known at and below it — except under a folder that is still
    /// `watched` — may go out of date unnoticed, so it is walked again when next wanted (at once when the walk was cheap, after the
    /// usual pause when it was not). The answer is shown until the new one arrives.
    public mutating func distrust(under root: URL, watched: [URL]) {
        var changed = false
        for (folder, result) in results where result.staleSince == nil {
            guard folder == root || PathUtil.isInside(folder, of: root),
                !watched.contains(where: { folder == $0 || PathUtil.isInside(folder, of: $0) })
            else { continue }
            var stale = result
            stale.staleSince = result.measuredAt
            stale.refreshAt = result.measuredAt + refreshPause(after: result.walkSeconds)
            results[folder] = stale
            changed = true
        }
        if changed {
            version += 1
            rescanLists()
        }
    }

    /// Forget what is known about `folder` and everything inside it (it was moved, trashed or its volume went away).
    public mutating func forget(under folder: URL) { forget(under: [folder]) }

    /// The same for many folders at once.
    public mutating func forget(under folders: some Collection<URL>) {
        let roots = Set(folders.map(\.fileNormalized.path))
        guard !roots.isEmpty else { return }
        let gone = results.keys.filter { PathUtil.lies($0.path, atOrBelow: roots) }
        for key in gone { results[key] = nil }
        if !gone.isEmpty {
            version += 1
            rescanLists()
        }
    }

    private mutating func markStale(_ folder: URL, now: TimeInterval) {
        guard var result = results[folder] else { return }
        let wait = refreshPause(after: result.walkSeconds)
        let first = result.staleSince ?? now
        result.staleSince = first
        // each change pushes the refresh out (it waits for quiet), but never beyond `maxStaleDelay` after the first one
        result.refreshAt = min(now + wait, first + max(options.maxStaleDelay, wait))
        results[folder] = result
        version += 1
    }

    private func refreshPause(after walkSeconds: TimeInterval) -> TimeInterval {
        max(options.refreshDebounce, min(walkSeconds * options.refreshCostFactor, options.ttl))
    }

    // MARK: planning

    /// What to start and cancel now, and when to ask again. The scheduler assumes the caller follows the plan: a folder in `start` counts
    /// as running until `finished`, one in `cancel` no longer does.
    public mutating func plan(now: TimeInterval) -> Plan {
        var plan = Plan()
        for folder in Array(running.keys) where !isWanted(folder) {
            running[folder] = nil
            plan.cancel.append(folder)
        }
        var wakeAt = TimeInterval.infinity
        while running.count < options.maxRunning {
            let next = pick(now: now)
            wakeAt = min(wakeAt, next.wakeAt)
            guard let folder = next.folder else { break }
            running[folder] = Run(startedAt: now)
            plan.start.append(folder)
        }
        // (all walks busy: the caller plans again after every `finished`, so there is nothing to wake for)
        plan.wakeAt = wakeAt.isFinite ? wakeAt : nil
        return plan
    }

    /// When `folder` is due for a walk: ≤ now = now, `.infinity` = nothing to do.
    private func readyAt(_ folder: URL, settle: TimeInterval, now: TimeInterval, listedSince: TimeInterval? = nil) -> TimeInterval {
        let wantedSince = since[folder] ?? listedSince ?? now
        guard let result = results[folder] else { return wantedSince + settle }
        if let _ = result.staleSince { return max(result.refreshAt, wantedSince + settle) }
        if now - result.measuredAt > max(options.ttl, result.walkSeconds * options.ttlCostFactor) { return now }
        return .infinity
    }

    private mutating func pick(now: TimeInterval) -> (folder: URL?, wakeAt: TimeInterval) {
        var best: URL?
        var bestRank = Double.infinity
        var wakeAt = TimeInterval.infinity
        /// A wanted folder of the first two tiers is still waiting for its FIRST walk to be allowed to start.
        var firstWalkWaiting = false

        func consider(_ folder: URL, settle: TimeInterval, rank: Double) {
            if running[folder] != nil { return }
            let at = readyAt(folder, settle: settle, now: now)
            if at == .infinity { return }
            if at > now {
                wakeAt = min(wakeAt, at)
                if results[folder] == nil { firstWalkWaiting = true }
                return
            }
            if rank < bestRank {
                bestRank = rank
                best = folder
            }
        }

        // tier 0: the selection, in the order each window gave it; owners in the order they first asked
        for (ownerIndex, owner) in selectedOwners.enumerated() {
            for (i, folder) in (selected[owner] ?? []).enumerated() {
                consider(folder, settle: options.selectedSettle, rank: Double(i) + Double(ownerIndex) * 0.001)
            }
        }
        // tier 1: the rows on screen, top row first
        for (ownerIndex, owner) in paneOwners.enumerated() {
            for (i, folder) in (panes[owner]?.visible ?? []).enumerated() {
                consider(folder, settle: options.visibleSettle, rank: 1e5 + Double(i) + Double(ownerIndex) * 0.001)
            }
        }
        if best != nil || firstWalkWaiting {
            // the free walks are for the folders the user is looking at (a pane that just opened a folder registers the listing and
            // its rows in the same moment)
            return (best, wakeAt)
        }
        // tier 2: the rest of the lists, nearest to the visible rows first. Stops at the first folder that is due.
        for owner in paneOwners {
            guard var demand = panes[owner], !demand.listed.isEmpty else { continue }
            var advancing = true
            var position = demand.cursor
            while position < demand.order.count {
                let folder = demand.listed[Int(demand.order[position])]
                let at = readyAt(folder, settle: options.visibleSettle, now: now, listedSince: demand.listedSince)
                if at == .infinity {
                    // settled: nothing to do for it until something changes (the cursor may move past it)
                    if advancing { demand.cursor = position + 1 }
                    position += 1
                    continue
                }
                // not settled: the cursor stays before it, also while it is walked or wanted by a tier above
                advancing = false
                if running[folder] != nil || visibleSet.contains(folder) || selectedSet.contains(folder) {
                    position += 1
                    continue
                }
                if at > now {
                    wakeAt = min(wakeAt, at)
                    position += 1
                    continue
                }
                let rank = 1e9 + Double(position)
                if rank < bestRank {
                    bestRank = rank
                    best = folder
                }
                break
            }
            panes[owner] = demand
        }
        return (best, wakeAt)
    }

    /// Only wanted answers can be over the limit (a list of 100,000 folders sorted by Size): then pruning finds nothing to drop, and
    /// must not sort them all again after every walk.
    private var pruneAt = 0

    private mutating func prune() {
        guard results.count > max(options.maxResults, pruneAt) else { return }
        let target = options.maxResults * 8 / 10
        let oldestFirst = results.sorted { $0.value.measuredAt < $1.value.measuredAt }
        for (folder, _) in oldestFirst {
            if results.count <= target { break }
            if !isWanted(folder) && running[folder] == nil { results[folder] = nil }
        }
        pruneAt = results.count + max(1, options.maxResults / 10)
        version += 1
    }
}
