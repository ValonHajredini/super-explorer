import AppKit
import SuperExplorerCore

/// Tabs (N2): the system's native window tabs. ⌘T opens a tab on the folder you are in (`newWindowForTab:` — the "+" button
/// of the tab bar — does the same), ⌘W closes it, ⇧⌘[ / ⇧⌘] and ⌃Tab / ⌃⇧Tab switch. Show Tab Bar, Merge All Windows and
/// Move Tab to New Window come from the system's own menus. A tab is a window controller with its own `BrowserModel`;
/// opening one from code is `ctx.window.openInNewTab(url)` (`Features/Windows/WindowManager`).
final class TabsFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.commands.add(
            Command(
                id: "tab.new", order: 2, title: String(localized: "New Tab"), keys: KeyChord("cmd+t"), menu: .file(1, order: 9),
                symbol: "plus.square.on.square",
                run: { ctx in WindowManager.newTab(from: ctx.window) }))

        // ⌘W: the tab you are looking at (the window, when it is the only tab — the title says which)
        app.commands.add(
            Command(
                id: "tab.close", order: 1, title: String(localized: "Close Window"), keys: KeyChord("cmd+w"), menu: .file(90, order: 1),
                menuTitle: { ctx in Tabs.count(in: ctx.window) > 1 ? String(localized: "Close Tab") : String(localized: "Close Window") },
                run: { ctx in
                    // ⌘W in an auxiliary window (a Get Info window) closes that window, not the browser tab behind it
                    // (`isKeyWindow` of each window, not `NSApp.keyWindow`: an app that is not active, as under e2e, has none)
                    if let aux = NSApp.windows.first(where: { $0.isKeyWindow && Tabs.isCloseableAuxiliary($0) }) {
                        aux.performClose(nil)
                    } else {
                        ctx.window.window?.performClose(nil)
                    }
                }))

        // Window ▸ Show Previous / Next Tab, in the system's order (Finder, Safari, TextEdit: Previous first). ⌃Tab is what the
        // system uses; ⇧⌘] / ⇧⌘[ are the same as Finder, Safari and Terminal. The ⌃Tab chords are in `extraKeys` too: the key
        // router sees a key before any view does, so the list (type-select, the key-view loop) can never take it first.
        app.commands.add(
            Command(
                id: "tab.next", order: 3, title: String(localized: "Show Next Tab"), keys: KeyChord("ctrl+tab"),
                extraKeys: [KeyChord("cmd+shift+]"), KeyChord("ctrl+tab")].compactMap { $0 }, menu: .window(20, order: 2),
                when: { Tabs.count(in: $0.window) > 1 }, run: { ctx in Tabs.select(offset: 1, in: ctx.window) }))
        app.commands.add(
            Command(
                id: "tab.previous", order: 4, title: String(localized: "Show Previous Tab"), keys: KeyChord("ctrl+shift+tab"),
                // a real ⌃⇧Tab carries the back-tab character, the driver and the menu spell it Tab + Shift
                extraKeys: [KeyChord("cmd+shift+["), KeyChord("ctrl+shift+tab"), KeyChord(key: "\u{19}", modifiers: [.control, .shift])]
                    .compactMap { $0 },
                menu: .window(20, order: 1),
                when: { Tabs.count(in: $0.window) > 1 }, run: { ctx in Tabs.select(offset: -1, in: ctx.window) }))

        // Open the selected folder(s) in new tabs / a new window (context menu: Finder's "Open in New Tab" / "…Window").
        app.commands.add(
            Command(
                id: "file.open-in-new-tab", order: 20, title: String(localized: "Open in New Tab"), symbol: "plus.square.on.square",
                when: { !$0.selection.filter(\.isDirectory).isEmpty },
                run: { ctx in Tabs.openFolders(ctx.selection, in: ctx, as: .tab) }))
        app.commands.add(
            Command(
                id: "file.open-in-new-window", order: 21, title: String(localized: "Open in New Window"), symbol: "macwindow.badge.plus",
                when: { !$0.selection.filter(\.isDirectory).isEmpty },
                run: { ctx in Tabs.openFolders(ctx.selection, in: ctx, as: .window) }))
        app.contextMenuItems.add(
            ContextMenuContribution(
                id: "tabs.open-in-new-tab", order: 3, group: 1,
                title: { ContextMenuTitles.openInNewTab(count: $0.selection.count) }, when: { Tabs.isOnlyFolders($0.selection) },
                run: { ctx in Tabs.openFolders(ctx.selection, in: ctx, as: .tab) }, symbol: "plus.square.on.square"))
        app.contextMenuItems.add(
            ContextMenuContribution(
                id: "tabs.open-in-new-window", order: 4, group: 1,
                title: { ContextMenuTitles.openInNewWindow(count: $0.selection.count) }, when: { Tabs.isOnlyFolders($0.selection) },
                run: { ctx in Tabs.openFolders(ctx.selection, in: ctx, as: .window) }, symbol: "macwindow.badge.plus"))

        // TB2: where the focused window's first tab starts and why (strip coordinates, top-left origin like the elements' frames)
        app.testState.add(
            TestStateContribution(id: "tabs") {
                guard let strip = AppServices.shared.windows.focused?.tabStrip else { return [:] }
                return ["strip": strip.leadingReport]
            })
    }
}

