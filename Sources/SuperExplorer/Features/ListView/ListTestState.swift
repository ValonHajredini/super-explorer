import AppKit
import SuperExplorerCore

/// What the list adds to the test driver's `state` (`features.list`) so an e2e asserts on state, not only on pixels — and the two
/// debug commands that exercise the scroll-state seam (registered only under `SE_E2E`).
enum ListTestState {
    private static var savedScroll: ListScrollState?

    private static var active: ListViewController? {
        guard let model = AppServices.shared.windows.focused?.context.model else { return nil }
        return ListViews.handle(for: model.activePane.id) as? ListViewController
    }

    static func snapshot() -> Any {
        guard let list = active else { return ["active": false] }
        let table = list.table
        var tooltips: [String: String] = [:]
        var dimmed: [String] = []
        var accessories: [String] = []
        table.enumerateAvailableRowViews { rowView, row in
            guard row < list.entries.count else { return }
            for cellIndex in 0..<rowView.numberOfColumns {
                if let cell = rowView.view(atColumn: cellIndex) as? NameCellView {
                    if let tip = cell.nameToolTip { tooltips[list.entries[row].name] = tip }
                    if cell.alphaValue < 1 { dimmed.append(list.entries[row].name) }
                    if cell.hasAccessory { accessories.append(list.entries[row].name) }
                }
            }
        }
        let scroll = list.scrollState
        let model = list.context.model
        let entries = model.paneEntries(list.context.paneID)
        let indicator = table.sortDescriptors.first
        return [
            "active": true,
            "rowCount": table.numberOfRows,
            // how the table sits in its scroll view: it fills the visible width (the filler column takes what the real columns
            // leave) and a list that fits shows no sideways scroller
            "geometry": [
                "table": Double(table.frame.width),
                "visible": Double(list.scrollView.contentView.bounds.width - list.scrollView.contentInsets.left - list.scrollView.contentInsets.right),
                "filler": Double(table.tableColumns.last?.width ?? 0),
                "horizontalScrollerVisible": !(list.scrollView.horizontalScroller?.isHidden ?? true),
            ],
            // what is on screen: rows `first…last` of `entryCount` (a cheap read for a 100,000-row folder: no names)
            "entryCount": list.entries.count,
            "visibleRange": visibleRange(of: list),
            "columns": table.tableColumns.compactMap { column -> [String: Any]? in
                guard let id = ListColumnID(rawValue: column.identifier.rawValue) else { return nil }
                return ["id": id.rawValue, "title": id.title, "visible": !column.isHidden, "width": Double(column.width)]
            },
            "sortIndicator": ["key": indicator?.key ?? "", "ascending": indicator?.ascending ?? true],
            "headerMenu": list.headerMenu().items.map { ["title": $0.title, "checked": $0.state == .on, "enabled": $0.isEnabled] },
            "tooltips": tooltips,
            "scroll": ["topEntry": scroll.topEntry?.lastPathComponent ?? "", "topOffset": Double(scroll.topOffset), "offsetY": Double(scroll.offsetY)],
            "dimmed": dimmed.sorted(),
            "accessories": accessories.sorted(),
            "updates": ["diffs": list.diffUpdates, "reloads": list.reloads],
            "perf": [
                "listMs": list.context.model.listingMilliseconds(list.context.paneID), "processMs": entries.lastProcessMilliseconds,
                "entries": entries.entries.count,
                // the longest stretch the main thread held since `list.debug.reset-stalls`, and how many took over a 60 Hz frame
                "longestStallMs": MainThreadStalls.longestMs, "stallsOverFrame": MainThreadStalls.overFrame,
            ] as [String: Any],
        ] as [String: Any]
    }

    private static func visibleRange(of list: ListViewController) -> [String: Int] {
        let rows = list.table.rows(in: list.table.visibleRect)
        return ["first": rows.length > 0 ? rows.location : -1, "last": rows.length > 0 ? rows.location + rows.length - 1 : -1]
    }

    static func registerDebugCommands(in app: AppRegistry) {
        MainThreadStalls.start()
        app.commands.add(
            Command(id: "list.debug.reset-stalls", title: "Debug: start measuring main-thread stalls afresh", run: { _ in MainThreadStalls.reset() }))
        app.commands.add(
            Command(
                id: "list.debug.save-scroll", title: "Debug: remember scroll position",
                run: { savedScroll = (ListViews.handle(for: $0.paneID))?.scrollState }))
        app.commands.add(
            Command(
                id: "list.debug.restore-scroll", title: "Debug: restore scroll position",
                run: { ctx in if let saved = savedScroll { ListViews.handle(for: ctx.paneID)?.scrollState = saved } }))
        // the toolbar's other view segments are placeholders until V1 / V2 land: this puts the pane in another view mode
        app.commands.add(
            Command(
                id: "list.debug.view-as-icons", title: "Debug: switch the pane to the icon view mode",
                run: { $0.model.setViewMode($0.paneID, "icon") }))
        // a header drag cannot be made with synthetic events (AppKit follows the real mouse); this is the same table call
        app.commands.add(
            Command(
                id: "list.debug.move-size-before-date", title: "Debug: move the Size column before Date Modified",
                run: { ctx in
                    guard let list = ListViews.handle(for: ctx.paneID) as? ListViewController else { return }
                    let all = list.table.tableColumns.map(\.identifier.rawValue)
                    if let from = all.firstIndex(of: "size"), let to = all.firstIndex(of: "date") { list.table.moveColumn(from, toColumn: to) }
                }))
        app.commands.add(
            Command(
                id: "list.debug.dim-selection", title: "Debug: dim the selected entries (a row-style hook)",
                run: { ctx in
                    let urls = Set(ctx.selection.map(\.url))
                    ListViewHooks.shared.rowStyles.remove(id: "debug.dim")
                    ListViewHooks.shared.rowStyles.add(
                        ListRowStyleContribution(id: "debug.dim", style: { urls.contains($0.url) ? ListRowStyle(dimmed: true) : nil }))
                    ListViewHooks.shared.invalidateRowStyles()
                }))
        // what T1 does with tags: an image after the name and the text of the Tags column, both from one row style
        app.commands.add(
            Command(
                id: "list.debug.decorate-selection", title: "Debug: give the selected entries a name accessory and a Tags text (a row-style hook)",
                run: { ctx in
                    let urls = Set(ctx.selection.map(\.url))
                    let dot = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
                    ListViewHooks.shared.rowStyles.remove(id: "debug.decorate")
                    ListViewHooks.shared.rowStyles.add(
                        ListRowStyleContribution(
                            id: "debug.decorate",
                            style: { urls.contains($0.url) ? ListRowStyle(nameAccessory: dot, nameAccessoryLabel: "Debug tag", columnText: [.tags: "Debug tag"]) : nil }))
                    ListViewHooks.shared.invalidateRowStyles()
                }))
        app.commands.add(
            Command(
                id: "list.debug.reveal-last", title: "Debug: reveal the last entry",
                run: { ctx in if let last = ctx.model.paneEntries(ctx.paneID).entries.last { ListViews.handle(for: ctx.paneID)?.reveal(last.url) } }))
    }
}
