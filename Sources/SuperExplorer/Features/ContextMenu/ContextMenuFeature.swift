import AppKit
import SuperExplorerCore

/// Finder's right-click menu, block by block (`ContextMenuGroup`), and the lines that are not about opening: Get Info and Compress (held
/// for I1 / I2: they show up by themselves when those stories register `file.get-info` / `file.compress`), Make Alias (⌃⌘A), Show
/// Original (⌘R), Copy as Pathname (⌥, ⌥⌘C),
/// Share ▸ (the system's own menu), the Services (appended by the system), and the background menu's view options — as Icons / List /
/// Columns, Sort By ▸, Show View Options. The shared build path is `ContextMenuBuilder` (App/); the top block is `OpenWithFeature`.
final class ContextMenuFeature: Feature {
    override class func register(in app: AppRegistry) {
        let typing: @MainActor (CommandContext) -> Bool = { !$0.isEditingText }
        let hasSelection: @MainActor (CommandContext) -> Bool = { !$0.selection.isEmpty }

        // MARK: Get Info, Compress — Finder's second block, owned by I1 / I2: the command decides, the line follows

        app.contextMenuItems.add(
            .forCommand(
                "file.get-info", id: "contextmenu.get-info", order: 1, group: ContextMenuGroup.file, symbol: "info.circle",
                title: { _ in String(localized: "Get Info") }))
        app.contextMenuItems.add(
            .forCommand(
                "file.compress", id: "contextmenu.compress", order: 3, group: ContextMenuGroup.file, symbol: "doc.zipper",
                title: { ContextMenuTitles.compress($0.selection.map(\.name)) }, when: hasSelection))

        // MARK: Make Alias — Finder's File ▸ Make Alias (⌃⌘A), between Duplicate and Quick Look; Show Original after it

        app.commands.add(
            Command(
                id: "file.make-alias", order: 84, title: String(localized: "Make Alias"), keys: KeyChord("ctrl+cmd+a"), menu: .file(20, order: 3),
                symbol: "arrowshape.turn.up.right", when: { typing($0) && !$0.selection.isEmpty }, run: { MakeAlias.run($0) }))
        app.contextMenuItems.add(
            .forCommand(
                "file.make-alias", id: "contextmenu.make-alias", order: 5, group: ContextMenuGroup.file, symbol: "arrowshape.turn.up.right",
                title: { _ in String(localized: "Make Alias") }, when: hasSelection))
        // Show Original (an alias or symbolic link; the command is `OpenWithFeature`'s): Finder puts it right after Make Alias, before
        // Quick Look (Q1's line, order 6). Same order as Make Alias, registered after it — ties keep registration order.
        app.contextMenuItems.add(
            .forCommand(
                "file.show-original", id: "contextmenu.show-original", order: 5, group: ContextMenuGroup.file, symbol: "arrow.turn.up.left",
                title: { _ in String(localized: "Show Original") }, when: { ContextMenuRules.showsShowOriginal($0.selection) }))

        // MARK: Copy as Pathname — the ⌥ alternate of Copy, and Edit ▸ Copy as Pathname (⌥⌘C) beside it

        app.commands.add(
            Command(
                id: "edit.copy-pathname", order: 24, title: String(localized: "Copy as Pathname"), keys: KeyChord("cmd+opt+c"),
                menu: MenuPlacement(menu: .edit, group: 0, isAlternate: true), symbol: "link",
                when: { typing($0) && !$0.selection.isEmpty }, run: { copyAsPathname($0) }))
        app.contextMenuItems.add(
            ContextMenuContribution(
                id: "contextmenu.copy-pathname", order: 1, group: ContextMenuGroup.clipboard,
                title: { ContextMenuTitles.copyAsPathname($0.selection.map(\.name)) }, when: hasSelection, run: { copyAsPathname($0) },
                symbol: "link", alternateOf: "clipboard.ctx.copy"))

        // MARK: Share ▸ — the system's own

        app.contextMenuItems.add(
            .lines(id: "contextmenu.share", order: 10, group: ContextMenuGroup.clipboard, when: hasSelection) { ctx in
                [ServicesSupport.shareLine(for: ctx.selection.map(\.url))]
            })
        // Services: AppKit appends the ones that apply to the selected files to the right-click menu by itself (and fills App ▸ Services),
        // once the app has said which pasteboard types it can hand over — the window controller supplies them (`ServicesSupport`)
        NSApp.registerServicesMenuSendTypes(ServicesSupport.sendTypes, returnTypes: [])

        // MARK: the background menu's view options

        // as Icons / as List / as Columns: whatever views are registered (a placeholder is dimmed, like the toolbar's switch)
        app.contextMenuItems.add(
            .lines(id: "contextmenu.view-modes", order: 1, group: ContextMenuGroup.view, when: { $0.selection.isEmpty }) { ctx in
                ctx.registry.views.items.filter { !$0.isHidden }.map { view in
                    ContextMenuLine(
                        id: "contextmenu.view:\(view.id)", title: String(localized: "as \(view.label)"),
                        state: ctx.pane.viewMode == view.id ? .on : .off, isEnabled: !view.isPlaceholder,
                        run: { ctx.model.setViewMode(ctx.paneID, view.id) })
                }
            })
        app.contextMenuItems.add(
            .lines(id: "contextmenu.sort-by", order: 2, group: ContextMenuGroup.view, when: { $0.selection.isEmpty }) { ctx in
                [sortByLine(ctx)]
            })
        app.contextMenuItems.add(
            .forCommand(
                "view.show-options", id: "contextmenu.show-view-options", order: 3, group: ContextMenuGroup.view, symbol: "slider.horizontal.3",
                title: { _ in String(localized: "Show View Options") }, when: { $0.selection.isEmpty }))

        // MARK: test seam

        // a service is invoked by the system, which a driver cannot do: this asks the window controller for the selection the way a service
        // would (the files on a private pasteboard, in both types) and records what arrived
        app.commands.add(
            Command(
                id: "contextmenu.services.probe", order: 920, title: "Ask for the selection as a service would",
                run: { ctx in ServicesSupport.probe(ctx) }))

        // the real popup, for a moment: what only the system shows (its Services, which images it draws) — see `PopupProbe`
        if AppServices.shared.environment.isE2E {
            app.commands.add(
                Command(id: "contextmenu.popup-probe", order: 921, title: "Show the real right-click menu for a moment", run: { PopupProbe.run($0) }))
        }

        app.testState.add(
            TestStateContribution(id: "contextmenu") {
                let last = ContextMenuBuilder.lastPopup
                let controller = AppServices.shared.windows.focused
                return [
                    "last": last.map(ContextMenuBuilder.describe) ?? [],
                    "lastOutline": last.map(ContextMenuBuilder.outline) ?? [],
                    "lastSelection": ContextMenuBuilder.lastPopupSelection,
                    "popups": ContextMenuBuilder.popupCount,
                    "servicesRequestor": controller?.validRequestor(forSendType: .fileURL, returnType: nil) != nil,
                    "servicesProbe": ServicesSupport.probed,
                    "popupProbe": PopupProbe.result,
                ] as [String: Any]
            })
    }

