import AppKit
import SuperExplorerCore

/// **Drag and drop, in one place (D1).** Every view that shows files — the list, the icon grid, the columns (V2), the sidebar, the
/// path bar, the tabs — turns what AppKit tells it about a drag into the same three questions, and `FileDrop` answers them:
///
/// 1. *What is being dragged?* `urls(in:)` / `facts(for:)` — the file URLs on the drag pasteboard, with who each one is looked up once
///    per drag (`DropSourceFacts`, Core). Never by comparing path strings.
/// 2. *What would a drop onto this folder do?* `decide(_:into:)` — move, copy or nothing (`DropDecision`, Core): the operation Finder
///    would choose (⌥ copies, ⌘ moves, another app's files and another disk copy), refused — no highlight, no badge — where the
///    items already are or for a folder into itself. The view returns `operation(for:)` from its `validateDrop` and AppKit draws
///    the cursor badge and the drop highlight.
/// 3. *Do it.* `perform(_:into:in:)` — `FileOperations` (never overwrites, journalled, failures as sheets), then the moved / copied
///    items are selected where that folder is on screen.
///
/// A view that DRAGS FILES OUT hands AppKit `pasteboardWriter(for:)` (a file URL, what Finder reads) and reports the session with
/// `dragBegan` / `dragEnded` — that is how a drop site that cannot see the source (the SwiftUI sidebar) still knows the drag is ours.
@MainActor
final class FileDrop {
    static let shared = FileDrop()

    private init() {}

    // MARK: our own drags

    /// The files of the drag this app started and that has not ended (nil = none, or it came from another app).
    private(set) var ownDrag: [URL]?

    /// What a source offers while the drag is inside this app, and outside it (Finder, Mail, the Desktop, the Dock). Outside, `delete` is
    /// there so the Dock's Trash takes the files.
    ///
    /// Inside, `link` is offered too although no drop here makes an alias (D2's review): the system narrows the mask to `link` while ⌃ or
    /// ⌥⌘ is held, and without `link` in it that narrowing comes to nothing — the keys would then be ignored (a ⌥⌘ drop of files MOVED
    /// them) or the mask would be empty (the ⌥⌘ group gesture never got an operation to answer). With it, ⌃ / ⌥⌘ leave `link`: D1 refuses
    /// it as it refuses a Finder alias drag, and the group gesture answers it (the alias cursor: "a reference, nothing moves").
    static let localMask: NSDragOperation = [.move, .copy, .generic, .link]
    ///
    /// Under e2e nothing outside takes a drag of ours (`[]`): a test's mouse drag starts a REAL session, which the window server then
    /// follows with the real pointer until a real button is let go — on a Mac someone is using, that release could otherwise drop the
    /// fixture into their Finder window or the Dock's Trash.
    static var outsideMask: NSDragOperation {
        AppServices.shared.environment.isE2E ? [] : [.copy, .move, .link, .generic, .delete]
    }

    /// The drag that ended a moment ago. A SwiftUI drop site (the sidebar) hears of its drop only after loading the dropped URLs, which can
    /// be later than the source's "the drag ended": those URLs are still ours then.
    private var finishedDrag: (urls: [URL], at: Date)?
    private static let graceSeconds: TimeInterval = 3

    /// The drag pasteboard's `changeCount` once our drag had written its items. Every drag that starts — in any app — clears and
    /// rewrites that system-wide pasteboard, so while it still reads this number the drag in flight is ours; once it moved, the drag
    /// is somebody else's (Finder's), whatever files it carries and however soon after ours it began.
    private var ownDragChangeCount: Int?

    /// Are `urls` what an in-app drag carries (or carried a moment ago)? For drop sites that are handed URLs and never see the source.
    /// A drag that is not provably ours is foreign — it copies — so a Finder drag of the same files right after one of ours never moves them.
    func isOwn(urls: [URL]) -> Bool {
        guard let ownDragChangeCount, dragPasteboard.changeCount == ownDragChangeCount else { return false }
        if ownDrag != nil { return true }
        guard let finishedDrag, Date().timeIntervalSince(finishedDrag.at) < Self.graceSeconds else { return false }
        let carried = Set(finishedDrag.urls.map(\.fileNormalized))
        return !urls.isEmpty && urls.allSatisfy { carried.contains($0.fileNormalized) }
    }

