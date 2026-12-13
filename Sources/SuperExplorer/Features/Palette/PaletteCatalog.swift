import AppKit
import SuperExplorerCore

/// What the palette can run or go to, read from the live app when it opens.
///
/// **Commands come from the registry**, by way of the menu bar that is built from it: every command with a menu line that can run
/// right now, plus the standard lines every Mac app has (Undo, Select All, Settings…, Hide Sidebar…). A feature that registers a
/// command with a `menu:` placement is listed with no edit here. Of the commands without a menu line (mostly key-only twins,
/// buttons of alerts and test seams) only the few named in `place(ofMenuless:)` are listed.
enum PaletteCatalog {
    /// How to run one listed command.
    enum Action {
        case command(String)
        /// A standard menu line: its action goes up the window's responder chain.
        case menuItem(NSMenuItem)
    }

    struct Entry {
        var command: PaletteCommand
        var action: Action
    }

    static let openCommandID = "palette.open"

    /// The standard lines of the menu bar that are not registry commands (`MenuBuilder`). Quit and the Hide lines are left out.
    private static let standardActions: Set<String> = [
        "undo:", "redo:", "cut:", "copy:", "paste:", "selectAll:", "toggleSidebar:", "toggleTabBar:", "toggleTabOverview:",
        "toggleFullScreen:", "performMiniaturize:", "performZoom:", "moveTabToNewWindow:", "mergeAllWindows:", "arrangeInFront:",
        "showSettings:", "showAbout:",
    ]

    static func commands(for context: CommandContext) -> [Entry] {
        guard let window = context.window.window, let main = NSApp.mainMenu else { return [] }
        var entries: [Entry] = []
        var seen = Set<String>()
        func walk(_ menu: NSMenu, path: [String]) {
            for item in menu.items where !item.isSeparatorItem {
                if let submenu = item.submenu {
                    if submenu !== NSApp.servicesMenu { walk(submenu, path: path + [submenu.title]) }
                    continue
                }
                let menuName = path.joined(separator: " ▸ ")
                if item.action == #selector(CommandDispatcher.performMenuCommand(_:)) {
                    guard let id = item.representedObject as? String, id != openCommandID, let command = context.registry.command(id),
                        !(command.menuHidden?(context) ?? false), CommandDispatcher.shared.isEnabled(command, in: context),
                        seen.insert(id).inserted
                    else { continue }
                    entries.append(entry(command, menu: menuName, in: context))
                } else if let action = item.action, !item.isHidden, standardActions.contains(NSStringFromSelector(action)) {
                    let id = "menu.\(NSStringFromSelector(action))"
                    guard !seen.contains(id), isEnabled(item, in: window) else { continue }
                    seen.insert(id)
                    // read AFTER validating: that is when "Undo" becomes "Undo Rename" and "Hide Sidebar" becomes "Show Sidebar"
                    let modifiers = item.keyEquivalentModifierMask
                    var shortcut = ShortcutGlyphs.text(
                        key: item.keyEquivalent, control: modifiers.contains(.control), option: modifiers.contains(.option),
                        shift: modifiers.contains(.shift), command: modifiers.contains(.command))
                    // Enter Full Screen is fn F (the globe key)
                    if modifiers.contains(.function), !shortcut.isEmpty { shortcut = "fn " + shortcut }
                    entries.append(
                        Entry(command: PaletteCommand(id: id, title: item.title, menu: menuName, shortcut: shortcut), action: .menuItem(item)))
                }
            }
        }
        for top in main.items {
            guard let submenu = top.submenu, submenu !== NSApp.helpMenu else { continue }
            walk(submenu, path: [submenu.title])
        }
        for command in context.registry.commands.items where command.menu == nil && !seen.contains(command.id) {
            guard let menu = place(ofMenuless: command.id, in: context), CommandDispatcher.shared.isEnabled(command, in: context)
            else { continue }
            entries.append(entry(command, menu: menu, in: context))
        }
        return entries
    }

    /// The few things a user does from the right-click menu or a column header, which have no menu-bar line to be read from:
    /// the menu they would be in, nil for every other command without one.
    private static func place(ofMenuless id: String, in context: CommandContext) -> String? {
        if ["file.open-in-new-tab", "file.open-in-new-window", "file.show-package-contents"].contains(id) {
            return String(localized: "File")
        }
        // the icon view has its own "Sort Icons by …"
        let sort = id.hasPrefix("icon-view.sort.") || (id.hasPrefix("list.sort.") && context.pane.viewMode != "icon")
        return sort ? String(localized: "View") : nil
    }

    private static func entry(_ command: Command, menu: String, in context: CommandContext) -> Entry {
        var title = command.menuTitle?(context) ?? command.title
        // "as Icons" reads on its own out of the View menu
        if command.id.hasPrefix("view.as-") { title = String(localized: "View \(title)") }
        let chord = command.keys ?? command.extraKeys.first
        let shortcut = chord.map {
            ShortcutGlyphs.text(
                key: $0.key, control: $0.modifiers.contains(.control), option: $0.modifiers.contains(.option),
                shift: $0.modifiers.contains(.shift), command: $0.modifiers.contains(.command))
        }
        return Entry(
            command: PaletteCommand(
                id: command.id, title: title, menu: menu, shortcut: shortcut ?? "", isChecked: command.checked?(context) ?? false),
            action: .command(command.id))
    }

    // MARK: standard lines

    /// Who would take this line's action for `window`: the item's own target, else the first one up the responder chain from the
    /// window's first responder. (AppKit's own search starts at the key window — which is the palette while it is open, and no
    /// window at all in an app that is not active.)
    static func target(of item: NSMenuItem, in window: NSWindow) -> AnyObject? {
        guard let action = item.action else { return nil }
        if let target = item.target { return target }
        var responder: NSResponder? = window.firstResponder ?? window
        while let current = responder {
            if current.responds(to: action) { return current }
            responder = current.nextResponder
        }
        let others: [AnyObject?] = [window, window.delegate, window.windowController, NSApp, NSApp.delegate]
        return others.compactMap { $0 }.first { ($0 as? NSObject)?.responds(to: action) == true }
    }

    private static func isEnabled(_ item: NSMenuItem, in window: NSWindow) -> Bool {
        guard let target = target(of: item, in: window) else { return false }
        if let validating = target as? NSMenuItemValidation { return validating.validateMenuItem(item) }
        if let validating = target as? NSUserInterfaceValidations { return validating.validateUserInterfaceItem(item) }
        return true
    }

    // MARK: places

    /// Favorites (the ones that are there) and the folders recently visited.
    static func folders() -> [PaletteFolder] {
        PaletteModel.folders(
            favorites: FavoritesStore.shared.pins.filter { !$0.isMissing }.map { ($0.path, $0.title) },
            recent: PaletteStore.shared.recents.folders, home: AppServices.shared.environment.home.path)
    }

    /// Every open tab of every window, and the controller each id stands for.
    static func tabs(current: BrowserWindowController) -> (tabs: [PaletteTab], controllers: [String: BrowserWindowController]) {
        let home = AppServices.shared.environment.home.path
        var tabs: [PaletteTab] = []
        var controllers: [String: BrowserWindowController] = [:]
        for controller in AppServices.shared.windows.tabGroups.joined() {
            guard let window = controller.window else { continue }
            let id = "tab-\(window.windowNumber)"
            controllers[id] = controller
            tabs.append(
                PaletteTab(
                    id: id, title: window.title,
                    display: PaletteModel.displayPath(controller.context.model.activePane.path.path, home: home),
                    isCurrent: controller === current))
        }
        return (tabs, controllers)
    }
}
