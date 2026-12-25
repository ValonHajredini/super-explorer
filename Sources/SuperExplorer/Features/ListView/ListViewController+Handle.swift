import AppKit
import SuperExplorerCore

// The `ListViewHandle` API other features use (see `ListViewAPI.swift`): scroll state, reveal, row styles.
extension ListViewController: ListViewHandle {
    var paneID: PaneID { context.paneID }

    // MARK: scroll state

    /// Points between the top of the scroll view and the first row that counts as "visible" (the header, under the toolbar). The
    /// CLIP view's inset: the scroll view's own is the toolbar only (52), the clip adds the table's header (80) — with the scroll
    /// view's, a list put back at its top hid its first row under the header (N1's Back / Forward).
    var topInset: CGFloat { scrollView.contentView.contentInsets.top }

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
            if let url = newValue.topEntry, let row = row(of: url) {
                y = table.rect(ofRow: row).minY + newValue.topOffset - topInset
            }
            // no further than the clip view itself goes: it knows of the header, the bars and a scroll bar that takes room (X28: at the end of a
            // list the place that came back was off by the height of that bar)
            let clip = scrollView.contentView
            let wanted = NSRect(origin: NSPoint(x: clip.bounds.minX, y: max(y, -topInset)), size: clip.bounds.size)
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.constrainBoundsRect(wanted).minY))
            scrollView.reflectScrolledClipView(clip)
        }
    }

    func reveal(_ url: URL) {
        guard let row = row(of: url) else { return }
        table.scrollRowToVisible(row)
    }

    // MARK: what is on screen

    func visibleRows() -> Range<Int> {
        let range = table.rows(in: table.visibleRect)
        guard range.length > 0, range.location < entries.count else { return 0..<0 }
        return range.location..<min(range.location + range.length, entries.count)
    }

    func visibleEntries() -> [FileEntry] { Array(entries[visibleRows()]) }

    /// Tell whoever cares (FS1) that the rows on screen may be other ones now.
    func visibleRowsMayHaveChanged() {
        NotificationCenter.default.post(name: ListViewHooks.visibleRowsDidChange, object: nil, userInfo: [ListViewHooks.paneKey: paneID])
    }

    // MARK: folder icons (X16)

    /// Folder icons for these paths arrived (`FolderIcons.didChange`): swap the icon of the rows the table holds, in place.
    func refreshIcons(of paths: Set<String>) {
        table.enumerateAvailableRowViews { rowView, row in
            guard row < self.entries.count else { return }
            let entry = self.entries[row]
            guard paths.contains(entry.url.path) else { return }
            for index in 0..<rowView.numberOfColumns {
                if let cell = rowView.view(atColumn: index) as? NameCellView { cell.setIcon(AppServices.shared.icons.icon(for: entry)) }
            }
        }
    }

    /// The folder icons of the rows on screen, as their cells hold them.
    func shownIcons() -> [(path: String, image: NSImage?)] {
        var out: [(path: String, image: NSImage?)] = []
        let visible = visibleRows()
        for row in visible where row < entries.count && FolderIcons.shared.applies(to: entries[row]) {
            guard let rowView = table.rowView(atRow: row, makeIfNecessary: false) else { continue }
            var image: NSImage?
            for index in 0..<rowView.numberOfColumns { if let cell = rowView.view(atColumn: index) as? NameCellView { image = cell.shownIcon } }
            out.append((entries[row].url.path, image))
        }
        return out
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

// MARK: Back / Forward bring the list back where it was left (N1)

extension ListViewController: ScrollStateful {
    /// Where the list is scrolled, as the model keeps it with the history entry the pane is leaving (`scrollState` in N1's terms:
    /// `offset` is how far the top row lies BELOW the top edge, so it is `-topOffset`).
    func saveScrollState() -> ScrollState? {
        guard appliedPath == context.pane.path else { return nil }
        if case .state(let saved) = waitingScroll { return saved }  // never got to where it was left
        guard !entries.isEmpty, hasRoom else { return nil }
        let s = scrollState
        return ScrollState(viewMode: "list", anchor: s.topEntry, offset: -s.topOffset, y: s.offsetY)
    }

    /// What `ScrollRestoration` decided once the rows are in: the place the folder was left, or its top (a fresh visit; after Up
    /// the folder we came from is then shown).
    func applyScroll(_ step: ScrollRestoration.Pending) {
        switch step {
        case .top:
            scrollState = ListScrollState(topEntry: nil, topOffset: 0, offsetY: -topInset)
            if let first = table.selectedRowIndexes.first { table.scrollRowToVisible(first) }
        case .state(let saved):
            scrollState = ListScrollState(topEntry: saved.anchor, topOffset: -saved.offset, offsetY: saved.y)
        }
    }

    /// Is there room for a row between the header and the bars below?
    var hasRoom: Bool {
        let clip = scrollView.contentView
        return clip.window != nil && clip.bounds.height - topInset - scrollView.contentInsets.bottom >= table.rowHeight
    }

    /// The list was filled before it had a size (it is made anew after a search or another view, X28): its first scroll comes with the first
    /// layout — and again a turn later, because the insets (the header, the toolbar, the bars) come in a second round of it.
    func applyWaitingScroll() {
        guard let step = waitingScroll, hasRoom else { return }
        applyScroll(step)
        guard !waitingScrollEnds else { return }
        waitingScrollEnds = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            waitingScrollEnds = false
            guard let step = waitingScroll else { return }
            waitingScroll = nil
            applyScroll(step)
            visibleRowsMayHaveChanged()
        }
    }
}