    /// The pasteboard item of one dragged file: its file URL (what Finder, Mail, the Desktop and the Dock read).
    func pasteboardWriter(for url: URL) -> NSPasteboardWriting { url as NSURL }

    /// A drag of `urls` starts in one of our views. `session` is AppKit's (nil from the test seam): under e2e what it carries is logged —
    /// the file URLs on its pasteboard and the pieces of its drag image — so a test can see what a real drag would carry out of the app.
    func dragBegan(_ urls: [URL], session: NSDraggingSession? = nil, view: NSView? = nil) {
        ownDrag = urls.map(\.fileNormalized)
        ownDragChangeCount = (session?.draggingPasteboard ?? dragPasteboard).changeCount
        record("began", urls: urls)
        log[log.count - 1]["changeCount"] = ownDragChangeCount
        if let session, AppServices.shared.environment.isE2E {
            let carried = self.urls(in: session.draggingPasteboard)
            log[log.count - 1]["pasteboard"] = carried.map(\.path)
            log[log.count - 1]["image"] = DragImageProbe.describe(session, in: view)
        }
    }

    /// The drag ended with `operation` (`[]` = nobody took it). Dropped on the Dock's Trash the system says `delete`: it moves the files
    /// itself, and if it did not (the items are still where they were a moment later) they go to the Trash the way ⌘⌫ sends them.
    func dragEnded(operation: NSDragOperation, in window: WindowContext?) {
        let urls = ownDrag ?? []
        ownDrag = nil
        if !urls.isEmpty { finishedDrag = (urls, Date()) }
        record("ended", urls: urls, operation: operation)
        log[log.count - 1]["changeCount"] = dragPasteboard.changeCount
        guard operation.contains(.delete), !urls.isEmpty else { return }
        Task { [weak window] in
            try? await Task.sleep(for: .milliseconds(400))
            let remaining = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
            guard !remaining.isEmpty else { return }
            DropPerformer.trash(remaining, window: window)
        }
    }

    // MARK: reading a drag

    /// The drag pasteboard (a test swaps in a private one while its fake drag is in flight).
    var dragPasteboardOverride: NSPasteboard?
    var dragPasteboard: NSPasteboard { dragPasteboardOverride ?? NSPasteboard(name: .drag) }

    private var currentDragCache: (board: NSPasteboard.Name, changeCount: Int, urls: [URL], facts: DropSourceFacts)?

    /// The drag in flight (its file URLs and who they are), for the SwiftUI drop sites, which are not handed an `NSDraggingInfo` while the
    /// pointer moves. Read once per drag (the pasteboard's `changeCount` moves with every new drag): a SwiftUI row is asked on every
    /// pointer move, and a drag of 1,000 files must not read the pasteboard and `lstat` every item each time.
    func currentDrag() -> (urls: [URL], facts: DropSourceFacts) {  // (internal: G1's drop sites read the drag in flight too)
        let board = dragPasteboard
        let count = board.changeCount
        if let cached = currentDragCache, cached.board == board.name, cached.changeCount == count { return (cached.urls, cached.facts) }
        let urls = urls(in: board)
        let facts = DropSourceFacts(urls: urls)
        currentDragCache = (board.name, count, urls, facts)
        return (urls, facts)
    }

    /// The decision for the drag in flight onto `folder`, for a drop site that cannot see it (a SwiftUI sidebar row).
    func decideCurrentDrag(into folder: URL) -> DropDecision {
        let drag = currentDrag()
        return DropDecision.decide(facts: drag.facts, into: folder, offered: offeredOperations(from: nil), isOwnDrag: isOwn(urls: drag.urls))
    }

    /// May the drag in flight spring `folder` open? (`canSpring(_:into:)` for a drop site that cannot see the drag.)
    func canSpringCurrentDrag(into folder: URL) -> Bool {
        let drag = currentDrag()
        guard !drag.urls.isEmpty else { return false }
        let refusal = drag.facts.resolve(into: folder).refusal
        return refusal == nil || refusal == .alreadyThere
    }

    /// The file URLs on a pasteboard, normalised, in order.
    func urls(in pasteboard: NSPasteboard) -> [URL] {
        let found = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return found.map(\.fileNormalized)
    }

    private var cachedSequence: Int?
    private var cachedFacts: DropSourceFacts?

