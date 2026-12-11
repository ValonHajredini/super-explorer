import AppKit
import SuperExplorerCore

// Columns: which are shown, in which order and how wide — per folder, remembered in `ListSettingsStore`.
// The store is the source of truth: a menu line, a command or another window changes it and the table follows (`syncLayout`);
// the user dragging / resizing / reordering in the table changes the store (`layoutChangedByUser`).
extension ListViewController {
    private var folder: URL { context.pane.path }

    /// What the table shows right now, as a layout.
    func captureLayout() -> ListColumnLayout {
        var layout = ListSettingsStore.shared.settings.columns(for: folder.path)
        layout.order = table.tableColumns.compactMap { ListColumnID(rawValue: $0.identifier.rawValue) }
        layout.hidden = Set(columns.filter { $0.value.isHidden }.keys)
        for (id, column) in columns where !column.isHidden { layout.widths[id] = Double(column.width).rounded() }
        layout.normalize()
        return layout
    }

    /// Make the table show `layout` (a no-op when it already does).
    func syncLayout(to layout: ListColumnLayout) {
        guard !applyingLayout, captureLayout() != layout else { return }
        applyingLayout = true
        defer { applyingLayout = false }
        for (target, id) in layout.order.enumerated() {
            guard let column = columns[id], let current = table.tableColumns.firstIndex(of: column), current != target else { continue }
            table.moveColumn(current, toColumn: target)
        }
        for (id, column) in columns {
            column.isHidden = !layout.isVisible(id)
            column.width = CGFloat(layout.width(of: id))
        }
        fitFiller()
        table.headerView?.needsDisplay = true
    }

    /// The filler column takes whatever width the real columns leave, so the table is exactly as wide as the visible area (and wider
    /// only when the columns do not fit: then the list scrolls sideways). Worked out here rather than left to
    /// `sizeLastColumnToFit`, which does not know about the sidebar's inset or a vertical scroller that just appeared.
    func fitFiller() {
        guard let filler = table.tableColumns.last, filler.identifier == Self.fillerID else { return }
        let wasApplying = applyingLayout
        applyingLayout = true  // a filler that changes width is not a column the user resized
        defer { applyingLayout = wasApplying }
        let insets = scrollView.contentInsets
        let available = scrollView.contentView.bounds.width - insets.left - insets.right
        table.tile()
        // the columns end where the filler ends; the table's own frame is no help (it is never narrower than the visible area).
        // `margin` is what the style adds after the last column.
        let fillerIndex = table.tableColumns.count - 1
        let end = table.rect(ofColumn: fillerIndex).maxX
        let margin = max(0, table.intercellSpacing.width)
        let wanted = max(0, (filler.width + available - end - margin).rounded(.down))
        if abs(filler.width - wanted) >= 0.5 {
            filler.width = wanted
            table.tile()
        }
    }

    /// The user dragged a divider or a header: remember it for this folder (and as the choice new folders start with).
    /// While a divider is being dragged (`live`) the file is written once the mouse rests.
    func layoutChangedByUser(live: Bool) {
        guard !applyingLayout, !applyingModel else { return }
        ListSettingsStore.shared.remember(columns: captureLayout(), for: folder, now: !live)
    }

    // MARK: delegate

    func tableView(_ tableView: NSTableView, shouldReorderColumn columnIndex: Int, toColumn newColumnIndex: Int) -> Bool {
        ListColumnLayout.allowsMove(from: columnIndex, to: newColumnIndex, columnCount: tableView.numberOfColumns)
    }

    func tableViewColumnDidMove(_ notification: Notification) { layoutChangedByUser(live: false) }
    func tableViewColumnDidResize(_ notification: Notification) { layoutChangedByUser(live: true) }

    // MARK: header menu

    /// Finder's column menu: every column that can be hidden, in Finder's order, with a check mark for the ones shown (no line
    /// for the name — it cannot be switched off). Each line runs the column's command (`list.column.<id>`), so the menu, the
    /// test driver and — later — the palette share one path.
    func headerMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let layout = ListSettingsStore.shared.settings.columns(for: folder.path)
        for id in ListColumnID.headerMenu {
            let ctx = context.window.commandContext(paneID: context.paneID)
            let item = MenuClosureTarget.item(title: id.title) {
                CommandDispatcher.shared.run(commandID: ListViewFeature.columnCommandID(id), in: ctx)
            }
            item.state = layout.isVisible(id) ? .on : .off
            item.identifier = NSUserInterfaceItemIdentifier("list.header-menu.\(id.rawValue)")
            menu.addItem(item)
        }
        return menu
    }

    // MARK: fit to content

    func fit(columnAt index: Int) {
        guard index < table.tableColumns.count, let id = ListColumnID(rawValue: table.tableColumns[index].identifier.rawValue) else { return }
        var layout = captureLayout()
        layout.setWidth(contentWidth(of: id), of: id)
        ListSettingsStore.shared.remember(columns: layout, for: folder)
    }

    /// How wide `column` must be to show everything in it (and its title). Measuring 100,000 names would take longer than
    /// listing them, so the widest few dozen by character count stand for the rest (`ColumnFit`); dates and sizes, whose text
    /// is about as long in every row, are sampled.
    func contentWidth(of id: ListColumnID) -> Double {
        let font = Metrics.bodyFont
        func width(_ text: String) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) }
        let samples: [String]
        switch id {
        case .name: samples = ColumnFit.widest(entries.lazy.map(\.name))
        case .kind: samples = ColumnFit.widest(Set(entries.map(\.kind)))
        default:
            let stride = max(1, entries.count / 600)
            samples = Swift.stride(from: 0, to: entries.count, by: stride).map { Self.text(for: id, of: entries[$0]) }
        }
        let text = samples.map(width).max() ?? 0
        // 4 pt padding each side (+ the icon and its gap in the name column) and a little air so nothing ends in an ellipsis
        let chrome: CGFloat = id == .name ? Metrics.cellSidePadding + Metrics.rowIconSize + 6 + 4 + 6 : 4 + 4 + 6
        let title = columns[id].map { $0.headerCell.cellSize.width + 16 } ?? 0  // room for the sort arrow
        return Double(max(text + chrome, title))
    }
}
