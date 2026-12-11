import AppKit
import SuperExplorerCore

/// Sidebar ▸ Favorites (Home, Desktop, Documents, Downloads, Applications) with real folder icons, plus the Go-menu
/// commands that go to the same folders. Built through the registry exactly like any later feature.
final class FavoritesFeature: Feature {
    /// Finder's own symbols for its default favorites.
    private static let symbols = [
        "home": "house", "desktop": "menubar.dock.rectangle", "documents": "doc", "downloads": "arrow.down.circle",
        "applications": "square.grid.2x2",
    ]

    override class func register(in app: AppRegistry) {
        app.sidebarSections.add(
            SidebarSectionContribution(
                id: "favorites", order: 10, title: String(localized: "Favorites"),
                content: .items { _ in
                    FavoriteSpec.defaults(home: AppServices.shared.environment.home).map { favorite in
                        SidebarItem(
                            id: "favorite.\(favorite.id)", title: favorite.title, symbol: symbols[favorite.id] ?? "folder",
                            url: favorite.url)
                    }
                }))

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
    }
}

extension NSImage {
    func resized(_ side: CGFloat) -> NSImage {
        let copy = (self.copy() as? NSImage) ?? self
        copy.size = NSSize(width: side, height: side)
        return copy
    }
}
