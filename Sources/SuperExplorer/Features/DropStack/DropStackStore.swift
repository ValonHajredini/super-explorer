import AppKit
import Observation
import SuperExplorerCore

/// **The Drop Stack's one state (DS1)** — one stack for the whole app, so every window and tab shows the same one. The paths live in
/// settings namespace `dropstack` (`DropStackFile`); the rules are `DropStack` (Core). The stack holds REFERENCES: collecting never
/// touches a file, only "Move all to…" / "Copy all to…" and dragging the stack out do.
///
/// **Staying correct.** An item is a path, and paths change under the stack:
/// - *inside the app* a move, rename or trash is known from the `FileJournal` the moment it happened (the item follows, or leaves when it
///   went to the Trash), through U1's `FollowMoves` (`followJournalMoves` / `followTrashed`, an undo's replay included);
/// - *outside the app* each source folder is watched (FSEvents, a watcher of its own — the panes' count is untouched), and the items are
///   looked at again when the app comes forward and when a disk comes or goes;
/// - an item that is **gone** is dimmed with "Missing" for a moment and then dropped from the stack, with a line that says so (the
///   moment is there so a file that is being replaced, saved by an editor or moved back is not lost); an item on a disk that is **not
///   connected** only looks gone — it stays, dimmed, until the disk returns; an item the app is not allowed to look at is kept.
@MainActor
@Observable
final class DropStackStore {
    static let shared = DropStackStore()

    /// What is known of one item, read off the main thread.
    struct Probe: Sendable {
        var entry: FileEntry?
        var facts: DropStackFacts
        var status: DropStackCheck.Status
    }

    /// The card's status line: what the last action did, or why something stayed.
    struct Notice: Equatable {
        let id: Int
        let text: String
        let isProblem: Bool
    }

    private(set) var stack = DropStack()
    private(set) var probes: [String: Probe] = [:]
    /// Why an item stayed after a transfer, in plain words, by path.
    private(set) var reasons: [String: String] = [:]
    private(set) var notice: Notice?
    /// A move or copy of the whole stack is running.
    private(set) var busy = false
    private(set) var keepAfterMove = false
    private(set) var expanded = true
    /// `dropstack.json` was written (the test state reports it).
    private(set) var hasSavedFile = false
    /// How many look-ups of the items ran (a quiet app looks nothing up).
    private(set) var checkCount = 0
    /// Items that did not fit (`DropStack.maxItems`) the last time something was added.
    private(set) var leftOut = 0

    @ObservationIgnored private var started = false
    @ObservationIgnored private var noticeCounter = 0
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    @ObservationIgnored private var checkGeneration = 0
    /// When an item was first seen missing (by `DropStack.key`), and the moment it is let go.
    @ObservationIgnored private var missingSince: [String: Date] = [:]
    @ObservationIgnored private var vanishTask: Task<Void, Never>?
    @ObservationIgnored private let watcher = DirectoryWatcher()
    @ObservationIgnored private var watches: [String: DirectoryWatcher.Token] = [:]
    /// The most source folders watched at once; items from further folders are still looked at when the app comes forward.
    @ObservationIgnored static let maxWatchedFolders = 24
    /// The drag of the whole stack that is in flight, or that ended a moment ago with a move (see `consumeStackDrag`).
    @ObservationIgnored private var stackDrag: DropStackDrag?
    /// The stack's own transfer is journaling what it did: the journal's follow-up is ours to apply, item by item.
    @ObservationIgnored private var recordingOwnOutcome = false

    private init() {}

    // MARK: start

