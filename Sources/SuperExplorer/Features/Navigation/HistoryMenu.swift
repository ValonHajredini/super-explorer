import AppKit
import ObjectiveC
import SuperExplorerCore

/// The menu behind the Back and Forward buttons (hold the button down, like Finder): the pane's history, nearest folder first,
/// with each folder's own icon. Picking a line walks straight to that entry; everything skipped stays in the other direction.
/// Built when the menu opens (`menuNeedsUpdate`), so it always shows the history as it is now.
final class HistoryMenu: NSObject, NSMenuDelegate {
    enum Direction { case back, forward }

    let direction: Direction
    let menu = NSMenu()
    private weak var context: WindowContext?

    init(direction: Direction, context: WindowContext) {
        self.direction = direction
        self.context = context
        super.init()
        menu.autoenablesItems = false
        menu.delegate = self  // weak: the toolbar item keeps this object alive (`NavigationToolbar.menuButton`)
    }

    func menuNeedsUpdate(_ menu: NSMenu) { fill() }

    /// How many times AppKit opened this menu (the test driver's `state` reports it: holding the button down really opens it).
    private(set) var timesOpened = 0
    func menuWillOpen(_ menu: NSMenu) { timesOpened += 1 }

    /// The entries the menu lists for the window's active pane.
    func historyItems() -> [HistoryItem] {
        guard let pane = context?.model.activePane else { return [] }
        return direction == .back ? pane.backItems() : pane.forwardItems()
    }

    /// What a line reads: the folder's name as Finder shows it ("Macintosh HD" for the root).
    static func title(for url: URL) -> String { FileManager.default.displayName(atPath: url.path) }

    /// The lines the menu would show now (the test driver's `toolbarMenu` reads them).
    func titles() -> [String] { historyItems().map { Self.title(for: $0.url) } }

    func fill() {
        menu.removeAllItems()
        guard let context else { return }
        let paneID = context.model.activePane.id
        for item in historyItems() {
            let line = MenuClosureTarget.item(title: Self.title(for: item.url)) { [weak context] in
                context?.model.go(paneID, toHistory: item.index)
            }
            line.image = context.services.icons.pathIcon(item.url.path, size: Metrics.sidebarIconSize)
            line.toolTip = item.url.path
            menu.addItem(line)
        }
    }

    /// Choose the line at `index`, as a click on it would (the test driver's `toolbarMenu`).
    func pick(_ index: Int) {
        fill()
        guard menu.items.indices.contains(index) else { return }
        menu.performActionForItem(at: index)
    }
}

/// A right-click on Back or Forward opens the same history as holding the button down (what a browser's buttons do). With no
/// history to show the click stays the toolbar's own (Customize Toolbar…).
enum HistoryRightClick {
    @MainActor private static var monitor: Any?
    /// e2e only: the lines of every menu a right-click asked for. A context menu is modal — the test driver could not answer while
    /// one is open — so under `SE_E2E` it is recorded instead of popped up.
    @MainActor private(set) static var recorded: [[String]] = []

    @MainActor
    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown]) { event in
            guard let window = event.window, window.windowController is BrowserWindowController, window.attachedSheet == nil,
                event.locationInWindow.y > window.contentLayoutRect.maxY,  // the toolbar's strip, nothing below it
                let history = historyMenu(at: event.locationInWindow, in: window), !history.historyItems().isEmpty
            else { return event }
            if AppServices.shared.environment.isE2E {
                recorded.append(history.titles())
            } else if let view = window.contentView {
                history.fill()
                history.menu.popUp(positioning: nil, at: view.convert(event.locationInWindow, from: nil), in: view)
            }
            return nil
        }
    }

    /// The history behind the toolbar button at a point of the window (nil anywhere else). The toolbar draws a group's buttons
    /// itself, so the button is found the way VoiceOver finds it: by asking what is at that point.
    @MainActor
    static func historyMenu(at point: NSPoint, in window: NSWindow) -> HistoryMenu? {
        guard let group = window.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "nav" }) as? NSToolbarItemGroup,
            let hit = window.accessibilityHitTest(window.convertPoint(toScreen: point))
        else { return nil }
        let element = AXReader(hit)
        guard element.role() == NSAccessibility.Role.button.rawValue else { return nil }
        let label = element.label()
        return group.subitems.compactMap { $0 as? NSMenuToolbarItem }.first { $0.label == label }?.historyMenu
    }
}

/// Key of the association that keeps a toolbar item's `HistoryMenu` alive (the menu holds its delegate weakly).
private let historyMenuKey = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)  // only its address is used, as the association's key

extension NSMenuToolbarItem {
    /// The history behind this item's menu (nil for any other menu).
    var historyMenu: HistoryMenu? { objc_getAssociatedObject(self, historyMenuKey) as? HistoryMenu }
}

/// The toolbar's navigation group: Back and Forward (a click goes one step, holding shows the history menu) and Up.
enum NavigationToolbar {
    /// Menu items of a group are what the toolbar controller enables from each command's `when` (their identifier IS the
    /// command id), so they behave like the plain command buttons next to them.
    @MainActor
    static func makeGroup(context: WindowContext) -> NSToolbarItemGroup {
        let back = menuButton(commandID: "go.back", symbol: "chevron.left", label: String(localized: "Back"), direction: .back, context: context)
        let forward = menuButton(commandID: "go.forward", symbol: "chevron.right", label: String(localized: "Forward"), direction: .forward, context: context)
        let up = ToolbarItems.commandButton(commandID: "go.enclosing", symbol: "arrow.up", label: String(localized: "Enclosing Folder"))
        let group = NSToolbarItemGroup(itemIdentifier: NSToolbarItem.Identifier("nav"))
        group.subitems = [back, forward, up]
        group.controlRepresentation = .expanded
        group.selectionMode = .momentary
        group.label = String(localized: "Navigation")
        group.paletteLabel = String(localized: "Navigation")
        return group
    }

    @MainActor
    private static func menuButton(
        commandID: String, symbol: String, label: String, direction: HistoryMenu.Direction, context: WindowContext
    ) -> NSMenuToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: NSToolbarItem.Identifier(commandID))
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.label = label
        item.paletteLabel = label
        item.toolTip = label
        item.isBordered = true
        item.showsIndicator = false  // Finder shows no arrow: holding the button down opens the history
        item.autovalidates = false
        item.target = CommandDispatcher.shared
        item.action = #selector(CommandDispatcher.performToolbarCommand(_:))
        let history = HistoryMenu(direction: direction, context: context)
        item.menu = history.menu
        objc_setAssociatedObject(item, historyMenuKey, history, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return item
    }
}
