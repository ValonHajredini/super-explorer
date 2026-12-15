import AppKit

/// Builds the menu bar: the standard Apple layout — App (About, Settings…, Services, Hide, Quit), File, Edit, View, Go, Window,
/// Help — with **Finder's shortcuts**. File / View / Go (and what a feature adds to Edit / Window) come from the registered
/// commands' `menu` placements, ordered by (group, order) with a divider between groups. The standard items every Mac app has
/// are built in here and route through the responder chain (`undo:`, `cut:`, `copy:`, `paste:`, `selectAll:`, `toggleSidebar:`,
/// `performClose:`…), so they work wherever the system or a view implements them and dim themselves where nothing does.
/// The Window and Help menus are the system-managed ones (`NSApp.windowsMenu` / `NSApp.helpMenu`: window list, tiling,
/// Help's search field come for free). Every title goes through `String(localized:)`.
enum MenuBuilder {
    static func buildMainMenu(registry: AppRegistry, dispatcher: CommandDispatcher) -> NSMenu {
        let main = NSMenu(title: "Main")
        main.autoenablesItems = true

        let appName = (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? ProcessInfo.processInfo.processName
        addTopLevel(main, title: appName, menu: appMenu(named: appName))

        for placement in MenuPlacement.Menu.allCases {
            let menu = NSMenu(title: placement.title)
            menu.autoenablesItems = true
            if placement == .edit { addEditBuiltins(menu, alternates: alternates(in: registry), dispatcher: dispatcher) }
            addCommands(for: placement, to: menu, registry: registry, dispatcher: dispatcher)
            switch placement {
            case .file:
                // Close Tab / Close Window (⌘W, ⇧⌘W) are commands of Features/Tabs and Features/Windows
                break
            case .view:
                if !menu.items.isEmpty { menu.addItem(.separator()) }
                // the system's own tab overview (NSWindow answers it). No "Show Tab Bar": the tabs in the title bar always show (TB1)
                let overview = menu.addItem(
                    withTitle: String(localized: "Show All Tabs"), action: #selector(NSWindow.toggleTabOverview(_:)), keyEquivalent: "\\")
                overview.keyEquivalentModifierMask = [.command, .shift]
                // `toggleSidebar:` goes to the split view controller, which also flips this title to "Show Sidebar" / "Hide Sidebar"
                let sidebar = menu.addItem(
                    withTitle: String(localized: "Hide Sidebar"), action: #selector(NSSplitViewController.toggleSidebar(_:)), keyEquivalent: "s")
                sidebar.keyEquivalentModifierMask = [.command, .control]
                menu.addItem(.separator())
                // AppKit attaches its own hidden alternates (the Globe-key variants) to this item
                let fullScreen = menu.addItem(
                    withTitle: String(localized: "Enter Full Screen"), action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
                fullScreen.keyEquivalentModifierMask = [.command, .control]
            case .window:
                let fromCommands = menu.items
                menu.removeAllItems()
                menu.addItem(withTitle: String(localized: "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
                menu.addItem(withTitle: String(localized: "Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
                if !fromCommands.isEmpty {
                    menu.addItem(.separator())
                    fromCommands.forEach { menu.addItem($0) }
                }
                // the system's own tab items, as in Finder and Safari (NSWindow answers them)
                menu.addItem(
                    withTitle: String(localized: "Move Tab to New Window"), action: #selector(NSWindow.moveTabToNewWindow(_:)), keyEquivalent: "")
                menu.addItem(withTitle: String(localized: "Merge All Windows"), action: #selector(NSWindow.mergeAllWindows(_:)), keyEquivalent: "")
                menu.addItem(.separator())
                menu.addItem(withTitle: String(localized: "Bring All to Front"), action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
                NSApp.windowsMenu = menu
            default:
                break
            }
            addTopLevel(main, title: placement.title, menu: menu)
        }

        // an (empty) Help menu is all AppKit needs to add its search field
        let help = NSMenu(title: String(localized: "Help"))
        addTopLevel(main, title: String(localized: "Help"), menu: help)
        NSApp.helpMenu = help
        return main
    }

    private static func appMenu(named appName: String) -> NSMenu {
        let menu = NSMenu(title: appName)
        // the system's About panel, filled in by Features/About (name, version + build, credits, copyright)
        let about = menu.addItem(withTitle: String(localized: "About \(appName)"), action: #selector(AppDelegate.showAbout(_:)), keyEquivalent: "")
        about.target = NSApp.delegate
        // X19: looks for a new version and shows Settings ▸ Updates (`Features/Updates`)
        let updates = menu.addItem(withTitle: String(localized: "Check for Updates…"), action: #selector(AppDelegate.checkForUpdates(_:)), keyEquivalent: "")
        updates.target = NSApp.delegate
        menu.addItem(.separator())
        let settings = menu.addItem(withTitle: String(localized: "Settings…"), action: #selector(AppDelegate.showSettings(_:)), keyEquivalent: ",")
        settings.target = NSApp.delegate
        menu.addItem(.separator())
        let services = NSMenuItem(title: String(localized: "Services"), action: nil, keyEquivalent: "")
        let servicesMenu = NSMenu(title: String(localized: "Services"))
        services.submenu = servicesMenu
        NSApp.servicesMenu = servicesMenu
        menu.addItem(services)
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Hide \(appName)"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = menu.addItem(
            withTitle: String(localized: "Hide Others"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(withTitle: String(localized: "Show All"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Quit \(appName)"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }

    private static func addTopLevel(_ main: NSMenu, title: String, menu: NSMenu) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        main.addItem(item)
    }

    /// Standard Edit items: responder-chain selectors, so a text field edits natively and the file list implements
    /// `copy:` / `paste:` … when its story arrives (until then they are dimmed).
    private static func addEditBuiltins(_ menu: NSMenu, alternates: [Command], dispatcher: CommandDispatcher) {
        menu.addItem(withTitle: String(localized: "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = menu.addItem(withTitle: String(localized: "Redo"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        menu.addItem(withTitle: String(localized: "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        // ⌥ alternates of Copy (Copy as Pathname ⌥⌘C) have to sit right behind it
        for command in alternates { menu.addItem(commandItem(command, dispatcher: dispatcher, isAlternate: true)) }
        menu.addItem(withTitle: String(localized: "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        menu.addItem(withTitle: String(localized: "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    }

    /// The commands that are ⌥ alternates of the Edit menu's Copy.
    private static func alternates(in registry: AppRegistry) -> [Command] {
        registry.commands.items.filter { $0.menu?.menu == .edit && $0.menu?.isAlternate == true }
    }

    private static func commandItem(_ command: Command, dispatcher: CommandDispatcher, isAlternate: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: command.title, action: #selector(CommandDispatcher.performMenuCommand(_:)), keyEquivalent: command.keys?.key ?? "")
        item.keyEquivalentModifierMask = command.keys?.modifiers ?? []
        item.target = dispatcher
        item.representedObject = command.id
        item.isAlternate = isAlternate
        return item
    }

    private static func addCommands(for placement: MenuPlacement.Menu, to menu: NSMenu, registry: AppRegistry, dispatcher: CommandDispatcher) {
        let commands = registry.commands.items
            .filter { $0.menu?.menu == placement && $0.menu?.isAlternate != true }
            .sorted { a, b in
                let (pa, pb) = (a.menu!, b.menu!)
                if pa.group != pb.group { return pa.group < pb.group }
                return pa.order != pb.order ? pa.order < pb.order : a.order < b.order
            }
        var lastGroup: Int?
        if placement == .edit, !commands.isEmpty { menu.addItem(.separator()) }
        // a command with a `submenu` name goes into that submenu (View ▸ Split ▸ …), which sits where its first command would
        var submenus: [String: (menu: NSMenu, lastGroup: Int)] = [:]
        for command in commands {
            if let name = command.menu!.submenu {
                var entry = submenus[name]
                if entry == nil {
                    if let last = lastGroup, last != command.menu!.group { menu.addItem(.separator()) }
                    lastGroup = command.menu!.group
                    let line = NSMenuItem(title: name, action: nil, keyEquivalent: "")
                    let sub = NSMenu(title: name)
                    sub.autoenablesItems = true
                    line.submenu = sub
                    menu.addItem(line)
                    entry = (sub, command.menu!.group)
                }
                if entry!.lastGroup != command.menu!.group { entry!.menu.addItem(.separator()) }
                entry!.menu.addItem(commandItem(command, dispatcher: dispatcher))
                submenus[name] = (entry!.menu, command.menu!.group)
                continue
            }
            if let last = lastGroup, last != command.menu!.group { menu.addItem(.separator()) }
            lastGroup = command.menu!.group
            menu.addItem(commandItem(command, dispatcher: dispatcher))
        }
    }
}
