import AppKit
import SwiftUI
import SuperExplorerCore

/// Finder colour tags (T1): the dots on rows and tiles, the Tags section of the sidebar, "files tagged X" in a pane, File ▸ Tags…
/// and the right-click Tags ▸ submenu. The data is the real Finder tags (`TagStore`, the xattr Finder itself keeps); see CLAUDE.md ▸ Tags.
final class TagsFeature: Feature {
    override class func register(in app: AppRegistry) {
        _ = TagPanes.shared  // registers the pane entry source
        TagsListStyle.install()  // dots after the name and the Tags column in the list view (L1's row-style seam)
        TagSidebarModel.shared.refresh()
        // Get Info's Tags line: coloured chips instead of I1's plain names
        GetInfoSeams.shared.tagsRow = { urls in AnyView(TagsInfoRow(urls: urls)) }

        let hasSelection: @MainActor (CommandContext) -> Bool = { !$0.isEditingText && !$0.selection.isEmpty }

        // MARK: sidebar

        app.sidebarSections.add(
            SidebarSectionContribution(
                id: "tags", order: 40, title: String(localized: "Tags"),
                content: .items { ctx in
                    let active = ctx.model.activePane.taggedFiles
                    return TagSidebarModel.shared.rows.map { tag in
                        SidebarItem(
                            id: "tag:\(tag.name)", title: tag.name, symbol: tag.color == .none ? "circle" : "circle.fill",
                            accessibilityID: "sidebar.tag:\(tag.name)",
                            activate: { ctx in
                                TagPanes.shared.open(tag.name, in: ctx.model.activePane.id, model: ctx.model)
                            },
                            help: String(localized: "Show every file tagged “\(tag.name)”"),
                            tint: tag.color.nsColor ?? .systemGray,
                            isCurrent: active.map { TagNames.same($0, tag.name) } ?? false)
                    }
                },
                isOff: { !PreferencesStore.shared.preferences.showsSection("tags") }))

        // MARK: File ▸ Tags…

        app.commands.add(
            Command(
                id: "tags.edit", order: 60, title: String(localized: "Tags…"), menu: .file(60, order: 1), symbol: "tag", when: hasSelection,
                run: { ctx in TagsPopover.show(for: ctx.selection.map(\.url), in: ctx.window) }))

        // MARK: right-click ▸ Tags ▸ (C1's `lines`, Finder's last block: a submenu of checkmark lines in the tags' colours, then "Tags…")

        app.contextMenuItems.add(
            .lines(id: "tags.menu", order: 1, group: ContextMenuGroup.tags, when: { !$0.selection.isEmpty }) { ctx in
                [tagsMenuLine(ctx)]
            })

        // MARK: leaving a tag's list (Back does it too, through the pane's history)

        app.commands.add(
            Command(
                id: "tags.close", order: 61, title: String(localized: "Close Tag List"), keys: KeyChord("escape"),
                when: { $0.pane.taggedFiles != nil && !$0.isEditingText },
                run: { ctx in TagPanes.shared.close(ctx.paneID, model: ctx.model) }))

        // MARK: the banner above a tag's list

        app.paneTops.add(PaneTopContribution(id: "tags.banner", order: 40, make: { TagListBanner(context: $0) }))

        // MARK: test state

        app.testState.add(
            TestStateContribution(id: "tags") {
                let store = TagStore.shared
                let controller = AppServices.shared.windows.focused
                var pane: Any = NSNull()
                if let model = controller?.context.model {
                    let active = model.activePane
                    pane = [
                        "id": active.id.raw, "tag": active.taggedFiles ?? NSNull(), "canGoBack": active.canGoBack,
                        "count": model.paneEntries(active.id).entries.count, "loading": TagPanes.shared.isLoading(active.id),
                        "opened": TagPanes.shared.opened,
                    ] as [String: Any]
                }
                return [
                    "dots": TagDotsView.snapshot,
                    "store": [
                        "cached": store.cachedCount, "readBatches": store.readBatches, "filesRead": store.filesRead,
                        "writes": store.writes, "rereads": store.rereads, "folders": store.trackedFolders, "listings": store.trackedListingRefreshes,
                        "failures": store.failures, "undoRestores": store.undoRestores,
                    ] as [String: Any],
                    "sidebar": TagSidebarModel.shared.rows.map { ["name": $0.name, "color": $0.color == .none ? "none" : $0.color.englishName] },
                    "sidebarRefreshes": TagSidebarModel.shared.refreshes,
                    "index": TagIndexes.current.kind,
                    "pane": pane,
                    "popover": TagsPopover.current?.snapshot ?? NSNull(),
                    // the Tags ▸ submenu of the last right-click menu: each line's title, state (on / mixed / off) and whether it has its chip
                    "menu": ContextMenuBuilder.lastPopup?.items.first { $0.identifier?.rawValue == "tags.menu" }?.submenu?.items
                        .filter { !$0.isSeparatorItem }.map { ["title": $0.title, "state": stateName($0.state), "hasImage": $0.image != nil] }
                        ?? [] as [[String: Any]],
                ] as [String: Any]
            })
    }

    private static func stateName(_ state: NSControl.StateValue) -> String {
        state == .on ? "on" : (state == .mixed ? "mixed" : "off")
    }

    /// Tags ▸ for the selection: the seven colours (Finder's order, the user's language) and the named tags the selected items wear —
    /// ticked when every selected item has the tag, a dash when some do — then "Tags…". Choosing a line adds the tag to every item
    /// that lacks it, or (every item has it) takes it off every one (`TagCoverage.choosing`; each file is read again as it is written,
    /// so its other tags are kept whatever the menu showed).
    private static func tagsMenuLine(_ ctx: CommandContext) -> ContextMenuLine {
        let store = TagStore.shared
        let urls = ctx.selection.map(\.url)
        let perItem = store.tagsNow(for: urls)
        var tags = store.standard.tags
        for case let file? in perItem {
            for tag in file where !tags.contains(where: { TagNames.same($0.name, tag.name) }) { tags.append(tag) }
        }
        let window = ctx.window.window
        var lines = tags.map { tag -> ContextMenuLine in
            let coverage = TagCoverage.of(tag.name, inPartlyKnown: perItem)
            return ContextMenuLine(
                id: "tags.menu.tag:\(tag.name)", title: tag.name, image: TagImages.chip(for: tag),
                state: coverage == .all ? .on : (coverage == .some ? .mixed : .off),
                run: { Task { await store.apply(coverage.choosing ? .add(tag) : .remove(tag.name), to: urls, alertOn: window) } })
        }
        lines.append(.separator(id: "tags.menu.separator"))
        lines.append(ContextMenuLine(id: "tags.menu.edit", title: String(localized: "Tags…"), symbol: "tag", run: {
            TagsPopover.show(for: urls, in: ctx.window)
        }))
        return ContextMenuLine(id: "tags.menu", title: String(localized: "Tags"), symbol: "tag", submenu: lines)
    }
}
