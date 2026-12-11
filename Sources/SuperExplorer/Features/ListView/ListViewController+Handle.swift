import AppKit
import SuperExplorerCore

// The `ListViewHandle` API other features use (see `ListViewAPI.swift`): scroll state, reveal, rename in place, row styles.
extension ListViewController: ListViewHandle {
    var paneID: PaneID { context.paneID }

    // MARK: scroll state

    /// Points between the top of the scroll view and the first row that counts as "visible" (the header, under the toolbar).
    private var topInset: CGFloat { scrollView.contentInsets.top }

    var scrollState: ListScrollState {
        get {
            let clip = scrollView.contentView.bounds
            let top = clip.minY + topInset
            let range = table.rows(in: NSRect(x: 0, y: top, width: max(table.bounds.width, 1), height: 1))
            guard range.length > 0, range.location < entries.count else {
                return ListScrollState(topEntry: nil, topOffset: 0, offsetY: clip.minY)
            }
            return ListScrollState(topEntry: entries[range.location].url, topOffset: top - table.rect(ofRow: range.location).minY, offsetY: clip.minY)
        }
        set {
            var y = newValue.offsetY
            if let url = newValue.topEntry, let row = RowSelection.rows(of: [url], in: entries).first {
                y = table.rect(ofRow: row).minY + newValue.topOffset - topInset
            }
            let maxY = max(-topInset, table.bounds.height - scrollView.contentView.bounds.height + scrollView.contentInsets.bottom)
            scrollView.contentView.scroll(to: NSPoint(x: scrollView.contentView.bounds.minX, y: min(max(y, -topInset), maxY)))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    func reveal(_ url: URL) {
        guard let row = RowSelection.rows(of: [url], in: entries).first else { return }
        table.scrollRowToVisible(row)
    }

    // MARK: row styles

    func refreshRowStyles() {
        // in place (no reload): the selection, a name being edited and the scroll position are not touched
        let visible = table.rows(in: table.visibleRect)
        guard visible.length > 0 else { return }
        for row in visible.location..<(visible.location + visible.length) where row < entries.count {
            let alpha: CGFloat = ListViewHooks.shared.style(for: entries[row]).dimmed ? ListRowStyle.dimmedAlpha : 1
            for cell in table.rowView(atRow: row, makeIfNecessary: false)?.subviews ?? [] { cell.alphaValue = alpha }
        }
    }

    // MARK: rename in place

    func beginRename(_ url: URL, onCommit: @escaping (String) -> Void) -> Bool {
        guard let row = RowSelection.rows(of: [url], in: entries).first else { return false }
        renameSession?.cancel()
        table.scrollRowToVisible(row)
        table.layoutSubtreeIfNeeded()
        guard let nameColumn = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == ListColumnID.name.rawValue }),
            let cell = table.view(atColumn: nameColumn, row: row, makeIfNecessary: true) as? NameCellView
        else { return false }
        let session = RenameSession(entry: entries[row], field: cell.nameField, onCommit: onCommit) { [weak self] in
            self?.renameSession = nil
        }
        renameSession = session
        session.begin(in: view.window)
        return true
    }
}

/// One rename in progress: the name label turned into an editable field. Return and clicking elsewhere commit (Finder does
/// both), Esc cancels. The file name is selected without its extension, so typing replaces just the name.
final class RenameSession: NSObject, NSTextFieldDelegate {
    private let entry: FileEntry
    private let field: NSTextField
    private let onCommit: (String) -> Void
    private let finished: () -> Void
    private var done = false

    init(entry: FileEntry, field: NSTextField, onCommit: @escaping (String) -> Void, finished: @escaping () -> Void) {
        self.entry = entry
        self.field = field
        self.onCommit = onCommit
        self.finished = finished
    }

    func begin(in window: NSWindow?) {
        field.isEditable = true
        field.isSelectable = true
        field.delegate = self
        field.lineBreakMode = .byClipping
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: Self.stemLength(of: entry))
    }

    /// Characters of the name before the extension (a folder, a package or a name without one: all of it).
    static func stemLength(of entry: FileEntry) -> Int {
        let name = entry.name as NSString
        if entry.isDirectory || entry.ext.isEmpty { return name.length }
        let dot = name.range(of: ".", options: .backwards)
        return dot.location == NSNotFound || dot.location == 0 ? name.length : dot.location
    }

    func cancel() { end(commit: false) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            end(commit: false)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard !done else { return }
        let movement = (notification.userInfo?["NSTextMovement"] as? Int).flatMap(NSTextMovement.init(rawValue:))
        end(commit: movement != .cancel)
    }

    private func end(commit: Bool) {
        guard !done else { return }
        done = true
        let text = field.stringValue
        field.delegate = nil
        field.isEditable = false
        field.isSelectable = false
        field.lineBreakMode = .byTruncatingMiddle
        field.stringValue = entry.name  // the list shows the new name once the rename is done and the folder re-lists
        field.window?.makeFirstResponder(field.enclosingScrollView?.documentView)
        finished()
        if commit, text != entry.name, !text.isEmpty { onCommit(text) }
    }
}
