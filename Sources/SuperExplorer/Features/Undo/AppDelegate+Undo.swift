import AppKit

/// Edit ▸ Undo / Redo with **no window open** (the last one was closed; the app stays, like Finder): the history is the app's, so
/// ⌘Z still reverses the last file operation. A browser window answers `undo:` / `redo:` itself (`BrowserWindow`) and comes first
/// in the responder chain; the application's delegate is the end of that chain, reached only when no window took the action.
extension AppDelegate: NSMenuItemValidation {
    @objc func undo(_ sender: Any?) { FileUndo.shared.undo() }
    @objc func redo(_ sender: Any?) { FileUndo.shared.redo() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let undo = #selector(AppDelegate.undo(_:)), redo = #selector(AppDelegate.redo(_:))
        guard item.action == undo || item.action == redo else { return true }  // every other line of ours is always on
        let isUndo = item.action == undo
        item.title = isUndo ? FileUndo.shared.undoTitle : FileUndo.shared.redoTitle
        return isUndo ? FileUndo.shared.canUndo : FileUndo.shared.canRedo
    }
}
