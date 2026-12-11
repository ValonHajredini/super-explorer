import AppKit
import SuperExplorerCore

/// Sidebar ▸ Favorites: Home, Desktop, Documents, Downloads and Applications until you change the list, then the folders
/// you pinned — drag a folder in (a line shows where), File ▸ Add to Sidebar (⌃⌘T), or right-click ▸ Add to Sidebar; drag
/// to reorder; right-click ▸ Remove from Sidebar. A pin whose folder is gone is dimmed, and clicking it offers to remove it.
/// Plus the Go-menu commands that go to the standard folders. Built through the registry exactly like any later feature.
final class FavoritesFeature: Feature {
    override class func register(in app: AppRegistry) {
        let store = FavoritesStore.shared
        store.start()

        app.sidebarSections.add(
            SidebarSectionContribution(
                id: "favorites", order: 10, title: String(localized: "Favorites"),
                content: .items { _ in FavoritesStore.shared.pins.map(sidebarItem(for:)) },
                reorder: { offsets, destination in FavoritesStore.shared.move(fromOffsets: offsets, toOffset: destination) },
                dropURLs: { urls, index, _ in
                    // files and already-pinned folders pin nothing: the system's "can't do that" sound, as Finder's sidebar does
                    if FavoritesStore.shared.add(urls, at: index).isEmpty { NSSound.beep() }
                },
                emptyHint: String(localized: "Drag folders here")))

        // File ▸ Add to Sidebar (⌃⌘T): the selected folders, or the folder you are in
        app.commands.add(
            Command(
                id: "favorites.add", order: 100, title: String(localized: "Add to Sidebar"), keys: KeyChord("ctrl+cmd+t"), menu: .file(40, order: 1),
                symbol: "sidebar.left",
                when: { ctx in
                    let targets = PinTargets.folders(selection: ctx.selection, current: ctx.path)
                    return !targets.isEmpty && FavoritesStore.shared.hasUnpinned(targets)
                },
                run: { ctx in FavoritesStore.shared.add(PinTargets.folders(selection: ctx.selection, current: ctx.path)) }))

        // Remove the favourite whose folder this pane shows (the sidebar row's own right-click menu does the same for a row)
        app.commands.add(
            Command(
                id: "favorites.remove", order: 101, title: String(localized: "Remove from Sidebar"),
                when: { ctx in FavoritesStore.shared.isPinned(ctx.path) },
                run: { ctx in FavoritesStore.shared.remove(ctx.path.path) }))

        // right-click a folder ▸ Add to Sidebar
        app.contextMenuItems.add(
            ContextMenuContribution(
                id: "favorites.add", order: 41, group: 40, title: { _ in String(localized: "Add to Sidebar") },
                when: { ctx in
                    guard !ctx.selection.isEmpty else { return false }
                    let targets = PinTargets.folders(selection: ctx.selection, current: ctx.path)
                    return !targets.isEmpty && FavoritesStore.shared.hasUnpinned(targets)
                },
                run: { ctx in FavoritesStore.shared.add(PinTargets.folders(selection: ctx.selection, current: ctx.path)) }))

        // Go ▸ Home / Desktop / Documents / Downloads / Applications (Finder's shortcuts)
        let titles = [
            "home": String(localized: "Home"), "desktop": String(localized: "Desktop"), "documents": String(localized: "Documents"),
            "downloads": String(localized: "Downloads"), "applications": String(localized: "Applications"),
        ]
        let shortcuts: [(id: String, keys: String, order: Int)] = [
            ("home", "cmd+shift+h", 10), ("desktop", "cmd+shift+d", 11), ("documents", "cmd+shift+o", 12),
            ("downloads", "cmd+opt+l", 13), ("applications", "cmd+shift+a", 14),
        ]
        for shortcut in shortcuts {
            app.commands.add(
                Command(
                    id: "go.\(shortcut.id)", title: titles[shortcut.id] ?? shortcut.id,
                    keys: KeyChord(shortcut.keys), menu: .go(20, order: shortcut.order),
                    run: { ctx in
                        guard let favorite = FavoriteSpec.defaults(home: ctx.services.environment.home).first(where: { $0.id == shortcut.id })
                        else { return }
                        ctx.model.navigate(ctx.paneID, to: favorite.url)
                    }))
        }

        app.testState.add(
            TestStateContribution(id: "favorites") {
                let store = FavoritesStore.shared
                return [
                    "items": store.pins.map { ["path": $0.path, "title": $0.title, "missing": $0.isMissing, "symbol": $0.symbol] as [String: Any] },
                    "isDefault": store.isDefault, "saved": store.hasSavedFile,
                ] as [String: Any]
            })
    }

    private static func sidebarItem(for pin: FavoritesStore.Pin) -> SidebarItem {
        let remove = SidebarMenuItem(id: "favorites.remove", title: String(localized: "Remove from Sidebar")) { _ in FavoritesStore.shared.remove(pin.path) }
        var item = SidebarItem(
            id: "favorite.\(pin.id)", title: pin.title, symbol: pin.symbol, accessibilityID: "sidebar:\(pin.path)",
            isDimmed: pin.isMissing, menu: [remove])
        if pin.isMissing {
            // a folder that is gone is not somewhere to go: the click offers to remove the pin instead
            item.help = String(localized: "Not found")
            item.activate = { ctx in offerRemoval(of: pin, in: ctx) }
        } else {
            item.url = pin.url
        }
        return item
    }

    /// Clicking a pin whose folder is gone: say so and offer to take it off the list.
    private static func offerRemoval(of pin: FavoritesStore.Pin, in ctx: WindowContext) {
        PlainAlert.present(
            on: ctx.window, title: String(localized: "“\(pin.title)” can’t be found."),
            detail: String(localized: "It may have been moved to the Trash or deleted, or the disk it is on may not be connected."),
            buttons: [String(localized: "Remove from Sidebar"), String(localized: "Cancel")]
        ) { choice in
            if choice == 0 { FavoritesStore.shared.remove(pin.path) }
        }
    }
}
