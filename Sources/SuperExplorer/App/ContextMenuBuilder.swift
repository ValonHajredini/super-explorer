import AppKit
import SuperExplorerCore

/// Builds the right-click menu from the `contextMenuItems` contributions — Finder's blocks (`ContextMenuGroup`), a divider between
/// two blocks, submenus, ⌥ alternates, symbols — as stock `NSMenu` / `NSMenuItem`.
///
/// **Symbols and Services are the system's call.** A line's SF Symbol is set as the item's `image` and left at the default
/// `preferredImageVisibility`: macOS 27 hides menu item images unless the system configuration says otherwise, exactly as it does for
/// Finder's own lines (a bitmap — an app's icon in Open With ▸ — does show). The Services that apply to the selected files are appended
/// by AppKit itself when the menu opens (a few as lines of their own, many as a Services ▸ submenu): nothing here builds them, see
/// `ServicesSupport`.
///
/// **One shared path for every view.** A view's `menu(for:)` selects what is under the pointer first (like Finder; empty space clears
/// the selection and gives the background menu) and returns `menu(for:)` from here. The list and the icon view do the selecting on
/// their own control; a view with nothing of its own gets both steps from `PaneContext.contextMenu(hit:)`:
///
///     override func menu(for event: NSEvent) -> NSMenu? { context.contextMenu(hit: entryURL(under: event)) }   // nil = empty space
///
/// **Under e2e the menu is not shown** (a popup is modal and would block the test driver): `menu(for:)` answers `nil`, and the
/// menu it built is kept as `lastPopup` — the driver's `menu` verb reaches it with the path `["Context Menu", …]`, and
/// `features.contextmenu.last` in `state` describes it.
enum ContextMenuBuilder {
    /// The menu a right-click shows, `nil` when there is nothing to show — and under e2e (see above).
    static func menu(for context: CommandContext) -> NSMenu? {
        let menu = build(for: context)
        lastPopup = menu
        lastPopupSelection = context.selection.map(\.url.path)
        popupCount += 1
        if AppServices.shared.environment.isE2E { return nil }
        return menu
    }

    /// The menu the right-click on `context` would show. `nil` when no contribution applies. `idPrefixes` narrows it to the contributions
    /// whose id starts with one of them — a feature's test state reports just its own lines (and does not build Share / Open With
    /// on every poll).
    static func build(for context: CommandContext, idPrefixes: [String]? = nil) -> NSMenu? {
        let contributions = context.registry.contextMenuItems.items.filter { contribution in
            if let idPrefixes, !idPrefixes.contains(where: { contribution.id.hasPrefix($0) }) { return false }
            return contribution.when?(context) ?? true
        }
        // each contribution's lines first: one that has none must not leave an empty block (and a stray divider) behind
        var linesByID: [String: [ContextMenuLine]] = [:]
        var present: [ContextMenuContribution] = []
        for contribution in contributions {
            let lines = contribution.lines?(context) ?? [singleLine(contribution, context)]
            guard !lines.isEmpty else { continue }
            linesByID[contribution.id] = lines
            present.append(contribution)
        }
        let slots = ContextMenuLayout.arrange(
            present.map { ContextMenuLayout.Item(id: $0.id, group: $0.group, order: $0.order, alternateOf: $0.alternateOf) })
        guard !slots.isEmpty else { return nil }

        let menu = NSMenu()
        menu.autoenablesItems = false
        for slot in slots {
            switch slot {
            case .separator:
                menu.addItem(.separator())
            case .item(let id):
                guard let contribution = present.first(where: { $0.id == id }), let lines = linesByID[id] else { continue }
                for line in lines {
                    let item = makeItem(line)
                    if contribution.alternateOf != nil {
                        item.isAlternate = true
                        item.keyEquivalentModifierMask = .option
                    }
                    menu.addItem(item)
                }
            }
        }
        return menu
    }

    private static func singleLine(_ c: ContextMenuContribution, _ context: CommandContext) -> ContextMenuLine {
        ContextMenuLine(
            id: c.id, title: c.title(context), symbol: c.symbol, state: (c.checked?(context) ?? false) ? .on : .off,
            isEnabled: c.enabled?(context) ?? true, accelerator: c.accelerator, run: { c.run(context) })
    }

