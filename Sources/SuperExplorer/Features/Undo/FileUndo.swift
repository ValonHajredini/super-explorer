import AppKit
import SuperExplorerCore

/// One undo history for the whole app (U1): every file operation — copy, move, rename, new folder / file, duplicate, trash — registers
/// its undo on ONE `UndoManager`, shared by every window, so Edit ▸ Undo / Redo (⌘Z / ⇧⌘Z) say what they would do ("Undo Move of 3
/// Items") and dim themselves when there is nothing. A window answers `undo:` / `redo:` from it (`BrowserWindow`, see
/// `BrowserWindow+Undo`) — except while a text field has the keyboard: typing keeps its own undo, as in Finder.
///
/// How it fits `UndoManager`:
/// - The manager does NOT retain its target and the handler is called synchronously, but the work (identity and stamp checks, the
///   Trash, Finder) must not block the main thread. So the handler registers the inverse action at once (that is what makes Redo
///   appear) and runs the work in a task; the result decides what the stacks should look like:
///   done → as registered; **stale** (every item gone, replaced or changed: it can never apply) → the entry is dropped from both
///   stacks (`removeAllActions(withTarget:)`); **refused but may pass** (a taken name, a missing folder, a closed Trash) → the entry
///   goes back to where it was by running the registered inverse once more, in "flip" mode, which re-registers without doing any work.
/// - While a step runs, undo and redo are dimmed (`isBusy`), so a second ⌘Z cannot race the first.
/// - History: the last `UndoManager.levelsOfUndo` = 50 operations, in memory only.
/// - An undo or redo is itself recorded in the `FileJournal` as a REPLAY (`isReplay: true`): follow-moves and the lists see it, undo does not.
@MainActor
final class FileUndo {
    static let shared = FileUndo()

    /// The history's size (Hap's `MAX_HISTORY`).
    static let levels = 50

    let manager = UndoManager()
    /// A step is running (its work is off the main thread): Undo and Redo are dimmed until it ends.
    private(set) var isBusy = false
    /// Counts registrations of NEW operations: a new operation clears the redo stack, which a pending "flip" must not count on.
    private var newRegistrations = 0
    /// The same for the steps another feature keeps on `manager` (`didRegisterForeignStep`).
    private var foreignRegistrations = 0
    /// What the user was told (sheets) — kept for the test driver, which cannot see a sheet's text after it closed.
    private(set) var told: [(title: String, detail: String)] = []
    /// How many steps ran and what they did, for the test driver.
    private(set) var log: [String] = []
    /// How many operations have their identities and stamps captured (it happens off the main thread, right after the operation):
    /// a test that changes an item behind the app's back waits for this instead of sleeping.
    private(set) var captured = 0

    private init() {
        manager.groupsByEvent = false  // one group per journal entry, explicitly
        manager.levelsOfUndo = Self.levels
    }

    // MARK: the environment

    /// What an undo needs from the system: the Trash (`SE_TRASH_DIR` under e2e), Finder as the last resort of a put-back.
    var environment: UndoEnvironment {
        let services = AppServices.shared
        let override = services.environment.trashDirectory
        // never ask Finder under test (it would pop a privacy prompt on a developer's Mac)
        let finder: (@Sendable (URL, URL) throws -> URL?)? = override == nil && !services.environment.isE2E ? FileUndo.finderMove : nil
        return UndoEnvironment(
            trasher: services.fileOperations.trasher,
            trashFolders: { TrashLocator.folders(for: $0, override: override) },
            finderMove: finder,
            ledger: services.fileOperations.ledger)
    }

    private nonisolated static let finderMove: @Sendable (URL, URL) throws -> URL? = { try FinderMover.move($0, to: $1) }

    // MARK: asking