    /// Load the saved stack and start following the disk. Idempotent; called once at launch by `DropStackFeature`.
    func start() {
        guard !started else { return }
        started = true
        let file: DropStackFile? = AppServices.shared.settings.get("dropstack")
        stack = DropStack(restoring: file)
        keepAfterMove = file?.keepAfterMove ?? false
        expanded = file?.expanded ?? true
        hasSavedFile = file != nil
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in DropStackStore.shared.scheduleCheck(after: 0) }
        }
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in DropStackStore.shared.scheduleCheck(after: 300) }
            }
        }
        syncWatches()
        scheduleCheck(after: 0)
    }

    // MARK: asking

    var isEmpty: Bool { stack.isEmpty }
    var count: Int { stack.count }
    var paths: [String] { stack.paths }

    var summary: DropStackSummary { DropStackSummary(paths: stack.paths, facts: probes.mapValues(\.facts)) }

    func status(of path: String) -> DropStackCheck.Status { probes[path]?.status ?? .present }

    /// The items a transfer or a drag can hand over: not missing, not on a disk that is away (nothing known yet counts as there).
    var available: [String] { stack.paths.filter { status(of: $0) == .present } }

    /// The top-most available items — what is moved, copied or dragged (an item inside another travels with it).
    var roots: [String] { DropStackOutcome.roots(of: available) }

    func contains(_ url: URL) -> Bool { stack.contains(url.path) }

    // MARK: changing

    /// Collect `urls` (references only: nothing is moved or copied). Returns the paths that were new.
    @discardableResult
    func add(_ urls: [URL]) -> [String] {
        var next = stack
        let result = next.add(urls.map(\.path))
        leftOut = result.leftOut
        guard !result.added.isEmpty else {
            if !urls.isEmpty, result.leftOut == 0 { post(String(localized: "Already in the Drop Stack."), isProblem: false) }
            if result.leftOut > 0 { post(Self.fullText(leftOut: result.leftOut), isProblem: true) }
            return []
        }
        stack = next
        var text = result.added.count == 1
            ? String(localized: "Added “\(((result.added[0]) as NSString).lastPathComponent)” to the Drop Stack.")
            : String(localized: "Added \(Formatting.itemCount(result.added.count)) to the Drop Stack.")
        if result.leftOut > 0 { text += " " + Self.fullText(leftOut: result.leftOut) }
        post(text, isProblem: result.leftOut > 0)
        changed()
        return result.added
    }

    private static func fullText(leftOut: Int) -> String {
        String(localized: "The Drop Stack holds \(DropStack.maxItems) items at most; \(Formatting.itemCount(leftOut)) did not fit.")
    }

    func remove(_ path: String) {
        var next = stack
        guard next.remove(path) else { return }
        stack = next
        reasons[path] = nil
        changed()
    }

    func clear() {
        var next = stack
        guard next.clear() else { return }
        stack = next
        reasons = [:]
        notice = nil
        changed()
    }

    func setKeepAfterMove(_ keep: Bool) {
        guard keep != keepAfterMove else { return }
        keepAfterMove = keep
        save()
    }

    func setExpanded(_ open: Bool) {
        guard open != expanded else { return }
        expanded = open
        save()
    }

    // MARK: following moves

    /// U1's `FollowMoves` ("dropstack", registered in `DropStackFeature`): a move or rename made in the app — an undo's too — carries every
    /// item under it. The stack transfer's own two entries are skipped (it applies its own outcome, item by item).
    func followJournalMoves(_ moves: [PathMove]) {
        guard !recordingOwnOutcome, !isEmpty, !moves.isEmpty else { return }  // an empty stack has nothing to follow (a move of 10,000 files costs it nothing)
        let pairs = moves.map { (from: $0.from.path, to: $0.to.path) }
        // the entry being announced is the journal's last one (it is recorded, then announced, on the main thread): only a real move —
        // not a rename, not an undo's replay — can be the drop of the stack's own drag
        if let entry = AppServices.shared.journal.last, entry.op == .move, !entry.isReplay, PathRebase.moves(of: entry) == moves,
            consumeStackDrag(pairs)
        {
            return
        }
        followMoves(pairs)
    }

    /// U1's `FollowMoves`: items went to the Trash (`trashed` = where they were) — the stack lets go of them and of whatever was inside.
    func followTrashed(_ trashed: [URL]) {
        guard !recordingOwnOutcome, !isEmpty else { return }
        var next = stack
        if next.forget(subtreesOf: trashed.map(\.path)) {
            stack = next
            changed()
        }
    }

    /// Files went `from` → `to`: the items under them follow.
    func followMoves(_ moves: [(from: String, to: String)]) {
        var next = stack
        guard next.rebase(moves) else { return }
        stack = next
        changed()
    }

    // MARK: dragging the stack out

    /// The drag of the whole stack started: `urls` are what it carries, `changeCount` the drag pasteboard's once the session wrote it.
    func stackDragBegan(_ urls: [URL], changeCount: Int) {
        stackDrag = DropStackDrag(carrying: urls.map(\.path), changeCount: changeCount, transfersRunning: Self.runningTransfers)
    }

    /// The transfers (TR1) running now: only one begun since the stack drag began can be its drop's.
    private static var runningTransfers: Set<UUID> { Set(TransferCenter.shared.transfers.map(\.id)) }

    /// AppKit says how the drag ended. Only a drop that MOVED can have moved the items (`DropStackDrag`): after a cancelled drag, a copy, a
    /// link or the Dock's Trash (that one comes back as a trash entry) a later move of the same files is never taken for the stack's drop.
    func stackDragEnded(operation: NSDragOperation) {
        guard var drag = stackDrag else { return }
        let ended = Date()
        guard drag.ended(moved: !operation.isDisjoint(with: [.move, .generic]), at: ended) else {
            stackDrag = nil
            return
        }
        stackDrag = drag
        // the drop's journal entry is recorded once the destination's transfer is done: a moment after the drag ended, or as long as a
        // big transfer takes — the drop's own, never one that was running before or began after (`DropStackDrag.dropTransferRunning`)
        Task {
            try? await Task.sleep(for: .seconds(DropStackDrag.graceSeconds))
            guard stackDrag?.endedAt == ended else { return }
            stackDrag?.closeGrace(running: Self.runningTransfers)
            while stackDrag?.endedAt == ended, stackDrag?.dropTransferRunning(among: Self.runningTransfers) == true {
                try? await Task.sleep(for: .seconds(1))
            }
            if stackDrag?.endedAt == ended { stackDrag = nil }
        }
    }

    /// Is a move of `moves` the drop of the stack drag? (`DropStackDrag.judge`: in flight, or ended a moment ago with a move — in both
    /// cases only while no other drag has begun since, in any app — and only for files the drag carried.)
    private func isStackDrop(_ moves: [(from: String, to: String)]) -> Bool {
        guard let drag = stackDrag else { return false }
        let verdict = drag.judge(
            froms: moves.map(\.from), now: Date(), changeCount: NSPasteboard(name: .drag).changeCount,
            transferRunning: drag.dropTransferRunning(among: Self.runningTransfers))
        switch verdict {
        case .ours: return true
        case .notOurs: return false
        case .expired:
            stackDrag = nil
            return false
        }
    }

    /// A move that took (some of) the items of the stack drag to a folder: with "Keep the stack after moving" the items follow, without it
    /// they leave the stack — the same answer "Move all to…" gives. One drop, one match.
    private func consumeStackDrag(_ moves: [(from: String, to: String)]) -> Bool {
        guard isStackDrop(moves) else { return false }
        stackDrag = nil
        var next = stack
        if keepAfterMove {
            _ = next.rebase(moves)
        } else {
            _ = next.forget(subtreesOf: moves.map(\.from))
        }
        let folder = Self.name(of: URL(fileURLWithPath: (moves[0].to as NSString).deletingLastPathComponent))
        let moved = Formatting.itemCount(moves.count)
        post(String(localized: "Moved \(moved) to \(folder)."), isProblem: false)
        if next != stack {
            stack = next
            changed()
        }
        return true
    }

    // MARK: moving and copying the whole stack

    /// Hand the available items to `FileOperations` as a transfer (never overwrites; progress and Cancel in the toolbar; journaled, so ⌘Z
    /// undoes it) and apply the outcome to the stack. A copy never changes the stack. A move empties it unless "Keep the stack after moving"
    /// is on, then the items follow to their new place. An item that failed stays, with the reason on its row; one a cancel never reached
    /// stays too, without one.
    func transfer(_ mode: DropStackMode, into folder: URL, window: WindowContext?) async {
        guard !busy else { return }
        let attempted = available
        let away = stack.count - attempted.count
        guard !attempted.isEmpty else {
            post(String(localized: "Nothing in the Drop Stack can be \(mode == .move ? "moved" : "copied") right now."), isProblem: true)
            return
        }
        let roots = DropStackOutcome.roots(of: attempted)
        let sources = roots.map { URL(fileURLWithPath: $0) }
        let target = folder.fileNormalized
        let journal = AppServices.shared.journal
        let fileMode: PasteMode = mode == .copy ? .copy : .move
        // a transfer like every paste (TR1): the toolbar's ring and row with Cancel, turns with other transfers in the same folders, the
        // quit cancels it cleanly; `begin` is synchronous so transfers keep the order of the user's actions
        let center = TransferCenter.shared
        let transfer = center.begin(kind: fileMode == .move ? .move : .copy, sources: sources, destination: target, window: window?.window)
        busy = true
        reasons = [:]
        // the card says what is running for as long as it runs (a big move takes a while; the transfer's own progress is elsewhere)
        let what = Formatting.itemCount(roots.count)
        let place = Self.name(of: target)
        post(mode == .move ? String(localized: "Moving \(what) to “\(place)”…") : String(localized: "Copying \(what) to “\(place)”…"), isProblem: false, sticky: true)
        var arrived: [String] = []
        await center.run(
            transfer, sources: sources, mode: fileMode,
            work: { ops, tracker in ops.paste(sources, into: target, mode: fileMode, transfer: tracker) },
            finished: { result in
                // before the next transfer in these folders starts: the journal keeps their order. The follow-up of these two entries is
                // ours to apply, item by item (any other entry meanwhile — a rename, a trash of an item added since — is followed)
                recordingOwnOutcome = true
                journal.record(.copy, items: result.copied)
                journal.record(.move, items: result.moved)
                recordingOwnOutcome = false
                // …and the stack says what the disk says in the same turn, saved: a quit that cancelled this transfer goes on the moment
                // it is over, and the next launch must not find moved items at their old place
                let outcome = DropStackOutcome(stack: attempted, result: result)
                var next = stack
                _ = next.replace(with: outcome.updated(stack: stack.paths, mode: mode, keep: keepAfterMove))
                for failure in outcome.failures { reasons[failure.path] = failure.sentence }
                stack = next
                busy = false
                var text = outcome.message(mode: mode, destination: place)
                if away > 0 {
                    text += " " + (away == 1 ? String(localized: "1 item was left out: it is not available.") : String(localized: "\(away) items were left out: they are not available."))
                }
                post(text, isProblem: outcome.failedCount > 0 || away > 0)
                changed()
                arrived = outcome.arrivedPaths
            })
        await Self.select(arrived.map { URL(fileURLWithPath: $0) }, in: target)
    }

    private static func name(of folder: URL) -> String {
        let name = FileManager.default.displayName(atPath: folder.path)
        return name.isEmpty ? folder.lastPathComponent : name
    }

    /// Once the folder's listing shows them, select the new items in every pane (of every window) that is looking at the folder.
    private static func select(_ landed: [URL], in folder: URL) async {
        guard !landed.isEmpty else { return }
        let showing = AppServices.shared.windows.controllers.filter { controller in
            controller.context.model.state.tabs.contains { $0.panes.contains { $0.path == folder } }
        }
        guard !showing.isEmpty else { return }
        // a landed item inside a moved folder is not a direct child of the folder: wait for the ones that are
        let direct = landed.filter { $0.deletingLastPathComponent().fileNormalized == folder }
        await ListingWaiter.wait(for: direct, in: folder)
        for controller in showing {
            let model = controller.context.model
            for pane in model.state.tabs.flatMap(\.panes) where pane.path == folder { model.setSelection(pane.id, direct) }
        }
    }

    // MARK: keeping the stack true

    /// Something about the stack changed: save it, watch the right folders and look the items up again.
    private func changed() {
        save()
        syncWatches()
        scheduleCheck(after: 0)
    }

    private func save() {
        var file = stack.file
        file.keepAfterMove = keepAfterMove
        file.expanded = expanded
        do {
            try AppServices.shared.settings.set("dropstack", file)
            hasSavedFile = true
        } catch {
            NSLog("dropstack: could not save: \(error)")
        }
    }

    /// Watch the folders the items come from (each once, at most `maxWatchedFolders`), and let go of the ones nothing needs now.
    private func syncWatches() {
        let wanted = stack.watchedFolders(limit: Self.maxWatchedFolders)
        let keys = Dictionary(wanted.map { (DropStack.key($0), $0) }, uniquingKeysWith: { first, _ in first })
        for key in watches.keys where keys[key] == nil {
            watches[key]?.cancel()
            watches[key] = nil
        }
        for (key, folder) in keys where watches[key] == nil {
            watches[key] = watcher.watch(URL(fileURLWithPath: folder)) { [weak self] in self?.scheduleCheck(after: 300) }
        }
    }

    /// How many source folders are watched (the test state reports it).
    var watchedFolderCount: Int { watches.count }

    func scheduleCheck(after milliseconds: Int) {
        checkTask?.cancel()
        checkTask = Task { [weak self] in
            if milliseconds > 0 { try? await Task.sleep(for: .milliseconds(milliseconds)) }
            guard !Task.isCancelled else { return }
            await self?.runCheck()
        }
    }

    /// Look every item up again (off the main thread) and fold in what the disk says.
    func runCheck() async {
        guard !busy else { return }
        let paths = stack.paths
        checkGeneration += 1
        let generation = checkGeneration
        let found = await Task.detached(priority: .utility) { Self.probe(paths) }.value
        guard generation == checkGeneration, !busy else { return }
        checkCount += 1
        apply(found)
    }

    private func apply(_ found: [String: Probe]) {
        let current = Set(stack.paths)
        var next: [String: Probe] = [:]
        for path in current { next[path] = found[path] ?? probes[path] }
        probes = next
        reasons = reasons.filter { current.contains($0.key) }
        var anyMissing = false
        for path in current {
            let key = DropStack.key(path)
            if found[path]?.status == .missing {
                anyMissing = true
                if missingSince[key] == nil { missingSince[key] = Date() }
            } else if found[path] != nil {
                missingSince[key] = nil
            }
        }
        let keys = Set(current.map(DropStack.key))
        missingSince = missingSince.filter { keys.contains($0.key) }
        if anyMissing, vanishTask == nil { scheduleVanish() }
    }

    /// How long an item that is gone stays on the card, dimmed and marked "Missing", before it is let go (`SE_DROPSTACK_LINGER_MS` shortens
    /// or stretches it for tests, `SE_E2E=1` only).
    static var lingerSeconds: Double {
        if AppServices.shared.environment.isE2E, let raw = ProcessInfo.processInfo.environment["SE_DROPSTACK_LINGER_MS"], let ms = Double(raw) {
            return ms / 1000
        }
        return 1.8
    }

    /// Is the item still marked missing? (for the card: it dims and says so)
    func isVanishing(_ path: String) -> Bool { missingSince[DropStack.key(path)] != nil && status(of: path) == .missing }

    private func scheduleVanish() {
        vanishTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.lingerSeconds))
            guard !Task.isCancelled else { return }
            await self?.finishVanishing()
        }
    }

    /// A move the app is making says where its items went only once ALL of it is done (the journal entry is recorded when the transfer
    /// ends). Across disks every item is copied and its original removed, one after the other — so the first items are gone from their
    /// old place for as long as the rest takes, which is far longer than the linger. They are not deleted, they are moving, and
    /// `followJournalMoves` is about to say where to: nothing is let go while a move (TR1), or an undo (which moves too), is at work.
    private var aMoveIsAtWork: Bool {
        TransferCenter.shared.transfers.contains { $0.kind == .move } || FileUndo.shared.isBusy
    }

    /// Not now (`aMoveIsAtWork`): look again in a moment — by then the move has said where the items are (they follow, and are no longer
    /// missing), or they really are gone.
    private func holdVanishing() {
        if vanishTask == nil, stack.paths.contains(where: { isVanishing($0) }) { scheduleVanish() }
    }

    /// The linger is over: look once more, and let go of what is still gone.
    private func finishVanishing() async {
        vanishTask = nil
        guard !aMoveIsAtWork else { return holdVanishing() }
        let now = Date()
        let due = stack.paths.filter { path in
            guard isVanishing(path), let since = missingSince[DropStack.key(path)] else { return false }
            return now.timeIntervalSince(since) >= Self.lingerSeconds - 0.05
        }
        guard !due.isEmpty else {
            if stack.paths.contains(where: { isVanishing($0) }) { scheduleVanish() }
            return
        }
        let fresh = await Task.detached(priority: .utility) { Self.probe(due) }.value
        apply(fresh)
        // a move that began while this looked may be what took them
        guard !aMoveIsAtWork else { return holdVanishing() }
        let gone = due.filter { fresh[$0]?.status == .missing }
        var next = stack
        let before = next.count
        for path in gone { _ = next.remove(path) }
        if next.count < before {
            stack = next
            for path in gone { reasons[path] = nil }
            let text =
                gone.count == 1
                ? String(localized: "“\((gone[0] as NSString).lastPathComponent)” is not there any more and left the Drop Stack.")
                : String(localized: "\(Formatting.itemCount(gone.count)) are not there any more and left the Drop Stack.")
            post(text, isProblem: true)
            changed()
        }
        if vanishTask == nil, stack.paths.contains(where: { isVanishing($0) }) { scheduleVanish() }
    }

    /// `lstat` every path, read what the card shows (icon source, size, folder or not). Pure file-system work: off the main thread.
    nonisolated static func probe(_ paths: [String]) -> [String: Probe] {
        var out: [String: Probe] = [:]
        var mounted: [String: Bool] = [:]
        for path in paths {
            var info = stat()
            let error: Int32? = lstat(path, &info) == 0 ? nil : errno
            var volumeMounted = true
            if let root = DropStackCheck.volumeRoot(of: path) {
                if let known = mounted[root] {
                    volumeMounted = known
                } else {
                    volumeMounted = DropStackCheck.isMountPoint(root)
                    mounted[root] = volumeMounted
                }
            }
            let status = DropStackCheck.status(errorNumber: error, volumeMounted: volumeMounted)
            var entry: FileEntry?
            var facts = DropStackFacts(isDirectoryOnDisk: false, size: nil)
            if error == nil, let found = DirectoryLister.entry(for: URL(fileURLWithPath: path)) {
                entry = found
                facts = DropStackFacts(isDirectoryOnDisk: found.isDirectoryOnDisk, size: found.size)
            }
            out[path] = Probe(entry: entry, facts: facts, status: status)
        }
        return out
    }

    // MARK: the status line

    /// `sticky` = stays until the next notice replaces it (what a running transfer says).
    func post(_ text: String, isProblem: Bool, sticky: Bool = false) {
        noticeCounter += 1
        let mine = noticeCounter
        notice = Notice(id: mine, text: text, isProblem: isProblem)
        guard !sticky else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(isProblem ? 14 : 7))
            guard let self, self.notice?.id == mine else { return }
            self.notice = nil
        }
    }

    func dismissNotice() { notice = nil }
}
