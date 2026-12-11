import AppKit
import SuperExplorerCore

/// Undo and redo of every file operation (U1): ⌘Z / ⇧⌘Z and Edit ▸ Undo / Redo, one history for the app (`FileUndo`). The standard
/// Edit-menu items are answered by the window itself (`BrowserWindow+Undo`) — by the app delegate when no window is open
/// (`AppDelegate+Undo`); the two commands below run the same code for the command palette.
final class UndoFeature: Feature {
    override class func register(in app: AppRegistry) {
        // no `menu` / `keys`: the Edit menu already has Undo / Redo (with ⌘Z / ⇧⌘Z) as responder-chain items; a text field being
        // edited answers them itself, with its own history
        app.commands.add(
            Command(
                id: "edit.undo", order: 30, title: "Undo", symbol: "arrow.uturn.backward",
                when: { !$0.isEditingText && FileUndo.shared.canUndo }, runWithoutWindow: { FileUndo.shared.undo() },
                run: { _ in FileUndo.shared.undo() }))
        app.commands.add(
            Command(
                id: "edit.redo", order: 31, title: "Redo", symbol: "arrow.uturn.forward",
                when: { !$0.isEditingText && FileUndo.shared.canRedo }, runWithoutWindow: { FileUndo.shared.redo() },
                run: { _ in FileUndo.shared.redo() }))

        // every journal entry that is not itself a replay becomes the next thing ⌘Z reverses
        FileJournal.observe { FileUndo.shared.didRecord($0) }

        app.testState.add(TestStateContribution(id: "undo") { FileUndo.shared.testState })
    }
}
