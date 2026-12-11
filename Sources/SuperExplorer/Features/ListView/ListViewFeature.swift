import AppKit
import SuperExplorerCore

/// The details list: the `views` contribution with id `list` (Name · Date Modified · Kind · Size by default, Finder's other
/// columns on request), an `NSTableView`. Sorting, column choices and what each folder remembered are L1's.
final class ListViewFeature: Feature {
    static func columnCommandID(_ column: ListColumnID) -> String { "list.column.\(column.rawValue)" }
    static func sortCommandID(_ key: SortKey) -> String { "list.sort.\(key.rawValue)" }

    override class func register(in app: AppRegistry) {
        app.addView(
            ViewContribution(
                id: "list", order: 20, label: String(localized: "List"), symbol: "list.bullet",
                factory: { ListViewController(context: $0) }))

        // View ▸ as List (⌘2): the list is this feature's view, so its menu line is too. One group for the view lines, in Finder's
        // order: icons (10, 1) is V1's, list (10, 2) ours, columns (10, 3) V2's, gallery (10, 4) V3's
        app.commands.add(
            Command(
                id: "view.as-list", title: "as List", keys: KeyChord("cmd+2"), menu: .view(10, order: 2), symbol: "list.bullet",
                checked: { $0.pane.viewMode == "list" },
                run: { $0.model.setViewMode($0.paneID, "list") }))

        // a cut item (⌘X, F1's clipboard) is drawn faded until it is pasted: a row style, redrawn whenever the cut marks change
        ListViewHooks.shared.rowStyles.remove(id: "clipboard.cut")
        ListViewHooks.shared.rowStyles.add(
            ListRowStyleContribution(id: "clipboard.cut", style: { ClipboardState.shared.isCut($0.url) ? ListRowStyle(dimmed: true) : nil }))
        NotificationCenter.default.addObserver(forName: ClipboardState.cutMarksDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ListViewHooks.shared.invalidateRowStyles() }
        }

        // remembers each folder's sort for every pane of every window (invisible: it only watches the model)
        app.overlays.add(OverlayContribution(id: "list.folder-memory", make: { FolderMemoryController(context: $0) }))

        // Finder's column menu lines, as commands (menu lines, the test driver and the palette run the same thing)
        for column in ListColumnID.allCases where column.canHide {
            app.commands.add(
                Command(
                    id: columnCommandID(column), title: column.title,
                    when: { $0.pane.viewMode == "list" },
                    checked: { ListSettingsStore.shared.settings.columns(for: $0.path.path).isVisible(column) },
                    run: { ListSettingsStore.shared.toggleColumn(column, for: $0.path) }))
        }

        // View ▸ Sort By, as commands: the same rule as a header click — a new key starts in its own direction, the same key reverses
        for key in SortKey.allCases {
            app.commands.add(
                Command(
                    id: sortCommandID(key), title: String(localized: "Sort by \(ListColumnID(sortKey: key)?.title ?? key.rawValue)"),
                    checked: { $0.pane.sort.key == key },
                    run: { ctx in
                        let current = ctx.pane.sort
                        let next = current.key == key ? SortSpec(key, ascending: !current.ascending) : SortSpec.firstClick(on: key)
                        ctx.model.setSort(ctx.paneID, next)
                    }))
        }

        app.testState.add(TestStateContribution(id: "list") { ListTestState.snapshot() })
        if AppServices.shared.environment.isE2E { ListTestState.registerDebugCommands(in: app) }
    }
}
