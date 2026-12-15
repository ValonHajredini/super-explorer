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
        return [ToolbarItems.sidebarID] + navigation + address + [.flexibleSpace] + trailing + inspector
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.space, .flexibleSpace]
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        if identifier == ToolbarItems.sidebarID { return ToolbarItems.sidebarButton() }
        guard let contribution = contributions.first(where: { $0.id == identifier.rawValue }) else { return nil }
        // `flag` = the item goes into the toolbar; the customisation palette asks for its own copies
        if flag, let existing = created[contribution.id] { return existing }
        let item = contribution.make(context)
        // (the search item takes a picture only once it is in the toolbar: `refresh` gives it its own)
        if !(item is NSSearchToolbarItem) { ToolbarItems.makeRound(item) }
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
        // …and one saved before X22 has the system's sidebar button, which cannot be made round: ours takes its place
        if let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == .toggleSidebar }) {
            toolbar.removeItem(at: index)
            if !toolbar.items.contains(where: { $0.itemIdentifier == ToolbarItems.sidebarID }) {
                toolbar.insertItem(withItemIdentifier: ToolbarItems.sidebarID, at: index)
            }
        }
        // the toolbar's own items (AppKit may hand it copies of what `make` returned), not our `created` cache
        for item in toolbar.items {
            ToolbarItems.makeRound(item)   // the search item takes its picture only once it is in the toolbar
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
    // MARK: single buttons are circles (X22)
    //
    // Finder's one-button toolbar items are 36 × 36 (measured on macOS 27.2). In the `.expanded` style AppKit makes the capsule as wide as
    // the item's picture plus a fixed padding and offers no width of its own: a symbol is drawn 1.3 × its size and gets 10.5 pt (an 18-pt
    // symbol: 34 pt wide — an upright oval once the buttons are 36 pt tall, X21), a plain picture gets the same padding unscaled, and the
    // search button's own padding is 9 pt. So each single button gets its symbol, at the size AppKit would draw it, on a canvas that
    // makes the capsule 36 pt wide.
    static let capsuleWidth: CGFloat = 36
    private static let symbolScale: CGFloat = 1.3

    /// A single bordered button (not a group, not a custom view): its symbol on a canvas that makes the capsule a circle.
    static func makeRound(_ item: NSToolbarItem) {
        if let group = item as? NSToolbarItemGroup {
            // a group's buttons get the same room each (a group of one: the sidebar button, a circle)
            // (a push-button group — back / forward / up — already gets 17 pt around each picture, a choosing one 13)
            let width = group.subitems.count == 1 ? capsuleWidth - 10.5 : group.selectionMode == .momentary ? pushImageWidth : segmentImageWidth
            for sub in group.subitems { pad(sub, to: width) }
            return
        }
        let isSearch = item is NSSearchToolbarItem
        if let search = item as? NSSearchToolbarItem {
            // its collapsed button is as wide as its (folded) field: a least width on the field is what makes it a circle
            let field = search.searchField
            if !field.constraints.contains(where: { $0.identifier == "se.round" }) {
                let least = field.widthAnchor.constraint(greaterThanOrEqualToConstant: capsuleWidth)
                least.identifier = "se.round"
                least.isActive = true
            }
            return
        }
        guard item.view == nil else { return }
        pad(item, to: capsuleWidth - 10.5)
    }

    /// The canvas of a button inside a group: Finder gives each about 38 pt.
    private static let segmentImageWidth: CGFloat = 27.5
    /// …and its back / forward / up about 37 pt.
    private static let pushImageWidth: CGFloat = 20

    private static func pad(_ item: NSToolbarItem, to width: CGFloat) {
        guard let image = item.image, image.size.width > 0, abs(image.size.width - width) > 0.3 else { return }   // (or done before)
        let drawn = NSSize(width: image.size.width * symbolScale, height: image.size.height * symbolScale)
        let canvas = NSSize(width: max(width, drawn.width), height: drawn.height)
        let padded = NSImage(size: canvas, flipped: false) { rect in
            image.draw(in: NSRect(x: (rect.width - drawn.width) / 2, y: 0, width: drawn.width, height: drawn.height))
            return true
        }
        padded.isTemplate = image.isTemplate
        padded.accessibilityDescription = image.accessibilityDescription
        item.image = padded
    }

    /// The sidebar button. Our own, not `.toggleSidebar`: the system's item takes no other picture. Same action, through the responder
    /// chain to the split view controller, which also validates it.
    static let sidebarID = NSToolbarItem.Identifier("sidebar.toggle")
    static func sidebarButton() -> NSToolbarItem {
        let label = String(localized: "Sidebar")
        let button = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier("sidebar.toggle.button"))
        button.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: label)
        button.label = label
        button.toolTip = String(localized: "Hide or show the sidebar")
        button.isBordered = true
        button.action = #selector(NSSplitViewController.toggleSidebar(_:))
        // a group of one: a plain button next to the address bar would share its capsule, a group keeps its own
        let group = NSToolbarItemGroup(itemIdentifier: sidebarID)
        group.subitems = [button]
        group.controlRepresentation = .expanded
        group.selectionMode = .momentary
        group.label = label
        group.paletteLabel = label
        makeRound(group)
        return group
    }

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