/// A window that is not a browser window but closes with ⌘W (a Get Info window, the Inspector) — adopted by its window controller
/// or by the window itself. ⌘W goes through the File menu's `tab.close`, which acts on the browser window behind the key window
/// unless the key window says so.
protocol CloseableAuxiliaryWindow: AnyObject {}

/// The Settings window closes on ⌘W like any app's — not the browser tab behind it.
extension SettingsWindowController: CloseableAuxiliaryWindow {}

enum Tabs {
    /// `window` closes by itself on ⌘W (`CloseableAuxiliaryWindow`, on the window or its controller).
    static func isCloseableAuxiliary(_ window: NSWindow) -> Bool {
        window is CloseableAuxiliaryWindow || window.windowController is CloseableAuxiliaryWindow
    }

    enum Target { case tab, window }

    /// How many tabs the window of `context` has (1 = no tab bar).
    static func count(in context: WindowContext) -> Int {
        guard let controller = context.controller else { return 1 }
        return AppServices.shared.windows.tabs(of: controller).count
    }

    /// Show the tab `offset` places from the one showing, wrapping round the ends. Done here rather than with `selectNextTab:`, which
    /// AppKit only honours for a tab window that is the key window and has been on screen (a restored window's other tabs have not).
    static func select(offset: Int, in context: WindowContext) {
        guard let controller = context.controller else { return }
        let tabs = AppServices.shared.windows.tabs(of: controller)
        guard tabs.count > 1, let index = tabs.firstIndex(where: { AppServices.shared.windows.selectedTab(of: controller) === $0 }) else { return }
        WindowManager.show(tabs[(index + offset + tabs.count) % tabs.count])
    }

    /// A selection of folders only (so "Open in New Tab" makes sense for every item).
    static func isOnlyFolders(_ selection: [FileEntry]) -> Bool {
        !selection.isEmpty && selection.allSatisfy(\.isDirectory)
    }

    /// Open every folder of `entries` in its own tab (the last one in front) or window. Files in the list are left alone.
    static func openFolders(_ entries: [FileEntry], in ctx: CommandContext, as target: Target) {
        let folders = entries.filter(\.isDirectory)
        // each one goes after / below the previous, so the order of the selection is the order of the tabs
        var anchor = ctx.window.controller
        for (index, folder) in folders.enumerated() {
            switch target {
            case .tab: anchor = WindowManager.openTab(at: folder.url, from: anchor, activate: index == folders.count - 1)
            case .window: anchor = WindowManager.openWindow(at: folder.url, from: anchor)
            }
        }
    }
}
