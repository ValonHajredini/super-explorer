import AppKit
import SuperExplorerCore

/// Back / Forward / Enclosing Folder / Go to Folder / Open: the Go menu, File ▸ Open, the toolbar's navigation buttons and the
/// shortcuts (⌘[ ⌘] ⌘↑ ⇧⌘G ⌘O, plus ⌘↓ and Return which also open), the mouse's back / forward buttons and the two-finger
/// swipe. Back and Forward bring a folder back as it was left (selection, scroll position — see `PaneState.historyMemory`);
/// holding either button down — or right-clicking it — shows the history.
final class NavigationFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.commands.add(
            Command(
                id: "go.back", title: String(localized: "Back"), keys: KeyChord("cmd+["), menu: .go(10, order: 1), symbol: "chevron.left",
                when: { $0.pane.canGoBack },
                run: {
                    keepTypedName(in: $0)
                    $0.model.goBack($0.paneID)
                }))
        app.commands.add(
            Command(
                id: "go.forward", title: String(localized: "Forward"), keys: KeyChord("cmd+]"), menu: .go(10, order: 2), symbol: "chevron.right",
                when: { $0.pane.canGoForward },
                run: {
                    keepTypedName(in: $0)
                    $0.model.goForward($0.paneID)
                }))
        app.commands.add(
            Command(
                id: "go.enclosing", title: String(localized: "Enclosing Folder"), keys: KeyChord("cmd+up"), menu: .go(10, order: 3), symbol: "arrow.up",
                when: { $0.pane.canGoUp }, run: { $0.model.goUp($0.paneID) }))
        // Finder's ⇧⌘G: a sheet to type or paste a path (⌘L types it in the path bar itself — the path bar feature's `go.edit-path`)
        app.commands.add(
            Command(
                id: "go.to-folder", title: String(localized: "Go to Folder…"), keys: KeyChord("cmd+shift+g"),
                menu: .go(30, order: 1), symbol: "folder",
                run: { GoToFolder.present(in: $0) }))
        app.commands.add(
            Command(
                id: "file.open", title: String(localized: "Open"), keys: KeyChord("cmd+o"),
                extraKeys: [KeyChord("cmd+down")!, KeyChord("return")!, KeyChord("enter")!].compactMap { $0 },
                menu: .file(10, order: 1),
                when: { !$0.selection.isEmpty }, run: { Opening.open($0.selection, in: $0) }))

        app.toolbarItems.add(
            ToolbarItemContribution(
                id: "nav", order: 10, placement: .navigation, label: String(localized: "Navigation"),
                make: { NavigationToolbar.makeGroup(context: $0) }, refresh: nil))

        app.paneGestures.add(PaneSwipe.contribution)
        MouseNavigation.install()
        HistoryRightClick.install()

        // the title's menu is the system's to open, so a test chooses in it through these (no menu line: not in ⌘K either)
        app.commands.add(
            Command(
                id: "navigation.test.title-menu-parent", order: 940, title: "Choose the parent in the title menu",
                run: { ctx in ctx.window.controller?.chooseInTitleMenu { _ in 1 } }))
        app.commands.add(
            Command(
                id: "navigation.test.title-menu-top", order: 941, title: "Choose the disk in the title menu",
                run: { ctx in ctx.window.controller?.chooseInTitleMenu { $0 - 1 } }))

        // what the e2e asserts on: the history menus' lines, the proxy icon and the title menu's lines
        app.testState.add(
            TestStateContribution(id: "navigation") {
                let controller = AppServices.shared.windows.focused
                var state: [String: Any] = [:]
                if let group = controller?.window?.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "nav" }) as? NSToolbarItemGroup {
                    for case let item as NSMenuToolbarItem in group.subitems {
                        if let history = item.historyMenu {
                            let key = item.itemIdentifier.rawValue == "go.back" ? "back" : "forward"
                            state[key + "Menu"] = history.titles()
                            state[key + "MenuOpened"] = history.timesOpened
                        }
                    }
                }
                state["rightClickMenus"] = HistoryRightClick.recorded
                state["representedURL"] = controller?.window?.representedURL?.path ?? ""
                state["titleMenu"] = controller?.titleMenu()?.items.map(\.title) ?? []
                state["goToFolderOpen"] = controller?.window?.attachedSheet != nil
                let gesture = AppRegistry.shared.paneGestures["navigation.swipe"]
                state["swipe"] = [
                    "wantsHorizontalScroll": gesture?.wantsScrollEvents(.horizontal) ?? false,
                    "wantsVerticalScroll": gesture?.wantsScrollEvents(.vertical) ?? false,
                ]
                state["mouse"] = MouseNavigation.testState  // MS1: which buttons, and every extra-button event / swipe that arrived
                return state
            })
    }

    /// Back / Forward while a name is being typed keeps the name (Finder), by ending the edit BEFORE the folder is left: left to
    /// the reload that follows, the rename would be cancelled and what was typed thrown away (MS1: a mouse button pressed mid-rename).
    private static func keepTypedName(in ctx: CommandContext) {
        if SplitActions.finishEditing(in: ctx.window) { SplitActions.focusActivePane(in: ctx.window) }
    }
}

/// What "open" means for a selection: one folder → go into it; files and packages → their default app. (Several folders
/// open as tabs / windows once those exist.)
enum Opening {
    static func open(_ entries: [FileEntry], in ctx: CommandContext) {
        // the rule — and what an alias / symbolic link opens (its original) — is `OpenPlan` (Core), carried out by `LinkOpening` (C1)
        LinkOpening.open(entries, in: ctx)
    }
}
