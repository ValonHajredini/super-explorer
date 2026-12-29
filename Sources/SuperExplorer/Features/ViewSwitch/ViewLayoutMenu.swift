import AppKit
import ObjectiveC
import SuperExplorerCore

/// The toolbar's one **View and layout** pull-down (X25): what the view switch (icons · list · columns · gallery) and the pane layout
/// switch (single · right · down · four) were as two segmented groups, as one stock `NSMenuToolbarItem` with the system's indicator.
/// Its image is the SF Symbol of the active pane's view; its menu has two blocks separated by a divider — the registered views, then the
/// four layouts — with the current view and the current layout ticked.
///
/// Every line **runs the existing command** (`view.as-*`, `split.*`) through the command dispatcher, so ⌘1–4, ⌃⌘1–4, the View menu
/// and the palette stay the one source of truth: the same `when` dims a line, the same `checked` ticks it.
final class ViewLayoutMenu: NSObject, NSMenuDelegate {
    static let itemID = "view-layout"

    /// The command that shows a view (`PaneState.viewMode` → `Command.id`). A view with no entry here (a later one) falls back to the
    /// pane model, still ticked from its own mode.
    static let viewCommands: [String: String] = [
        "icon": "view.as-icons", "list": "view.as-list", "column": "view.as-columns", "gallery": "view.as-gallery",
    ]
    /// The layouts, in the order of View ▸ Split ▸ …, with SP1's symbols.
    static let layoutCommands: [(id: String, symbol: String)] = [
        ("split.single", "rectangle"), ("split.right", "rectangle.split.2x1"),
        ("split.down", "rectangle.split.1x2"), ("split.quad", "rectangle.split.2x2"),
    ]

    let menu = NSMenu()
    private weak var context: WindowContext?
    /// What the button shows now (the test driver reads it).
    private(set) var symbol = ""
    private(set) var spokenLabel = ""
    /// How many times AppKit opened the menu.
    private(set) var timesOpened = 0

    init(context: WindowContext) {
        self.context = context
        super.init()
        menu.autoenablesItems = false
        menu.delegate = self  // weak: the toolbar item keeps this object alive (`makeItem`)
        fill()  // before the toolbar item takes the menu: it shows every line of the menu it is given (`fill`)
    }

    func menuNeedsUpdate(_ menu: NSMenu) { fill() }
    func menuWillOpen(_ menu: NSMenu) { timesOpened += 1 }

    // MARK: the lines

    struct Line {
        var title: String
        var symbol: String
        var commandID: String
        var checked: Bool
        var enabled: Bool
        /// Divider before this line.
        var startsBlock = false
    }

    /// The view the lines tick and the button shows: the active pane's, or — while a terminal or the Super Drop map is active, which are no
    /// file views — the one of the file pane a view choice acts on (`BrowserModel.setViewMode` redirects there), so the ticks say what
    /// choosing a view changes. `nil` = no file view is showing (a map alone in its tab): nothing is ticked, and the button shows no
    /// view's picture — a map is never offered as a view.
    private func shownView(_ ctx: CommandContext) -> String? {
        guard !ctx.pane.listsFolder else { return ctx.pane.viewMode }
        guard let id = ctx.model.activeTab.filePane(near: ctx.paneID), let pane = ctx.model.pane(id) else {
            return ctx.pane.isTerminal ? ctx.pane.viewMode : nil
        }
        return pane.viewMode
    }

    /// The lines the menu shows now, from the registry and the window's state.
    func lines() -> [Line] {
        guard let context else { return [] }
        let ctx = context.commandContext()
        let registry = context.registry
        let shownView = shownView(ctx)
        var result: [Line] = []
        for view in registry.views.items where !view.isHidden {
            let commandID = Self.viewCommands[view.id]
            let command = commandID.flatMap { registry.command($0) }
            result.append(
                Line(
                    title: command?.title ?? view.label, symbol: view.symbol, commandID: commandID ?? "", checked: shownView == view.id,
                    enabled: !view.isPlaceholder && (command.map { CommandDispatcher.shared.isEnabled($0, in: ctx) } ?? true)))
        }
        var first = true
        for layout in Self.layoutCommands {
            guard let command = registry.command(layout.id) else { continue }
            result.append(
                Line(
                    title: command.title, symbol: layout.symbol, commandID: layout.id, checked: command.checked?(ctx) ?? false,
                    enabled: CommandDispatcher.shared.isEnabled(command, in: ctx), startsBlock: first))
            first = false
        }
        return result
    }

    /// The menu's rows as they are now: a line, or `nil` for a divider. A chosen item finds its line here by its `tag`.
    private var rows: [Line?] = []

