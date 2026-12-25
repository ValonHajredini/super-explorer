import AppKit
import SuperExplorerCore

/// ⌘Z for Rotate Left / Right (X18). A turn written into a file is no file operation (nothing moves), so U1's `FileJournal` has no op
/// for it: it registers its own step on the app's ONE undo history, `FileUndo.shared.manager`, like T1's tag edits do — so Edit ▸ Undo
/// says "Undo Rotate Right", and undo / redo / the order of the history are shared with the file operations. Undoing puts the old
/// orientation tag back, and only while the file still holds the one the turn left (a picture turned again or replaced since is left
/// alone, as U1 leaves an item that changed since its operation). A folder moved or renamed in the app afterwards is followed
/// (`FollowMoves`). While a step runs Undo and Redo are dimmed (`FileUndo.runForeignStep`), so a second ⌘Z cannot overtake it.
@MainActor
enum ViewerRotateUndo {
    private static let live = NSHashTable<ViewerRotateStep>.weakObjects()
    private static var following = false

    /// Where the viewer hears that a file was turned by an undo or a redo (so the picture on show is drawn again at once).
    static var didWrite: ((URL) -> Void)?
    /// What an undo was not able to do, in words (the test state and a notice in the viewer).
    static var told: [String] = []

    static func record(_ step: ViewerRotateStep) {
        let manager = FileUndo.shared.manager
        followMovesOnce()
        live.add(step)
        FileUndo.shared.didRegisterForeignStep()
        manager.beginUndoGrouping()
        register(step, on: manager)
        manager.setActionName(step.actionName)
        manager.endUndoGrouping()
    }

    private static func register(_ step: ViewerRotateStep, on manager: UndoManager) {
        manager.registerUndo(withTarget: step) { [step] _ in
            MainActor.assumeIsolated { ViewerRotateUndo.handle(step) }
        }
    }

    /// The manager popped the step: register the way back at once (that is what makes Redo appear), then write.
    private static func handle(_ step: ViewerRotateStep) {
        let history = FileUndo.shared
        let manager = history.manager
        let undoing = manager.isUndoing
        register(step, on: manager)
        manager.setActionName(step.actionName)
        let url = step.url
        let (from, to) = undoing ? (step.after, step.before) : (step.before, step.after)
        history.runForeignStep {
            let result = await Task.detached { ImageOrientationFile.set(url, to: to, whileItHolds: from) }.value
            switch result {
            case .turned:
                didWrite?(url)
            case .changedSince:
                // the picture was turned again or replaced since: this step can never apply — forget it, on both sides
                told.append(String(localized: "“\(url.lastPathComponent)” has changed since it was turned, so it was left alone."))
                manager.removeAllActions(withTarget: step)
            case .screenOnly, .failed:
                if case .failed(let message) = result { told.append(message) }
            }
        }
    }

    private static func followMovesOnce() {
        guard !following else { return }
        following = true
        FollowMoves.shared.register("viewer-rotate-undo", onMoves: { moves in
            let table = PathMoveTable(moves)
            for step in live.allObjects { step.url = table.rebase(step.url) }
        })
    }
}

/// One turn in the history: the file, and the orientation tag it held before and after.
@MainActor
final class ViewerRotateStep: NSObject {
    var url: URL
    let before: Int
    let after: Int
    let actionName: String

    init(url: URL, before: Int, after: Int, quarterTurns: Int) {
        self.url = url
        self.before = before
        self.after = after
        actionName = ImageOrientation.actionName(quarterTurns: quarterTurns)
    }
}