    /// Who is being dragged — looked up once per drag (`draggingSequenceNumber`), however many folders it passes over.
    func facts(for info: NSDraggingInfo) -> DropSourceFacts {
        let sequence = info.draggingSequenceNumber
        if sequence == cachedSequence, let cachedFacts { return cachedFacts }
        let facts = DropSourceFacts(urls: urls(in: info.draggingPasteboard))
        cachedSequence = sequence
        cachedFacts = facts
        return facts
    }

    /// Did this drag start in this app? A source in the same process hands itself over (`draggingSource`); the SwiftUI sidebar hides
    /// it, so the drag we are tracking counts too.
    func isOwn(_ info: NSDraggingInfo) -> Bool { info.draggingSource != nil }

    // MARK: modifier keys

    /// The modifier keys right now (a test sets `modifierOverride`: an e2e app cannot press keys during a drag it cannot start).
    var modifiers: NSEvent.ModifierFlags {
        (modifierOverride ?? NSEvent.modifierFlags).intersection([.shift, .command, .option, .control])
    }
    var modifierOverride: NSEvent.ModifierFlags?
    /// What the destination last answered to a fake drag (`DragDropE2E`): a refused drag is never dropped.
    var lastE2EAnswer: NSDragOperation = []

    /// What the source offers, as the destination sees it: the source's own mask, narrowed the way the system narrows it while a key is
    /// held — only for places that cannot read it from `NSDraggingInfo` (the SwiftUI sidebar).
    ///
    /// **⌥⌘ is always `link`** (Finder's alias chord; the system narrows to it too), whatever the mask says: no drop of this app makes an
    /// alias, so every move / copy refuses it — a ⌥⌘ drop never moves or copies a file, wherever it lands. (The one thing ⌥⌘ does is
    /// D2's group gesture on a folder, which is a reference and is asked before this.)
    func offeredOperations(from info: NSDraggingInfo?) -> DragOperations {
        let flags = modifiers
        if flags.contains(.option) && flags.contains(.command) { return .link }
        if let info { return DragOperations(rawValue: UInt(info.draggingSourceOperationMask.rawValue)) }
        if flags.contains(.option) { return .copy }
        if flags.contains(.command) { return .generic }
        if flags.contains(.control) { return .link }
        return .everything
    }

    // MARK: deciding

    /// What dropping the dragged items onto `folder` would do (`info` = the drag an AppKit view was told about; `nil` = a SwiftUI drop
    /// site that was handed only the URLs: `urls` are then what is dragged).
    func decide(_ info: NSDraggingInfo, into folder: URL) -> DropDecision {
        DropDecision.decide(
            facts: facts(for: info), into: folder, offered: offeredOperations(from: info), isOwnDrag: isOwn(info))
    }

    /// The decision for a drop that is only known by its URLs (the sidebar's rows, the path bar's crumbs).
    func decide(urls: [URL], into folder: URL, offered: DragOperations? = nil) -> DropDecision {
        DropDecision.decide(
            facts: DropSourceFacts(urls: urls), into: folder, offered: offered ?? offeredOperations(from: nil), isOwnDrag: isOwn(urls: urls))
    }

    /// May the drag spring `folder` open? Yes unless that folder is one of the dragged items or holds one (it could not take the drop
    /// anyway and opening it would open the very thing being carried) or is no folder. A folder the items are in already may still spring:
    /// the drag may be on its way deeper.
    func canSpring(_ info: NSDraggingInfo, into folder: URL) -> Bool {
        let refusal = facts(for: info).resolve(into: folder).refusal
        return refusal == nil || refusal == .alreadyThere
    }

    /// A folder opened because the drag rested on it (the log, for tests).
    func springOpened(_ folder: URL) { record("spring", urls: [folder], folder: folder) }

    /// What `validateDrop` / `draggingUpdated` hands back for a decision: the cursor's badge. A refused drop is `[]` (no highlight).
    func operation(for decision: DropDecision) -> NSDragOperation {
        guard case .accept(_, let choice) = decision else { return [] }
        return choice.mode == .copy ? .copy : .move
    }

    // MARK: doing it

    /// Carry a decision out into `folder`. Returns whether anything was started.
    @discardableResult
    func perform(_ decision: DropDecision, into folder: URL, in window: WindowContext) -> Bool {
        guard case .accept(let items, let choice) = decision else { return false }
        record("drop", urls: items, folder: folder, choice: choice)
        DropPerformer.perform(items, mode: choice.mode, into: folder, window: window)
        return true
    }