    /// Bring the menu up to date **without replacing its items**: the lines are the same ones for as long as the app runs (the views
    /// are registered at launch), so each item gets its line's title, picture, tick and enabled state in place. It matters: the
    /// toolbar's control is a pull-down, and when the item at the top of its menu is another object AppKit hides the new one as the
    /// pull-down's title — emptying and refilling the menu each time it opened left it without "as Icons"
    /// (`NSMenu.showFirstItemOfPullDown`). Only when the rows themselves differ (never, today) is the menu made anew.
    func fill() {
        rows = []
        for line in lines() {
            if line.startsBlock { rows.append(nil) }
            rows.append(line)
        }
        let sameRows = menu.items.count == rows.count && zip(menu.items, rows).allSatisfy { item, row in item.isSeparatorItem == (row == nil) }
        if !sameRows {
            menu.removeAllItems()
            for row in rows {
                guard row != nil else {
                    menu.addItem(.separator())
                    continue
                }
                let item = NSMenuItem(title: "", action: #selector(choose(_:)), keyEquivalent: "")
                item.target = self  // weak; the toolbar item keeps this object alive
                menu.addItem(item)
            }
        }
        for (index, item) in menu.items.enumerated() {
            guard let line = rows[index] else { continue }
            if item.title != line.title { item.title = line.title }
            item.image = NSImage(systemSymbolName: line.symbol, accessibilityDescription: line.title)
            item.state = line.checked ? .on : .off
            item.isEnabled = line.enabled
            item.tag = index
            // No key equivalents on these lines, though the View menu shows the chords: measured on macOS 27.2, an item of another live
            // menu that carries the same chord makes AppKit strip it from the menu bar's own line (⌘1–4 stopped working after the first
            // navigation). The chords live on View and View ▸ Split alone; this menu is the mouse's way to the same commands.
        }
        menu.showFirstItemOfPullDown()
    }

    @objc private func choose(_ sender: NSMenuItem) {
        guard rows.indices.contains(sender.tag), let line = rows[sender.tag] else { return }
        run(line)
    }

    private func run(_ line: Line) {
        guard let context else { return }
        if !line.commandID.isEmpty {
            CommandDispatcher.shared.run(commandID: line.commandID, in: context.commandContext())
        }
    }

    /// Choose the line at `index` of the menu (separators count), as a click on it would (the test driver's `toolbarMenu`).
    func pick(_ index: Int) {
        fill()
        guard menu.items.indices.contains(index) else { return }
        menu.performActionForItem(at: index)
    }

    // MARK: the button

    /// What the button shows and says for the active pane and tab. Called by the toolbar's refresh, inside the window's observation
    /// loop, so it follows the view and the layout however they changed (a click, ⌘2, ⌃⌘2, the View menu, the palette).
    func update(_ item: NSToolbarItem) {
        guard let context else { return }
        let ctx = context.commandContext()
        let registry = context.registry
        let view = shownView(ctx).flatMap { registry.views[$0] }
        let layoutTitle = Self.layoutCommands.lazy.compactMap { registry.command($0.id) }.first { $0.checked?(ctx) == true }?.title ?? ""
        let viewTitle = view?.label ?? ""
        symbol = view?.symbol ?? "square.grid.2x2"
        spokenLabel =
            viewTitle.isEmpty
            ? (layoutTitle.isEmpty ? String(localized: "View") : String(localized: "View and layout: \(layoutTitle)"))
            : layoutTitle.isEmpty
                ? String(localized: "View: \(viewTitle)") : String(localized: "View and layout: \(viewTitle), \(layoutTitle)")
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: spokenLabel)
        item.toolTip = spokenLabel
        nameButton()
    }

    /// The button's own accessibility: the toolbar gives a menu button its item's `label` ("View", constant: it is what the palette and
    /// the text mode show) as the VoiceOver description, so the view, with the state in it, is put on the button itself. The button is
    /// found in the title bar next turn (it exists only once the toolbar has laid the item out) as the one menu button whose help is
    /// this item's tooltip; the identifier is the one every toolbar button has (`toolbar.<item id>`).
    private func nameButton() {
        guard let window = context?.controller?.window else { return }
        let label = spokenLabel
        let identifier = "toolbar.\(Self.itemID)"
        DispatchQueue.main.async { [weak window] in
            MainActor.assumeIsolated {
                guard let titleBar = window?.standardWindowButton(.closeButton)?.superview else { return }
                Self.name(buttonsIn: titleBar, label: label, identifier: identifier)
            }
        }
    }

    private static func name(buttonsIn view: NSView, label: String, identifier: String) {
        if view.accessibilityRole() == .menuButton, view.accessibilityHelp() == label || view.accessibilityIdentifier() == identifier {
            view.setAccessibilityLabel(label)
            view.setAccessibilityIdentifier(identifier)
        }
        for child in view.subviews { name(buttonsIn: child, label: label, identifier: identifier) }
    }

    // MARK: the item

    /// The toolbar item: a press on the button opens the menu (`pressed`), as on Finder's own View button.
    @MainActor
    static func makeItem(context: WindowContext) -> NSToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: NSToolbarItem.Identifier(itemID))
        let label = String(localized: "View")
        item.label = label
        item.paletteLabel = String(localized: "View and layout")
        item.isBordered = true
        item.showsIndicator = true
        item.autovalidates = false
        item.isEnabled = true
        let model = ViewLayoutMenu(context: context)
        item.menu = model.menu

        objc_setAssociatedObject(item, viewLayoutMenuKey, model, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        model.update(item)
        return item
    }
}

/// Key of the association that keeps the item's `ViewLayoutMenu` alive (the menu holds its delegate weakly).
private let viewLayoutMenuKey = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)  // only its address is used, as the association's key

extension NSToolbarItem {
    /// The model behind a View and layout item (nil for any other item).
    var viewLayoutMenu: ViewLayoutMenu? { objc_getAssociatedObject(self, viewLayoutMenuKey) as? ViewLayoutMenu }
}
