import AppKit
import SuperExplorerCore

/// Finder colour tags (T1): the dots on rows and tiles, the Tags section of the sidebar, "files tagged X" in a pane, File ▸ Tags…
/// and the right-click Tags ▸ submenu. The data is the real Finder tags (`TagStore`, the xattr Finder itself keeps); see CLAUDE.md ▸ Tags.
final class TagsFeature: Feature {
    override class func register(in app: AppRegistry) {
        _ = TagPanes.shared  // registers the pane entry source
        TagsListStyle.install()  // dots after the name and the Tags column in the list view (L1's row-style seam)
        TagSidebarModel.shared.refresh()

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
                }))

        // MARK: File ▸ Tags…

        app.commands.add(
            Command(
                id: "tags.edit", order: 60, title: String(localized: "Tags…"), menu: .file(60, order: 1), symbol: "tag", when: hasSelection,
                run: { ctx in TagsPopover.show(for: ctx.selection.map(\.url), in: ctx.window) }))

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
                    ] as [String: Any],
                    "sidebar": TagSidebarModel.shared.rows.map { ["name": $0.name, "color": $0.color == .none ? "none" : $0.color.englishName] },
                    "sidebarRefreshes": TagSidebarModel.shared.refreshes,
                    "index": TagIndexes.current.kind,
                    "pane": pane,
                    "popover": TagsPopover.current?.snapshot ?? NSNull(),
                ] as [String: Any]
            })
    }
}
