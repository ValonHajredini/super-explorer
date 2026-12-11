import AppKit
import SuperExplorerCore

/// The toolbar's view switch (icons · list · columns). The list is real; icon and column are placeholders — dimmed
/// segments — until V1 / V2 register a real `views` contribution with the same id (which replaces the placeholder).
final class ViewSwitchFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.addView(ViewContribution(id: "icon", order: 10, label: String(localized: "Icons"), symbol: "square.grid.2x2", factory: nil))
        app.addView(ViewContribution(id: "column", order: 30, label: String(localized: "Columns"), symbol: "rectangle.split.3x1", factory: nil))

        app.toolbarItems.add(
            ToolbarItemContribution(
                id: "view-switch", order: 10, placement: .trailing, label: String(localized: "View"),
                make: { ctx in
                    let views = ctx.registry.views.items.filter { !$0.isHidden }
                    let group = NSToolbarItemGroup(
                        itemIdentifier: NSToolbarItem.Identifier("view-switch"),
                        images: views.map { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: $0.label) ?? NSImage() },
                        selectionMode: .selectOne, labels: views.map(\.label),
                        target: ViewSwitchTarget.shared, action: #selector(ViewSwitchTarget.select(_:)))
                    group.label = String(localized: "View")
                    group.paletteLabel = String(localized: "View")
                    group.controlRepresentation = .expanded
                    group.autovalidates = false
                    for (i, view) in views.enumerated() where i < group.subitems.count {
                        group.subitems[i].toolTip = view.label
                        group.subitems[i].autovalidates = false
                        group.subitems[i].isEnabled = !view.isPlaceholder
                    }
                    return group
                },
                refresh: { item, ctx in
                    guard let group = item as? NSToolbarItemGroup else { return }
                    let views = ctx.registry.views.items.filter { !$0.isHidden }
                    let mode = ctx.model.activePane.viewMode
                    if let index = views.firstIndex(where: { $0.id == mode }), group.selectedIndex != index {
                        group.selectedIndex = index
                    }
                }))
    }
}

/// Receives the view switch's clicks.
final class ViewSwitchTarget: NSObject {
    static let shared = ViewSwitchTarget()

    @objc func select(_ sender: NSToolbarItemGroup) {
        guard let controller = AppServices.shared.windows.controllers.first(where: { $0.window?.toolbar === sender.toolbar }) else { return }
        let views = controller.context.registry.views.items.filter { !$0.isHidden }
        guard sender.selectedIndex >= 0, sender.selectedIndex < views.count else { return }
        let view = views[sender.selectedIndex]
        if !view.isPlaceholder {
            controller.context.model.setViewMode(controller.context.model.activePane.id, view.id)
        } else {
            sender.selectedIndex = views.firstIndex { $0.id == controller.context.model.activePane.viewMode } ?? 0
        }
    }
}
