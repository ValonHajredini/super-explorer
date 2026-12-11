import AppKit
import SuperExplorerCore

/// Finder's right-click menu, block by block (`ContextMenuGroup`), and the lines that are not about opening: Get Info and Compress (held
/// for I1 / I2: they show up by themselves when those stories register `file.get-info` / `file.compress`), Copy as Pathname (⌥, ⌥⌘C),
/// Share ▸ (the system's own menu), Services ▸ (filled by the system), and the background menu's view options — as Icons / List /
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

        // MARK: Share ▸ and Services ▸ — the system's own

        app.contextMenuItems.add(
            .lines(id: "contextmenu.share", order: 10, group: ContextMenuGroup.clipboard, when: hasSelection) { ctx in
                [ServicesSupport.shareLine(for: ctx.selection.map(\.url))]
            })
        app.contextMenuItems.add(
            .lines(id: "contextmenu.services", order: 1, group: ContextMenuGroup.services, when: hasSelection) { _ in
                [ServicesSupport.servicesLine()]
            })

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
    }

    /// Sort By ▸: the keys the sort knows (new keys appear by themselves), the current one ticked, then Ascending / Descending.
    @MainActor
    private static func sortByLine(_ ctx: CommandContext) -> ContextMenuLine {
        let current = ctx.pane.sort
        var lines = SortKey.allCases.map { key in
            ContextMenuLine(
                id: "contextmenu.sort:\(key.rawValue)", title: sortTitle(key), state: current.key == key ? .on : .off,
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

    private static func sortTitle(_ key: SortKey) -> String {
        switch key {
        case .name: String(localized: "Name")
        case .kind: String(localized: "Kind")
        case .dateModified: String(localized: "Date Modified")
        case .size: String(localized: "Size")
        }
    }
}