    var canUndo: Bool { manager.canUndo && !isBusy }
    var canRedo: Bool { manager.canRedo && !isBusy }
    /// The Edit menu's wording ("Undo Move of 3 Items", or plain "Undo").
    var undoTitle: String { manager.canUndo ? manager.undoMenuItemTitle : String(localized: "Undo") }
    var redoTitle: String { manager.canRedo ? manager.redoMenuItemTitle : String(localized: "Redo") }

    func undo() { if canUndo { manager.undo() } }
    func redo() { if canRedo { manager.redo() } }

    // MARK: registering

    /// A file operation finished (`FileJournal.didRecord`): it becomes the next thing ⌘Z reverses, and whatever was waiting to be
    /// redone is gone. A replay (an undo or redo) is not an operation of the user's: it never enters the history.
    func didRecord(_ entry: JournalEntry) {
        guard !entry.isReplay, !entry.items.isEmpty else { return }
        newRegistrations += 1
        let step = UndoStep(entry: entry)
        manager.beginUndoGrouping()
        register(step)
        manager.setActionName(step.actionName)
        manager.endUndoGrouping()
        Task {
            _ = await step.currentRecord()
            captured += 1
        }
    }

    /// Register `step`'s next action on whichever stack the manager's state says (undo while recording / redoing, redo while undoing).
    /// The closure holds the step: the manager only holds its target weakly.
    private func register(_ step: UndoStep) {
        manager.registerUndo(withTarget: step) { [step] _ in
            MainActor.assumeIsolated { FileUndo.shared.handle(step) }
        }
    }

    // MARK: steps of other features (T1's tag edits)

    /// Another feature registered a NEW step of its own on `manager` (a tag edit is no file operation, so it has no journal entry).
    /// Like a new operation it cleared whatever was waiting to be redone, so a refused step that is about to be put back where it
    /// was (the "flip" in `finish`) must not be — it would pop the newcomer instead.
    func didRegisterForeignStep() { foreignRegistrations += 1 }

    /// Runs an undo / redo of such a step: Undo and Redo are dimmed until `work` ends, as for a file step, so a second ⌘Z cannot
    /// overtake it. Only ever called from the step's own handler, i.e. while nothing else is running.
    func runForeignStep(_ work: @escaping @MainActor () async -> Void) {
        isBusy = true
        Task {
            await work()
            isBusy = false
        }
    }

    // MARK: running

    /// The manager popped `step`'s action: undo (while `isUndoing`) or redo.
    private func handle(_ step: UndoStep) {
        let direction: UndoDirection = manager.isUndoing ? .undo : .redo
        register(step)  // the way back, registered NOW so the Edit menu already offers it
        manager.setActionName(step.actionName)
        if step.isFlipping {
            // a refused attempt put back where it was: no work, the two registrations above restored both stacks
            step.isFlipping = false
            return
        }
        guard !isBusy else { return }
        isBusy = true
        step.registrationMark = newRegistrations + foreignRegistrations
        Task { await perform(step, direction) }
    }

    private func perform(_ step: UndoStep, _ direction: UndoDirection) async {
        let record = await step.currentRecord()
        let env = environment
        let outcome = await Task.detached(priority: .userInitiated) { UndoEngine.apply(record, direction, env: env) }.value
        finish(step, direction, outcome)
    }

    private func finish(_ step: UndoStep, _ direction: UndoDirection, _ outcome: UndoOutcome) {
        isBusy = false
        step.record = outcome.record
        log.append("\(direction == .undo ? "undo" : "redo") \(step.entry.op.rawValue): done \(outcome.done.count), failed \(outcome.failures.count)\(outcome.isStale ? ", stale" : "")")

        // what happened on disk, as replays: the lists, the panes and every follower see it; undo does not
        let journal = AppServices.shared.journal
        for event in outcome.events { journal.record(event.op, items: event.items, isReplay: true) }

        if outcome.changedAnything { select(arrivalsOf: outcome) }

        if outcome.isStale {
            // it can never apply again: forget it on both sides, so it never blocks the operations before it
            manager.removeAllActions(withTarget: step)
        } else if !outcome.changedAnything, newRegistrations + foreignRegistrations == step.registrationMark {
            // refused, but it may pass once the user has cleared what was in the way: put it back where it was
            step.isFlipping = true
            if direction == .undo, manager.canRedo { manager.redo() } else if direction == .redo, manager.canUndo { manager.undo() } else { step.isFlipping = false }
        }

        // last, once the history is what it will stay: an alert may wait for the user
        if let text = UndoWording.alert(direction: direction, op: step.entry.op, items: step.entry.items, done: outcome.done.count, failures: outcome.failures) {
            tell(text)
        }
    }

