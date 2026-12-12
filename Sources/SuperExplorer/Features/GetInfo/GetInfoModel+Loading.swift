import AppKit
import SuperExplorerCore
import UniformTypeIdentifiers

// Reading the item, keeping it current, counting a folder. Everything that touches the disk runs off the main thread
// (`@concurrent`); the model only receives the answers, and drops an answer whose request has been overtaken (`generation`).

extension GetInfoModel {
    nonisolated struct Loaded: Sendable {
        var facts: GetInfoFacts?
        var comment: String
        var bookmark: Data?
        /// The volume the item is on right now (read every time: it is what tells a look-alike on another volume from ours).
        var volume: GetInfoVolume?
    }

    nonisolated struct AppsLoaded: Sendable {
        var apps: [OpenWithApp]
        var chosen: String?
    }

    // MARK: one item

    func startSingle() {
        let url = targets[0]
        watchSingle(url)
        reload(initial: true)
    }

    /// Watches the folder the item lives in (a rename, a delete and a change of the item all show there). A folder is watched
    /// below too, once its facts say so (`watchTree`).
    func watchSingle(_ url: URL) {
        let token = services.directories.watcher.watch(url.parentFolder) { [weak self] in self?.scheduleReload() }
        parentTokens.append(token)
    }

    private func watchTree(_ url: URL) {
        guard treeWatcher == nil else { return }
        treeWatcher = SearchTreeWatcher(root: url) { [weak self] in
            self?.scheduleReload()
            self?.scheduleWalk()
        }
    }