    /// ⌥ Copy as Pathname: the POSIX paths, one per line, as plain text on the clipboard (Finder's ⌥⌘C).
    @MainActor
    private static func copyAsPathname(_ ctx: CommandContext) {
        let urls = ctx.selection.map(\.url)
        guard !urls.isEmpty else { return }
        let pasteboard = ClipboardState.shared.pasteboard
        pasteboard.clearContents()
        pasteboard.setString(ContextMenuTitles.pathnames(urls), forType: .string)
        ClipboardState.shared.dropStaleCut()  // files that were cut are no longer on the clipboard: their dimming goes now
    }

    /// Sort By ▸: the keys the sort knows (new keys appear by themselves), the current one ticked, then Ascending / Descending.
    @MainActor
    private static func sortByLine(_ ctx: CommandContext) -> ContextMenuLine {
        let current = ctx.pane.sort
        var lines = SortKey.allCases.map { key in
            ContextMenuLine(
                id: "contextmenu.sort:\(key.rawValue)", title: GridSort.label(key), state: current.key == key ? .on : .off,
                run: { ctx.model.setSort(ctx.paneID, SortSpec(key, ascending: current.ascending)) })
        }
        lines.append(.separator(id: "contextmenu.sort.sep"))
        lines.append(
            ContextMenuLine(
                id: "contextmenu.sort:ascending", title: String(localized: "Ascending"), state: current.ascending ? .on : .off,
                run: { ctx.model.setSort(ctx.paneID, SortSpec(current.key, ascending: true)) }))
        lines.append(
            ContextMenuLine(
                id: "contextmenu.sort:descending", title: String(localized: "Descending"), state: current.ascending ? .off : .on,
                run: { ctx.model.setSort(ctx.paneID, SortSpec(current.key, ascending: false)) }))
        return ContextMenuLine(id: "contextmenu.sort-by", title: String(localized: "Sort By"), symbol: "arrow.up.arrow.down", submenu: lines)
    }
}
