import AppKit

/// How a window answers Edit ▸ Undo / Redo (⌘Z / ⇧⌘Z): from the app's one file history (`FileUndo`), unless a text field has the
/// keyboard, in which case typing keeps its own undo (the field editor's manager, as in Finder).
///
/// `NSWindow` implements `undo:` / `redo:` itself and asks its delegate for a manager; that cannot be bent to one shared manager (a
/// window caches the manager it makes when something asks before its delegate is set — the content views do, while the window is
/// built), so `BrowserWindow` answers the two actions and their validation itself.
final class BrowserWindow: NSWindow {}

extension BrowserWindow {
    @objc func undo(_ sender: Any?) {
        if let text = editingText { text.undoManager?.undo() } else { FileUndo.shared.undo() }
    }

    @objc func redo(_ sender: Any?) {
        if let text = editingText { text.undoManager?.redo() } else { FileUndo.shared.redo() }
    }

    /// The text field (its field editor) or text view that has the keyboard and takes typing, if any. A read-only text (a selectable
    /// label, a preview) has no typing to undo: ⌘Z there is the file history's, as in Finder.
    private var editingText: NSTextView? {
        guard let text = firstResponder as? NSTextView, text.isEditable else { return nil }
        return text
    }

    /// The class's ONE `validateMenuItem` override (a second one would not compile): a later window-level action adds its case here.
    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let undo = #selector(BrowserWindow.undo(_:)), redo = #selector(BrowserWindow.redo(_:))
        guard item.action == undo || item.action == redo else { return super.validateMenuItem(item) }
        let isUndo = item.action == undo
        if let text = editingText, let manager = text.undoManager {
            // typing: the text's own history, worded by its own manager ("Undo Typing")
            item.title = isUndo ? manager.undoMenuItemTitle : manager.redoMenuItemTitle
            return isUndo ? manager.canUndo : manager.canRedo
        }
        item.title = isUndo ? FileUndo.shared.undoTitle : FileUndo.shared.redoTitle
        return isUndo ? FileUndo.shared.canUndo : FileUndo.shared.canRedo
    }
}
