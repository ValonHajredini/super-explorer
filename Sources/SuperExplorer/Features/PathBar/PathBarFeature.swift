import AppKit
import SuperExplorerCore

/// The path bar (View ▸ Show Path Bar, ⌥⌘P): the address bar in the toolbar, an `NSPathControl` between the navigation buttons
/// and the view switch, shown by default (hidden, the window shows its title there instead). Click a crumb to go there; right-click one for that folder's menu (the `folderActions` contributions: Open, Copy Path, and
/// Open in New Tab / Window once the tabs story adds them).
final class PathBarFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.toolbarItems.add(
            ToolbarItemContribution(
                id: PathBarView.itemID, order: 10, placement: .address, label: String(localized: "Path Bar"),
                make: { PathBarView.makeToolbarItem(context: $0) },
                refresh: { item, context in PathBarView.refresh(item, context: context) }))

        app.commands.add(
            Command(
                id: "view.toggle-path-bar", title: String(localized: "Show Path Bar"), keys: KeyChord("cmd+opt+p"), menu: .view(30, order: 1),
                checked: { _ in PathBarSettings.shared.isVisible },
                run: { _ in PathBarSettings.shared.toggle() }))

        // ⌘L (Hap's, and the design's "⌘L to type a path"): the address bar becomes a text field in place — never a sheet. A hidden
        // bar is shown for it; only a toolbar that does not have the bar at all (customised away) leaves Go to Folder's sheet.
        app.commands.add(
            Command(
                id: "go.edit-path", title: String(localized: "Edit Path"), keys: KeyChord("cmd+l"), menu: .go(30, order: 2),
                run: { ctx in PathBarView.edit(in: ctx) }))

        // the folder menu: what a crumb's right-click offers (and what other features add to via the same point)
        app.folderActions.add(
            FolderActionContribution(
                id: "folder.open", order: 10, title: { _ in String(localized: "Open") },
                run: { url, window in
                    window.model.navigate(window.model.activePane.id, to: url)
                }))
        // N2's native tabs and windows (Finder's crumb menu offers the same): right after the source tab / cascaded from its window
        app.folderActions.add(
            FolderActionContribution(
                id: "folder.open-in-new-tab", order: 20, title: { _ in String(localized: "Open in New Tab") },
                run: { url, window in WindowManager.openTab(at: url, from: window.controller) }))
        app.folderActions.add(
            FolderActionContribution(
                id: "folder.open-in-new-window", order: 30, title: { _ in String(localized: "Open in New Window") },
                run: { url, window in WindowManager.openWindow(at: url, from: window.controller) }))
        app.folderActions.add(
            FolderActionContribution(
                id: "folder.copy-path", order: 90, title: { _ in String(localized: "Copy Path") },
                run: { url, _ in PathClipboard.copy(url) }))

        app.testState.add(
            TestStateContribution(id: "pathbar") {
                var state: [String: Any] = ["visible": PathBarSettings.shared.isVisible, "copied": PathClipboard.recorded]
                if let bar = AppServices.shared.windows.focused?.window.flatMap(PathBarView.find(in:)) {
                    state["crumbs"] = bar.crumbTitles
                    state["url"] = bar.shownURL?.path ?? ""
                    state["editing"] = bar.isEditing
                    state["item"] = bar.window?.toolbar?.items.lazy.compactMap { $0.view as? AddressBarItemView }.first?.report ?? [:]
                    state["menuForLastCrumb"] = bar.menuTitles(forCrumb: max(0, bar.crumbTitles.count - 1))
                    state["menuForFirstCrumb"] = bar.menuTitles(forCrumb: 0)
                }
                return state
            })
    }
}

/// The folder menu of a path-bar crumb, built from the `folderActions` contributions (a divider between the open block and the
/// rest). Also the seam for a sidebar row or a folder tile that wants the same lines.
enum FolderMenuBuilder {
    static func menu(for url: URL, in window: WindowContext) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        var lastOrder: Int?
        for action in window.registry.folderActions.items where action.when?(url, window) ?? true {
            // the open block (Open, Open in New Tab / Window) and the rest are separated by a divider
            if let lastOrder, lastOrder < FolderActionContribution.openBlockEnd, action.order >= FolderActionContribution.openBlockEnd {
                menu.addItem(.separator())
            }
            lastOrder = action.order
            menu.addItem(MenuClosureTarget.item(title: action.title(url)) { [weak window] in
                guard let window else { return }
                action.run(url, window)
            })
        }
        return menu
    }
}

/// Copy Path: the folder's path as plain text on the pasteboard. Under `SE_E2E=1` nothing touches the real pasteboard (a test must
/// not overwrite the developer's clipboard): the text is recorded and the test reads it from the driver's `state`.
enum PathClipboard {
    private(set) static var recorded: [String] = []

    static func copy(_ url: URL) {
        if AppServices.shared.environment.isE2E {
            recorded.append(url.path)
        } else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.path, forType: .string)
        }
    }
}
