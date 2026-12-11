import AppKit

/// Builds the right-click menu from the `contextMenuItems` contributions (grouped, divider between groups). With no
/// contribution that applies it returns `nil` and no menu shows.
enum ContextMenuBuilder {
    static func menu(for context: CommandContext) -> NSMenu? {
        let items = context.registry.contextMenuItems.items
            .filter { $0.when?(context) ?? true }
            .sorted { $0.group != $1.group ? $0.group < $1.group : $0.order < $1.order }
        guard !items.isEmpty else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        var lastGroup: Int?
        for contribution in items {
            if let last = lastGroup, last != contribution.group { menu.addItem(.separator()) }
            lastGroup = contribution.group
            let item = MenuClosureTarget.item(title: contribution.title(context)) { contribution.run(context) }
            if let accelerator = contribution.accelerator {
                item.keyEquivalent = accelerator.key
                item.keyEquivalentModifierMask = accelerator.modifiers
            }
            if let checked = contribution.checked { item.state = checked(context) ? .on : .off }
            menu.addItem(item)
        }
        return menu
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
