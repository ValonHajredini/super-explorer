import AppKit

/// The window's `NSToolbar`, assembled from the `toolbarItems` contributions:
/// `[sidebar toggle] [navigation items] [address bar] [flexible space] [trailing items]` (the address bar and the flexible space
/// take turns: with the path bar hidden the space holds the trailing items to the right). No tracking separators: the sidebar and
/// the inspectors start below the toolbar (TB1).
final class ToolbarController: NSObject, NSToolbarDelegate {
    private let context: WindowContext
    private var created: [String: NSToolbarItem] = [:]
    private(set) lazy var toolbar: NSToolbar = {
        let t = NSToolbar(identifier: "app.superexplorer.toolbar")
        t.delegate = self
        t.displayMode = .iconOnly
        // right-click ▸ "Customize Toolbar…" — the standard palette; the choice is autosaved (not under e2e: a test starts clean)
        t.allowsUserCustomization = true
        t.autosavesConfiguration = !AppServices.shared.environment.isE2E
        return t
    }()

    init(context: WindowContext) {
        self.context = context
        super.init()
    }

    private var contributions: [ToolbarItemContribution] { context.registry.toolbarItems.items }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        let navigation = contributions.filter { $0.placement == .navigation }.map { NSToolbarItem.Identifier($0.id) }
        let address = contributions.filter { $0.placement == .address }.map { NSToolbarItem.Identifier($0.id) }
        let trailing = contributions.filter { $0.placement == .trailing }.map { NSToolbarItem.Identifier($0.id) }
        let inspector = contributions.filter { $0.placement == .inspector }.map { NSToolbarItem.Identifier($0.id) }
        return [.toggleSidebar] + navigation + address + [.flexibleSpace] + trailing + inspector
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.space, .flexibleSpace]
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let contribution = contributions.first(where: { $0.id == identifier.rawValue }) else { return nil }
        // `flag` = the item goes into the toolbar; the customisation palette asks for its own copies
        if flag, let existing = created[contribution.id] { return existing }
        let item = contribution.make(context)
        if contribution.placement == .navigation { item.isNavigational = true }
        item.visibilityPriority = contribution.priority
        if flag { created[contribution.id] = item }
        // the first state is applied now: the window's observation loop may have run before AppKit asked for this item
        applyEnabled(to: item, ctx: context.commandContext())
        contribution.refresh?(item, context)
        return item
    }

    /// Enable / disable command-driven items from their command's `when` and let contributions refresh themselves.
    /// Runs inside the window's observation loop, so everything it reads keeps it current.
    func refresh() {
        let ctx = context.commandContext()
        // a toolbar customised before TB1 still has the separators in its saved configuration
        for index in toolbar.items.indices.reversed()
        where [.sidebarTrackingSeparator, .inspectorTrackingSeparator].contains(toolbar.items[index].itemIdentifier) {
            toolbar.removeItem(at: index)
        }
        // the toolbar's own items (AppKit may hand it copies of what `make` returned), not our `created` cache
        for item in toolbar.items {
            applyEnabled(to: item, ctx: ctx)
            if let contribution = contributions.first(where: { $0.id == item.itemIdentifier.rawValue }) {
                contribution.refresh?(item, context)
            }
        }
    }

    private func applyEnabled(to item: NSToolbarItem, ctx: CommandContext) {
        if let group = item as? NSToolbarItemGroup {
            for sub in group.subitems { applyEnabled(to: sub, ctx: ctx) }
            return
        }
        if let command = context.registry.command(item.itemIdentifier.rawValue) {
            item.isEnabled = command.when?(ctx) ?? true
        }
    }
}

/// Builders for the toolbar items most contributions are.
enum ToolbarItems {
    /// A button that runs a command. Its identifier IS the command id, which is how it is enabled from the command's `when`.
    static func commandButton(commandID: String, symbol: String, label: String) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier(commandID))
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.label = label
        item.paletteLabel = label
        item.toolTip = label
        item.isBordered = true
        // enabled state is driven by `ToolbarController.refresh()` from the command's `when`; AppKit's own validation pass
        // (which would find no validator and switch the item back on) must stay out of it
        item.autovalidates = false
        item.target = CommandDispatcher.shared
        item.action = #selector(CommandDispatcher.performToolbarCommand(_:))
        return item
    }

    /// Several command buttons side by side in one segmented group (back / forward / up).
    static func commandGroup(id: String, label: String, commands: [(id: String, symbol: String, label: String)]) -> NSToolbarItemGroup {
        let group = NSToolbarItemGroup(itemIdentifier: NSToolbarItem.Identifier(id))
        group.subitems = commands.map { commandButton(commandID: $0.id, symbol: $0.symbol, label: $0.label) }
        group.controlRepresentation = .expanded
        group.selectionMode = .momentary
        group.label = label
        group.paletteLabel = label
        return group
    }
}