    // MARK: what a test may look at

    /// What the drag and drop code did, newest last (`features.dragdrop.log`).
    private(set) var log: [[String: Any]] = []

    func record(_ what: String, urls: [URL], folder: URL? = nil, choice: DropChoice? = nil, operation: NSDragOperation? = nil) {
        var entry: [String: Any] = ["event": what, "items": urls.map(\.path)]
        if let folder { entry["folder"] = folder.path }
        if let choice {
            entry["mode"] = choice.mode == .copy ? "copy" : "move"
            entry["reason"] = choice.reason.map(Self.name) ?? ""
        }
        if let operation { entry["operation"] = Self.name(operation) }
        log.append(entry)
        if log.count > 50 { log.removeFirst(log.count - 50) }
    }

    static func name(_ reason: DropReason) -> String {
        switch reason {
        case .option: return "option"
        case .command: return "command"
        case .foreign: return "foreign"
        case .otherVolume: return "otherVolume"
        }
    }

    static func name(_ operation: NSDragOperation) -> String {
        if operation.isEmpty { return "none" }
        var parts: [String] = []
        if operation.contains(.copy) { parts.append("copy") }
        if operation.contains(.move) { parts.append("move") }
        if operation.contains(.link) { parts.append("link") }
        if operation.contains(.generic) { parts.append("generic") }
        if operation.contains(.delete) { parts.append("delete") }
        return parts.joined(separator: "+")
    }
}

// MARK: - doing the work

/// Runs a drop: `FileOperations` off the main thread (never overwrites; a move to another disk copies, verifies, then removes the
/// original), the journal, failures as a sheet, then the landed items are selected in every pane that shows the folder.
///
/// This is the ONE place a drop copies bytes — and the only line is `ops.paste`, run as a **transfer** (TR1) exactly like
/// `FileOpsRunner.paste`: the toolbar's progress ring and its row with Cancel, turns with every other transfer that touches the same
/// folders, the quit's clean cancel. A cancelled drop keeps what finished (journaled) and removes the item in progress.
@MainActor
enum DropPerformer {
    static func perform(_ items: [URL], mode: DropMode, into folder: URL, window: WindowContext?) {
        let journal = AppServices.shared.journal
        let target = folder.fileNormalized
        let pasteMode: PasteMode = mode == .copy ? .copy : .move
        // `begin` at the drop, synchronously: transfers keep the order of the user's actions
        let center = TransferCenter.shared
        let transfer = center.begin(kind: pasteMode == .move ? .move : .copy, sources: items, destination: target, window: window?.window)
        Task {
            let result = await center.run(
                transfer, sources: items, mode: pasteMode,
                work: { ops, tracker in ops.paste(items, into: target, mode: pasteMode, transfer: tracker) },
                finished: { result in
                    // before the next transfer in these folders starts: the journal keeps their order
                    journal.record(.copy, items: result.copied)
                    journal.record(.move, items: result.moved)
                })
            FileOpAlerts.shared.showFailures(result.failures, action: mode == .copy ? .paste : .move, on: window?.window)
            await select(result.landed, in: target)
        }
    }

    /// Items that were dragged onto the Dock's Trash and are still there: the Trash, as ⌘⌫ does it.
    static func trash(_ items: [URL], window: WindowContext?) {
        let ops = AppServices.shared.fileOperations
        let journal = AppServices.shared.journal
        Task {
            let result = await Task.detached { ops.trash(items) }.value
            journal.record(.trash, items: result.items)
            if !result.items.isEmpty { TrashSound.shared.play() }
            FileOpAlerts.shared.showFailures(result.failures, action: .trash, on: window?.window)
        }
    }

    /// Once the folder's listing shows them, select the new items in every pane (of every window) that is looking at the folder.
    private static func select(_ landed: [URL], in folder: URL) async {
        guard !landed.isEmpty else { return }
        let showing = AppServices.shared.windows.controllers.filter { controller in
            controller.context.model.state.tabs.contains { $0.panes.contains { $0.path == folder } }
        }
        guard !showing.isEmpty else { return }
        await ListingWaiter.wait(for: landed, in: folder)
        for controller in showing {
            let model = controller.context.model
            for pane in model.state.tabs.flatMap(\.panes) where pane.path == folder { model.setSelection(pane.id, landed) }
        }
    }
}