    /// Say what could not be done: a sheet on the window in front — or, with no window open (⌘Z still works then, see
    /// `AppDelegate+Undo`), the app's own alert, which would otherwise go unsaid.
    private func tell(_ text: (title: String, detail: String)) {
        told.append(text)
        if let window = AppServices.shared.windows.focused?.window {
            FileOpAlerts.shared.show(title: text.title, detail: text.detail, on: window)
        } else if !AppServices.shared.environment.isE2E {  // a modal alert would stall the test driver
            let (title, detail) = text
            // on the next turn of the run loop, outside this task: `runModal` spins its own loop until the user answers
            RunLoop.main.perform {
                MainActor.assumeIsolated {
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = title
                    alert.informativeText = detail
                    alert.runModal()
                }
            }
        }
    }

    /// What was put back is selected in the pane that shows its folder (as Finder selects what ⌘Z brings back).
    private func select(arrivalsOf outcome: UndoOutcome) {
        let arrivals = outcome.events.filter { $0.op == .move || $0.op == .rename }.flatMap(\.items).compactMap(\.to)
        guard let first = arrivals.first, let context = AppServices.shared.windows.focused?.context else { return }
        let folder = first.parentFolder
        guard arrivals.allSatisfy({ $0.parentFolder == folder }) else { return }
        // the active pane when it shows that folder, else another pane of a split tab that does (SP1)
        let tab = context.model.activeTab
        let paneID = ([tab.activePane] + tab.panes).first { $0.path == folder }?.id ?? tab.activePaneID
        Task {
            await ListingWaiter.wait(for: arrivals, in: folder)
            guard let pane = context.model.pane(paneID), pane.path == folder else { return }
            context.model.setSelection(paneID, arrivals)
        }
    }

    // MARK: test seam

    var testState: [String: Any] {
        [
            "canUndo": canUndo, "canRedo": canRedo, "undoTitle": undoTitle, "redoTitle": redoTitle, "busy": isBusy,
            "levels": manager.levelsOfUndo, "recorded": newRegistrations, "captured": captured, "told": told.map { ["title": $0.title, "detail": $0.detail] }, "log": log,
        ]
    }
}

/// One journal entry's undo: what it was, the identities and stamps captured right after it (off the main thread), and the state
/// the manager's handler needs. It is the target of its registrations, so `removeAllActions(withTarget:)` drops exactly this entry.
@MainActor
final class UndoStep: NSObject {
    let entry: JournalEntry
    let actionName: String
    /// Identities + stamps of the items, being captured off the main thread (a stamp reads a whole created folder).
    private let capture: Task<UndoRecord, Never>
    /// The record after the last attempt (`nil` until the first one).
    var record: UndoRecord?
    var isFlipping = false
    var registrationMark = 0

    init(entry: JournalEntry) {
        self.entry = entry
        actionName = UndoWording.actionName(op: entry.op, items: entry.items)
        // at once, not "when there is time": the stamp must be what the OPERATION left, and every millisecond it waits is one in
        // which a change of the user's would be taken for part of it (and go to the Trash with an undo)
        capture = Task.detached(priority: .userInitiated) { UndoRecord.capture(entry) }
    }

    func currentRecord() async -> UndoRecord {
        if let record { return record }
        return await capture.value
    }
}
