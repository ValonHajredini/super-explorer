import AppKit
import SuperExplorerCore

/// ⌘Z for tags. A tag edit is not a file operation (nothing moves, so U1's `FileJournal` has no op for it): it registers its own step on
/// the app's ONE undo history, `FileUndo.shared.manager` (U1), so Edit ▸ Undo says what Finder says — "Undo Add Tag “Red”", "Undo
/// Remove Tag “Red”", "Undo Edit Tags", "Undo Remove All Tags" — and undo / redo / the history's order are shared with the file
/// operations. Undoing puts back exactly the strings each file held (a custom colour too), and only on a file that still holds what the
/// edit left; a file whose tags changed since is left alone (`TagStorage.restore`), as U1 leaves an item that changed since its operation.
/// A step whose files ALL changed since (or are gone) can never apply: it is dropped from both stacks, as U1 drops a stale entry.
/// A folder moved or renamed in the app afterwards is followed (`FollowMoves`), so the undo still finds its files.
/// While a step is being written Undo and Redo are dimmed (`FileUndo.runForeignStep`), so a second ⌘Z cannot overtake it.
@MainActor
enum TagUndo {
    /// The steps still in the history (the manager holds them through its closures; this table only lets moves reach them).
    private static let live = NSHashTable<TagUndoStep>.weakObjects()
    private static var following = false

    static func record(_ step: TagUndoStep) {
        let manager = FileUndo.shared.manager
        followMovesOnce()
        live.add(step)
        FileUndo.shared.didRegisterForeignStep()
        manager.beginUndoGrouping()
        register(step, on: manager)
        manager.setActionName(step.actionName)
        manager.endUndoGrouping()
    }

    /// Finder's wording (its `LocalizableMerged.strings`: "Undo Add Tag “^0”", "Undo Remove Tag “^0”", "Undo Edit Tags", "Undo Remove
    /// All Tags"); the system adds "Undo " / "Redo ".
    static func actionName(_ operation: TagStore.Operation, files: [TagUndoStep.File]) -> String {
        switch operation {
        case .add(let tag): String(localized: "Add Tag “\(tag.name)”")
        case .remove(let name): String(localized: "Remove Tag “\(name)”")
        case .folderColor: String(localized: "Folder Color")
        case .set:
            files.allSatisfy(\.after.isEmpty) ? String(localized: "Remove All Tags") : String(localized: "Edit Tags")
        }
    }

    /// The closure holds the step: the manager only holds its target weakly.
    private static func register(_ step: TagUndoStep, on manager: UndoManager) {
        manager.registerUndo(withTarget: step) { [step] _ in
            MainActor.assumeIsolated { TagUndo.handle(step) }
        }
    }

    /// The manager popped the step: register the way back at once (that is what makes Redo appear), then write.
    private static func handle(_ step: TagUndoStep) {
        let history = FileUndo.shared
        let manager = history.manager
        let undoing = manager.isUndoing
        register(step, on: manager)
        manager.setActionName(step.actionName)
        let files = step.files.map { undoing ? (url: $0.url, expected: $0.after, wanted: $0.before) : (url: $0.url, expected: $0.before, wanted: $0.after) }
        let window = AppServices.shared.windows.focused?.window
        history.runForeignStep {
            let outcome = await TagStore.shared.restore(files, alertOn: window)
            // not one file still holds what the edit left: the step can never apply again, in either direction — forget it on both
            // sides, so it does not sit in the Edit menu doing nothing
            if outcome.changed.isEmpty, outcome.failed.isEmpty, !outcome.leftAlone.isEmpty { manager.removeAllActions(withTarget: step) }
        }
    }

    private static func followMovesOnce() {
        guard !following else { return }
        following = true
        FollowMoves.shared.register("tags-undo", onMoves: { moves in
            let table = PathMoveTable(moves)
            for step in live.allObjects { step.files = step.files.map { $0.moved(table) } }
        })
    }
}

/// One tag edit in the history: each file with the strings it held before and after.
@MainActor
final class TagUndoStep: NSObject {
    struct File {
        var url: URL
        let before: [String]
        let after: [String]

        func moved(_ moves: PathMoveTable) -> File { File(url: moves.rebase(url), before: before, after: after) }
    }

    var files: [File]
    let actionName: String

    init(files: [File], actionName: String) {
        self.files = files
        self.actionName = actionName
    }
}
