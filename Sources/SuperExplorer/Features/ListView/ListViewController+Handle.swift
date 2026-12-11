import AppKit
import SuperExplorerCore

// The `ListViewHandle` API other features use (see `ListViewAPI.swift`): scroll state, reveal, row styles.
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
        // in place (no reload): the selection, a name being edited and the scroll position are not touched. Every row the table
        // holds, not only the ones on screen — it keeps rows ready beyond both edges and never asks for those again when they
        // scroll in, so a row just out of sight would come back with its old style.
        table.enumerateAvailableRowViews { rowView, row in
            guard row < self.entries.count else { return }
            let entry = self.entries[row]
            let style = ListViewHooks.shared.style(for: entry)
            for index in 0..<rowView.numberOfColumns {
                switch rowView.view(atColumn: index) {
                case let cell as NameCellView:
                    cell.apply(style)
                case let cell as TextCellView:
                    guard index < self.table.tableColumns.count,
                        let id = ListColumnID(rawValue: self.table.tableColumns[index].identifier.rawValue)
                    else { continue }
                    cell.apply(style, text: Self.text(for: id, of: entry, style: style))
                default:
                    continue
                }
            }
        }
    }
}