    private static func makeItem(_ line: ContextMenuLine) -> NSMenuItem {
        if line.isSeparator { return .separator() }
        if let native = line.native { return native }
        let item: NSMenuItem
        if let submenu = line.submenu {
            item = NSMenuItem(title: line.title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: line.title)
            menu.autoenablesItems = false
            for sub in submenu { menu.addItem(makeItem(sub)) }
            item.submenu = menu
        } else {
            let handler = line.run ?? {}
            item = MenuClosureTarget.item(title: line.title, handler: handler)
        }
        item.identifier = NSUserInterfaceItemIdentifier(line.id)
        item.isEnabled = line.isEnabled
        item.state = line.state
        if let image = line.image {
            item.image = image
        } else if let symbol = line.symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        if let accelerator = line.accelerator {
            item.keyEquivalent = accelerator.key
            item.keyEquivalentModifierMask = accelerator.modifiers
        }
        return item
    }

    // MARK: test seam

    /// The menu the last right-click built (what an e2e app does not show, see above).
    private(set) static var lastPopup: NSMenu?
    /// How many right-click menus were built (a test waits for it to move after a right-click).
    private(set) static var popupCount = 0
    /// The paths that were selected when it was built.
    private(set) static var lastPopupSelection: [String] = []

    /// Another popup menu an e2e app must not show (a button's drop-down menu: the preview pane's Open With / More…): kept the same
    /// way, so the driver's `menu` verb runs its real items with the path `["Context Menu", …]`.
    static func keepForTests(_ menu: NSMenu, selection: [String]) {
        lastPopup = menu
        lastPopupSelection = selection
        popupCount += 1
    }

    /// A menu as plain data: titles, dividers, enabled / checked, alternates, symbols, ids, submenus — for the driver's `state`.
    static func describe(_ menu: NSMenu) -> [[String: Any]] {
        menu.items.map { item -> [String: Any] in
            if item.isSeparatorItem { return ["separator": true] }
            var entry: [String: Any] = ["title": item.title, "enabled": item.isEnabled]
            if let id = item.identifier?.rawValue { entry["id"] = id }
            if item.state != .off { entry["checked"] = item.state == .on }
            if item.isAlternate { entry["alternate"] = true }
            if item.image != nil { entry["hasImage"] = true }
            if let submenu = item.submenu { entry["submenu"] = describe(submenu) }
            return entry
        }
    }

    /// The titles top to bottom, a divider as `"-"` (alternates are marked `⌥ …`) — handy for asserting an order.
    static func outline(_ menu: NSMenu) -> [String] {
        menu.items.map { $0.isSeparatorItem ? "-" : ($0.isAlternate ? "⌥ " + $0.title : $0.title) }
    }
}

/// Runs a closure when its menu item is chosen (the context menu has no responder-chain target). The item retains it
/// through `representedObject`.
final class MenuClosureTarget: NSObject {
    private let handler: () -> Void

    init(_ handler: @escaping () -> Void) { self.handler = handler }

    @objc func fire(_ sender: Any?) { handler() }

    /// A menu item that runs `handler`.
    static func item(title: String, handler: @escaping () -> Void) -> NSMenuItem {
        let target = MenuClosureTarget(handler)
        let item = NSMenuItem(title: title, action: #selector(MenuClosureTarget.fire(_:)), keyEquivalent: "")
        item.target = target
        item.representedObject = target
        return item
    }
}

extension PaneContext {
    /// The right-click menu for a click on `url` — `nil` for empty space. **Every view's `menu(for:)` goes through here**: it selects
    /// what is under the pointer first unless it is already part of the selection (right-clicking one of several selected items keeps
    /// them all, as in Finder), empty space clears the selection and gives the background menu, and the menu itself is built from the
    /// contributions.
    func contextMenu(hit url: URL?) -> NSMenu? {
        if let url {
            if !pane.selection.contains(url) { model.setSelection(paneID, [url], anchor: url) }
        } else if !pane.selection.isEmpty {
            model.setSelection(paneID, [])
        }
        model.activatePane(paneID)
        return ContextMenuBuilder.menu(for: window.commandContext(paneID: paneID))
    }
}
