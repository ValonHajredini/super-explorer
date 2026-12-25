import AppKit
import SuperExplorerCore

/// Rename in place for the column view (F1's `RenameableContent` seam): a stock text field is laid over the name of the row, inside
/// the column's own table (so it scrolls with the row), and `InlineRename` does the editing — the name without its extension
/// selected, Return / Esc / a click elsewhere, Finder's name rules. The browser draws names itself (an item-based `NSBrowser` has no
/// cell view to edit), so the field is added next to the row, not turned out of it.
extension ColumnViewController: RenameableContent {
    func beginRename(_ url: URL) { beginRename(url.fileNormalized, attemptsLeft: 40) }

    private func beginRename(_ url: URL, attemptsLeft: Int) {
        // the item was only just made: the listing is still catching up, or the browser has not selected it yet. When it does (it is given
        // half a second) it takes the keyboard for its column, which would end the editing before a letter is typed
        guard showsThePane || attemptsLeft <= 30, let place = self.place(of: url) else {
            guard attemptsLeft > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.beginRename(url, attemptsLeft: attemptsLeft - 1) }
            return
        }
        guard context.mayEditName else { return }  // the user went on while the item was not listed yet
        browser.scrollRowToVisible(place.row, inColumn: place.column)
        guard let table = columnTable(place.column) else { return }
        let field = NSTextField(string: place.entry.name)
        field.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        field.frame = renameFrame(row: place.row, in: table, isFolder: place.entry.isDirectory)
        table.addSubview(field)
        renameField = field

        let entry = place.entry
        let draft = InlineRenameDraft.text.removeValue(forKey: entry.url.fileNormalized)
        let ctx = context.window.commandContext(paneID: paneID)
        let session = InlineRename.begin(field: field, url: entry.url, isFolder: entry.isDirectory, text: draft, restoreFocus: browser) {
            [weak self, weak field] outcome in
            field?.removeFromSuperview()
            if self?.renameField === field { self?.renameField = nil }
            FileOpsRunner.finishRename(outcome, url: entry.url, isFolder: entry.isDirectory, ctx: ctx)
        }
        if session == nil {
            field.removeFromSuperview()
            renameField = nil
        }
    }

    /// The table that draws column `column` (the browser does not hand it out): the one whose frame sits in that column's rectangle.
    func columnTable(_ column: Int) -> NSTableView? {
        guard column >= 0, column <= browser.lastColumn else { return nil }
        let rect = browser.frame(ofColumn: column)
        var found: NSTableView?
        func walk(_ view: NSView) {
            if found != nil { return }
            if let table = view as? NSTableView {
                let frame = browser.convert(table.visibleRect, from: table)
                if rect.contains(CGPoint(x: frame.midX, y: frame.midY)) { found = table }
                return
            }
            for sub in view.subviews { walk(sub) }
        }
        walk(browser)
        return found
    }

    /// Over the name: after the icon (which stays in sight, as in Finder), before the disclosure chevron of a folder. The field draws
    /// its text 2.5 pt inside its frame, so a frame 1.5 pt past the icon puts the text where the browser draws the name.
    private func renameFrame(row: Int, in table: NSTableView, isFolder: Bool) -> NSRect {
        let rowRect = table.rect(ofRow: row)
        let left = Self.rowIconInset + ColumnRowText.iconSize + 1.5
        let right: CGFloat = isFolder ? 24 : 6
        let height: CGFloat = 19
        return NSRect(x: rowRect.minX + left, y: rowRect.midY - height / 2, width: max(60, rowRect.width - left - right), height: height)
    }

    /// A column reloaded under the field (`renaming` = `InlineRename.suspend()` from just before): the field goes back on its row and
    /// editing carries on with what was typed; when the row is gone the rename is over. The browser hands the keyboard to its column
    /// a moment after a reload, so the session stays parked (no end-of-editing is heard) until that has happened.
    func resumeRename(_ renaming: InlineRename.Suspended?) {
        guard let renaming else { return }
        guard let field = renameField, let place = self.place(of: renaming.url.fileNormalized), let table = columnTable(place.column) else {
            InlineRename.resume(renaming, on: nil)
            return
        }
        if field.superview !== table { table.addSubview(field) }
        field.frame = renameFrame(row: place.row, in: table, isFolder: place.entry.isDirectory)
        DispatchQueue.main.async { [weak self, weak field] in
            guard let self else { return }
            // a key may have taken the user somewhere else in that turn (X28)
            guard context.mayEditName else { return InlineRename.leave(renaming) }
            // the row may have gone, or the field been taken away, in the meantime
            let place = self.place(of: renaming.url.fileNormalized)
            let alive = place != nil && field?.superview != nil
            // the field may still hold its old editor: let it go while the session is parked (nobody is told), else
            // `resume` taking the keyboard back for the SAME field would end the old editing — and commit
            if alive { field?.abortEditing() }
            InlineRename.resume(renaming, on: alive ? field : nil)
        }
    }
}