    /// An event arrived: read again once the burst is over (150 ms), never twice at the same time.
    func scheduleReload() {
        guard !reloadPending else { return }
        reloadPending = true
        let token = generation
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, self.generation == token else { return }
            self.reloadPending = false
            self.reload(initial: false)
        }
    }

    func reloadNow() { reload(initial: false) }

    private func reload(initial: Bool) {
        guard targets.count == 1 else {
            if targets.count > 1 { startSummaryRead() }
            return
        }
        reloadTask?.cancel()
        reloads += 1
        let url = targets[0]
        let token = generation
        let needsBookmark = bookmark == nil
        reloadTask = Task { [weak self] in
            let loaded = await Self.load(url, wantsBookmark: needsBookmark)
            guard let self, !Task.isCancelled, self.generation == token else { return }
            self.apply(loaded, for: url, initial: initial)
        }
    }

    @concurrent static func load(_ url: URL, wantsBookmark: Bool) async -> Loaded {
        guard let facts = GetInfoReader.read(url) else { return Loaded(facts: nil, comment: "", bookmark: nil) }
        return Loaded(
            facts: facts, comment: GetInfoComment.read(url), bookmark: wantsBookmark ? GetInfoLocator.bookmark(for: url) : nil,
            volume: GetInfoVolume.of(url))
    }

    private func apply(_ loaded: Loaded, for url: URL, initial: Bool) {
        guard targets == [url] else { return }
        guard let facts = loaded.facts else {
            itemIsMissing(url)
            return
        }
        // something is at the path, but on another volume than the window was opened on (the drive went and another one is
        // mounted in its place): that is not our item
        if let home = volume, let now = loaded.volume, now != home {
            itemIsMissing(url)
            return
        }
        let first = !hasLoaded
        hasLoaded = true
        if let bookmark = loaded.bookmark { self.bookmark = bookmark }
        if volume == nil { volume = loaded.volume }
        let changedContents = first || facts.modified != loadedModified
        loadedModified = facts.modified
        let kindChanged = self.facts?.contentType != facts.contentType || first
        self.facts = facts
        comment = loaded.comment
        if first || !isEditingName { nameDraft = facts.name }
        if first || !isEditingComment { commentDraft = loaded.comment }
        announceTitle()
        if facts.needsWalk {
            watchTree(url)
            if first { startWalk(url) }
        }
        if changedContents { loadDetails(for: facts) }
        if kindChanged || appsStale { loadApps(for: facts) }
    }

    /// The item is not at its path: moved or renamed by another app (found again by file identity), or gone.
    private func itemIsMissing(_ url: URL) {
        let token = generation
        let bookmark = self.bookmark
        let volume = self.volume
        Task { [weak self] in
            let result = await Self.locate(url, bookmark: bookmark, volume: volume)
            guard let self, self.generation == token, self.targets == [url] else { return }
            switch result {
            case .found(let found) where found.fileNormalized != url: self.retarget(to: found)
            case .found: break  // it is back (a save that replaces the file): the next event reads it
            case .gone: self.markGone()
            }
        }
    }

    @concurrent static func locate(_ url: URL, bookmark: Data?, volume: GetInfoVolume?) async -> GetInfoLocator.Result {
        GetInfoLocator.locate(url, bookmark: bookmark, volume: volume)
    }

    func markGone() {
        guard !isGone else { return }
        isGone = true
        cancelWalk()
        unwatch()
        onGone?()
    }

    // MARK: the sections' data

    /// More Info, Last opened and the preview: read again whenever the file's contents changed.
    private func loadDetails(for facts: GetInfoFacts) {
        for task in detailTasks { task.cancel() }
        detailTasks = []
        let (url, token) = (facts.url, generation)
        let (type, ext) = (facts.contentType, Kinds.ext(of: facts.name))
        detailTasks.append(
            Task { [weak self] in
                let read = await GetInfoMetadataReader.read(url: url, contentType: type, ext: ext)
                guard let self, !Task.isCancelled, self.generation == token else { return }
                self.metadata = read
                self.metadataLoaded = true
            })
        if !facts.isDirectory, !(facts.isApplication && facts.isPackage) {
            detailTasks.append(
                Task { [weak self] in
                    let thumbnail = await ThumbnailService.shared.thumbnail(for: url, size: 256, style: .content)
                    guard let self, !Task.isCancelled, self.generation == token else { return }
                    self.preview = thumbnail?.image
                })
        }
    }

    /// Its own task, not one of `detailTasks`: a file that changes while the list is read must not cancel the list for good.
    func loadApps(for facts: GetInfoFacts) {
        appsStale = false
        appsTask?.cancel()
        appsTask = nil
        guard !facts.isDirectory, !facts.isApplication, !facts.isSymlink else {
            apps = []
            return
        }
        let (url, token) = (facts.url, generation)
        appsTask = Task { [weak self] in
            let loaded = await Self.loadApps(for: url)
            guard let self, !Task.isCancelled, self.generation == token else { return }
            self.appsTask = nil
            self.apps = loaded.apps
            self.chosenAppID = loaded.chosen
        }
    }

    /// The apps LaunchServices knows for this file, the default first, and the one chosen for this file alone.
    @concurrent static func loadApps(for url: URL) async -> AppsLoaded {
        let workspace = NSWorkspace.shared
        let defaultURL = workspace.urlForApplication(toOpen: url)
        var urls = workspace.urlsForApplications(toOpen: url)
        if let defaultURL { urls.removeAll { $0.path == defaultURL.path }; urls.insert(defaultURL, at: 0) }
        var seen = Set<String>()
        var apps: [OpenWithApp] = []
        for app in urls where seen.insert(app.path).inserted {
            apps.append(makeApp(app, isDefault: app.path == defaultURL?.path))
        }
        var chosen: String?
        if let binding = GetInfoOpenWith.read(url), FileManager.default.fileExists(atPath: binding.path) {
            chosen = binding.path
            if !apps.contains(where: { $0.id == binding.path }) { apps.append(makeApp(URL(fileURLWithPath: binding.path), isDefault: false)) }
        }
        return AppsLoaded(apps: apps, chosen: chosen)
    }

    nonisolated static func makeApp(_ url: URL, isDefault: Bool) -> OpenWithApp {
        let name = FileManager.default.displayName(atPath: url.path)
        let id = Bundle(url: url)?.bundleIdentifier ?? ""
        return OpenWithApp(url: url, name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name, bundleIdentifier: id, isDefault: isDefault)
    }

    // MARK: a folder's size

    /// Counts the folder in the background: "Calculating…" with the running count, then the answer. A refresh (the folder changed
    /// while the window is open) keeps showing the last answer until the new one arrives.
    func startWalk(_ url: URL, refresh: Bool = false) {
        walkTask?.cancel()
        walks += 1
        walkSerial += 1
        let (token, serial) = (generation, walkSerial)
        isWalking = true
        walkScheduled = false
        if !refresh { sizeState = .calculating(items: 0) }
        let report = progressReporter(token: token)
        let began = Date.timeIntervalSinceReferenceDate
        walkTask = Task { [weak self] in
            let totals = await Self.walk(url, progress: report)
            // a newer count (or a cancel) took over: this answer is about a folder as it was
            guard let self, self.walkSerial == serial else { return }
            self.walkTask = nil
            self.isWalking = false
            self.lastWalkSeconds = Date.timeIntervalSinceReferenceDate - began
            guard self.generation == token else { return }
            guard let totals, !Task.isCancelled else {
                self.walksCancelled += 1
                return
            }
            self.sizeState = .done(totals)
            if self.walkPending {
                self.walkPending = false
                self.scheduleWalk()
            }
        }
    }

    /// What a walk calls (off the main thread) to say how many items it has met: the Size row shows "N items so far".
    func progressReporter(token: Int) -> @Sendable (Int) -> Void {
        { [weak self] items in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token, case .calculating = self.sizeState else { return }
                self.sizeState = .calculating(items: items)
            }
        }
    }

    /// The folder changed below: count it again — never by cancelling a count that is running (a folder that changes all the time,
    /// a build folder or `~/Library`, would then never be counted to the end), but once it is over; at the earliest 400 ms after the
    /// change and at least as long after the last count as that count took, so counting never takes more than half the time.
    func scheduleWalk() {
        guard targets.count == 1, let facts, facts.needsWalk, !isGone else { return }
        if isWalking {
            walkPending = true
            return
        }
        guard !walkScheduled else { return }
        walkScheduled = true
        let (url, token, serial) = (facts.url, generation, walkSerial)
        let delay = max(0.4, min(lastWalkSeconds, 30))
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, self.generation == token, self.walkSerial == serial, self.walkScheduled else { return }
            self.startWalk(url, refresh: true)
        }
    }

    @concurrent static func walk(_ url: URL, progress: @escaping @Sendable (Int) -> Void) async -> FolderTotals? {
        GetInfoWalkStats.shared.began()
        await GetInfoWalkStats.shared.waitWhileHeld()
        let totals = FolderSize.measure(url, isCancelled: { Task.isCancelled }, progress: { progress($0.items) })
        GetInfoWalkStats.shared.ended(cancelled: totals == nil)
        return totals
    }

    // MARK: several items

    func startSummary() {
        for url in Set(targets.prefix(64).map(\.parentFolder)).prefix(8) {
            parentTokens.append(services.directories.watcher.watch(url) { [weak self] in self?.scheduleReload() })
        }
        startSummaryRead()
    }

    /// Reads the first `summaryLimit` items and counts their folders one after the other (the sum of the walks is the total).
    func startSummaryRead() {
        reloadTask?.cancel()
        walkTask?.cancel()
        reloads += 1
        let (urls, token) = (targets, generation)
        let keepOldTotals = summary != nil
        if !keepOldTotals { sizeState = .calculating(items: 0) }
        let report = progressReporter(token: token)
        reloadTask = Task { [weak self] in
            let read = await Self.readSummary(urls)
            guard let self, !Task.isCancelled, self.generation == token else { return }
            self.hasLoaded = true
            self.summary = read.summary
            self.announceTitle()
            guard !read.folders.isEmpty else {
                self.sizeState = .done(FolderTotals())
                return
            }
            self.walks += 1
            let total = await Self.walkAll(read.folders, progress: report)
            guard self.generation == token, !Task.isCancelled else { return }
            if let total { self.sizeState = .done(total) } else { self.walksCancelled += 1 }
        }
    }

    nonisolated struct SummaryRead: Sendable {
        var summary: Summary
        var folders: [URL]
    }

    @concurrent static func readSummary(_ urls: [URL]) async -> SummaryRead {
        var summary = Summary()
        summary.count = urls.count
        summary.parent = GetInfoFormat.commonParent(of: urls)
        var kinds: [String] = []
        var folders: [URL] = []
        for url in urls.prefix(summaryLimit) {
            if Task.isCancelled { break }
            guard let facts = GetInfoReader.read(url) else { continue }
            summary.counted += 1
            kinds.append(facts.kind)
            if summary.iconURLs.count < 3 { summary.iconURLs.append(url) }
            if facts.needsWalk {
                summary.folderCount += 1
                folders.append(url)
            } else {
                summary.fileLogical += facts.logicalSize
                summary.fileAllocated += facts.allocatedSize
            }
        }
        summary.kinds = GetInfoFormat.summarizeKinds(kinds)
        return SummaryRead(summary: summary, folders: folders)
    }

    @concurrent static func walkAll(_ folders: [URL], progress: @escaping @Sendable (Int) -> Void) async -> FolderTotals? {
        GetInfoWalkStats.shared.began()
        await GetInfoWalkStats.shared.waitWhileHeld()
        let result = measureAll(folders, progress: progress)
        GetInfoWalkStats.shared.ended(cancelled: result == nil)
        return result
    }

    nonisolated private static func measureAll(_ folders: [URL], progress: @escaping @Sendable (Int) -> Void) -> FolderTotals? {
        var total = FolderTotals()
        for folder in folders {
            let base = total.items + folders.count
            guard
                let part = FolderSize.measure(
                    folder, isCancelled: { Task.isCancelled }, progress: { progress(base + $0.items) })
            else { return nil }
            total.items += part.items + 1  // the folder itself is an item of the selection's total
            total.logicalBytes += part.logicalBytes
            total.allocatedBytes += part.allocatedBytes
            total.unreadableFolders += part.unreadableFolders
        }
        total.items -= folders.count  // the selection's own folders are listed by the "N items" title, not counted inside
        return total
    }

    // MARK: a volume that goes away

    /// A drive being ejected: a count still walking it holds some of its folders open, which would make the eject fail ("in use"),
    /// so it stops at once (and starts again if the drive turns out to stay); once the drive is gone the item is read again, finds
    /// itself gone and the window closes — the Inspector goes back to the selection.
    func observeVolumes() {
        let center = NSWorkspace.shared.notificationCenter
        volumeObservers.append(
            center.addObserver(forName: NSWorkspace.willUnmountNotification, object: nil, queue: .main) { [weak self] note in
                let volume = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
                MainActor.assumeIsolated { self?.volumeWillGo(volume) }
            })
        volumeObservers.append(
            center.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] note in
                let volume = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
                MainActor.assumeIsolated { self?.volumeDidGo(volume) }
            })
    }

    /// Something this model shows lives on `volume`.
    func isOnVolume(_ volume: URL?) -> Bool {
        guard let volume, PathUtil.normalize(volume.path) != "/" else { return false }
        let root = volume.fileNormalized
        return targets.contains { $0 == root || PathUtil.isInside($0, of: root) }
    }

    func volumeWillGo(_ volume: URL?) {
        guard isOnVolume(volume), !isGone else { return }
        let wasCounting = isWalking || walkPending || walkScheduled || (isSummary && reloadTask != nil)
        guard wasCounting else { return }
        cancelWalk()
        if isSummary { reloadTask?.cancel() }
        // the eject may still fail (another app uses the drive): then the count goes on, a few seconds later
        let token = generation
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !self.isGone, self.generation == token, case .calculating = self.sizeState else { return }
            if self.isSummary {
                self.startSummaryRead()
            } else if let facts = self.facts, facts.needsWalk, !self.isWalking {
                self.startWalk(facts.url)
            }
        }
    }

    func volumeDidGo(_ volume: URL?) {
        guard isOnVolume(volume), !isGone else { return }
        reloadNow()
    }

    // MARK: this app's own file operations

    func journalDidRecord(_ entry: JournalEntry) {
        guard !targets.isEmpty, !isGone else { return }
        if targets.count == 1 {
            switch GetInfoFollow.apply(op: entry.op, items: entry.items, to: targets[0]) {
            case .unchanged: break
            case .movedTo(let new):
                // this app moved it, perhaps to another disk (a copy: a new file): the place it is in now is read anew
                bookmark = nil
                volume = nil
                retarget(to: new)
            case .gone: markGone()
            }
            return
        }
        var moved = false
        var next: [URL] = []
        for url in targets {
            switch GetInfoFollow.apply(op: entry.op, items: entry.items, to: url) {
            case .unchanged: next.append(url)
            case .movedTo(let new):
                next.append(new)
                moved = true
            case .gone: moved = true
            }
        }
        guard moved else { return }
        if next.isEmpty {
            markGone()
        } else {
            setTargets(next)
        }
    }
}
