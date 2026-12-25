import AppKit
import SuperExplorerCore

/// **The seam for rename in place.** A pane view that can edit the name of one of its entries conforms to `RenameableContent`;
/// `PaneViewController.beginRename(_:)` hands the request to the view the pane shows (list now; the icon and column views add
/// the same conformance). The editing itself — selecting the name without its extension, Return / Esc, Finder's name rules,
/// the "change the extension?" question — is `InlineRename` + `FileOpsRunner.commitRename`, so a view only has to give
/// `InlineRename` the text field that shows the name.
protocol RenameableContent: AnyObject {
    /// Start editing the name of the entry at `url` (scroll it into view first). Does nothing when the pane does not show it.
    func beginRename(_ url: URL)
}

extension NSViewController {
    /// The pane controller for `id` somewhere below this controller (the window's content, usually).
    func paneController(_ id: PaneID) -> PaneViewController? {
        if let pane = self as? PaneViewController, pane.context.paneID == id { return pane }
        for child in children { if let found = child.paneController(id) { return found } }
        return nil
    }
}

extension CommandContext {
    /// A text field (the rename field, the path bar) is being edited: the keyboard belongs to it. A text that can only be read (the
    /// preview of a text file, P2) is not being edited: the file commands and the panes' shortcuts keep working while it has the keyboard.
    var isEditingText: Bool { (window.window?.firstResponder as? NSText)?.isEditable == true }
}

extension PaneContext {
    /// May the name of `url` open for editing in this pane now? The name of a new folder does so only once the listing shows it, up to two
    /// seconds after it was asked for. By then the user may have gone on, to the terminal or into the search field: the name must not take
    /// the keyboard away from there (X28). A name that was refused comes back wherever the keyboard is, as in Finder: the user has just
    /// been told about it in a sheet.
    func mayEditName(of url: URL) -> Bool {
        InlineRenameDraft.isKept(for: url)
            || isActivePane && (!window.commandContext(paneID: paneID).isEditingText || window.splitGrid?.keyboardPane == paneID)
    }
}

extension WindowContext {
    /// Start renaming `url` in pane `paneID` (see `RenameableContent`).
    func beginRename(_ url: URL, in paneID: PaneID) {
        window?.contentViewController?.paneController(paneID)?.beginRename(url)
    }
}
