import AppKit
import SuperExplorerCore

/// Groups of folders (G1): a way of showing folders together, never a folder on disk.
///
/// Select folders and File ▸ New Group with Selection (⌃⌘G) — or right-click ▸ New Group with Selection — and the folders leave the
/// list and become one tile in the "Groups in <folder>" strip above it (`GroupsStrip`, a `paneTops` contribution; the hiding is an
/// `entryFilters` contribution). A tile opens the group in a system popover (`GroupPopoverView`): open a folder, rename the group
/// right there, pick its colour, take a folder out, Ungroup. Groups are also in the sidebar (`Groups`, shown by default, hideable per
/// group), counted in the status bar ("7 items, 3 groups") and in the icon view's header.
///
/// Seams other stories use:
/// - `GroupsStore.shared.followMoves(_:)` — folders went `from` → `to`; `FollowMoves` (U1) calls it. Until U1 is on main the store
///   listens to the `FileJournal` itself.
/// - `GroupDrag` / `GroupDropRules` (Core) — what a folder dropped on a tile or on another folder does; `GroupDrops.swift` wires the drops (D2).
/// - `PaneEntries.filtersDidChange` — post it when an `entryFilters` answer changed without the listing changing.
final class GroupsFeature: Feature {
    override class func register(in app: AppRegistry) {
        GroupsStore.shared.start()

        // D2: ⌥⌘ and a folder dropped on another folder makes a group (D1's folder adapters ask this handler first)
        FolderGestures.handler = GroupDropGesture()

        // the strip above the list
        app.paneTops.add(PaneTopContribution(id: "groups.strip", order: 20) { GroupsStripView(context: $0) })

        // the folders a group holds are not in the list of their folder (not in the column view: there a folder is a path to walk)
        app.entryFilters.add(
            EntryFilterContribution(id: "groups.hide-held", order: 20) { pane in
                guard GroupViews.hidesHeldFolders(viewMode: pane.viewMode) else { return nil }
                let hidden = GroupsStore.shared.book.hiddenKeys(in: pane.path.path)
                guard !hidden.isEmpty else { return nil }
                return { entries in entries.filter { !hidden.contains(GroupBook.key($0.url.path)) } }
            })

        // "7 items, 3 groups" in the status bar and the icon view's header
        StatusBarSeams.shared.groupCount = { context in GroupsActions.visibleCount(in: context.pane) }
        IconViewSeams.groupCount = { pane in GroupsActions.visibleCount(in: pane) }

        // File ▸ New Group with Selection (⌃⌘G — the owner's decision, docs/plan/slices.md: the design's ⇧⌘G is Finder's Go to Folder,
        // and ⌃⌘N stays free for Finder's own New Folder with Selection) and the right-click menu
        app.commands.add(
            Command(
                id: "groups.new", order: 100, title: String(localized: "New Group with Selection"), keys: KeyChord("ctrl+cmd+g"),
                menu: .file(5, order: 4), symbol: "square.stack.3d.up",
                when: { GroupsActions.canMakeGroup($0) },
                menuTitle: { GroupText.newGroupTitle(folders: GroupsActions.selectedFolders($0).count) },
                run: { GroupsActions.newGroup($0) }))
        app.contextMenuItems.add(
            ContextMenuContribution(
                id: "groups.new", order: 42, group: 40,
                title: { GroupText.newGroupTitle(folders: GroupsActions.selectedFolders($0).count) },
                when: { GroupsActions.canMakeGroup($0) },
                run: { GroupsActions.newGroup($0) }))

        // the sidebar: Groups, between Favorites and Locations; a row opens its group over its folder
        app.sidebarSections.add(
            SidebarSectionContribution(
                id: "groups", order: 20, title: String(localized: "Groups"),
                content: .items { context in
                    let open = GroupsWindowState.state(for: context).openGroupID
                    return GroupsStore.shared.groups.filter(\.showInSidebar).map { sidebarItem(for: $0, open: open) }
                },
                hidesWhenEmpty: true,
                isOff: { !PreferencesStore.shared.preferences.showsSection("groups") }))

        app.testState.add(TestStateContribution(id: "groups") { GroupsProbe.snapshot() })
        if AppServices.shared.environment.isE2E { GroupsProbe.registerE2ECommands(in: app) }
    }

    private static func sidebarItem(for group: FolderGroup, open: String?) -> SidebarItem {
        let hide = SidebarMenuItem(id: "groups.hide", title: String(localized: "Hide from Sidebar")) { _ in
            GroupsStore.shared.setShowInSidebar(group.id, false)
        }
        let ungroup = SidebarMenuItem(id: "groups.ungroup", title: String(localized: "Ungroup")) { _ in
            GroupsStore.shared.ungroup(group.id)
        }
        let parent = PathUtil.folderTitle(PathUtil.url(group.parent), rootName: String(localized: "Macintosh HD"))
        // a group whose folder is away (its disk is not connected) is dimmed and opens nothing — it is kept, and back with the disk
        let away = GroupsStore.shared.isAway(group)
        var item = SidebarItem(
            id: "group.\(group.id)", title: group.name, icon: group.color.dotImage, accessibilityID: "sidebar.group:\(group.id)",
            activate: { if !away { GroupsActions.open(group, in: $0) } },
            isDimmed: away,
            help: away
                ? String(localized: "“\(parent)” is not available. Connect its disk to see this group.")
                : String(localized: "\(GroupText.folderCount(group.folders.count)) · in \(parent)"),
            menu: [
                SidebarMenuItem(id: "groups.open", title: String(localized: "Open Group")) { GroupsActions.open(group, in: $0) },
                hide, ungroup,
            ])
        item.isCurrent = open == group.id
        return item
    }
}
