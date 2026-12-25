import AppKit
import SuperExplorerCore

/// What the sidebar tells the test driver: which sections are collapsed, every row as the user sees it (title, folder,
/// dimmed?), and the alert that is up. The sections themselves are contributed by Favorites, Volumes (and later Tags, Groups,
/// the Drop Stack) — this feature only reports.
final class SidebarFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.toolbarItems.add(
            ToolbarItemContribution(
                id: SidebarToggleItemView.itemID, order: 10, placement: .sidebar, label: SidebarToggleItemView.label,
                make: { _ in SidebarToggleItemView.makeToolbarItem() }))

        // everything below is a test handle: registered under SE_E2E=1 only, so none of it reaches the menus or a palette
        if AppServices.shared.environment.isE2E {
            // test handles for the alert sheet the driver cannot see: press its first (default) / last (Cancel) button
            app.commands.add(
                Command(id: "sidebar.alert-default", order: 900, title: "Default Button of the Alert", when: { _ in PlainAlert.current != nil }) { _ in
                    PlainAlert.press(0)
                })
            app.commands.add(
                Command(id: "sidebar.alert-cancel", order: 901, title: "Cancel Button of the Alert", when: { _ in PlainAlert.current != nil }) { _ in
                    if let last = PlainAlert.current?.buttons.indices.last { PlainAlert.press(last) }
                })
            app.commands.add(
                Command(id: "sidebar.e2e-drag", order: 902, title: "E2E Sidebar Drag") { ctx in SidebarE2EDrag.run(in: ctx.window) })
            // right-click menus are modal popups the driver cannot click: build the pane's context menu exactly as the list does
            // and choose the item named in `<SE_USER_DATA>/e2e-context-menu.json` (`{"title": "Add to Sidebar"}`)
            app.commands.add(
                Command(id: "sidebar.e2e-context-menu", order: 903, title: "E2E Context Menu") { ctx in
                    let file = AppServices.shared.environment.userData.appendingPathComponent("e2e-context-menu.json")
                    let title = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0)["title"] }
                    let menu = ContextMenuBuilder.build(for: ctx)  // (`menu(for:)` shows nothing under e2e, C1)
                    let items = menu?.items.filter { !$0.isSeparatorItem } ?? []
                    SidebarE2EDrag.contextMenuTitles = items.map(\.title)
                    if let title, let item = items.first(where: { $0.title == title }), let action = item.action {
                        NSApp.sendAction(action, to: item.target, from: item)
                    }
                })
        }

        app.testState.add(
            TestStateContribution(id: "sidebar") {
                let state = SidebarState.shared
                var sections: [[String: Any]] = []
                if let context = AppServices.shared.windows.focused?.context {
                    for section in context.registry.sidebarSections.items where section.placement == .list {
                        guard case .items(let make) = section.content else { continue }
                        sections.append([
                            "id": section.id, "title": section.title ?? "", "expanded": state.isExpanded(section.id),
                            "rows": make(context).map { item -> [String: Any] in
                                [
                                    "id": item.id, "title": item.title, "symbol": item.symbol ?? "", "folder": item.url?.path ?? "",
                                    "dimmed": item.isDimmed, "eject": item.accessory?.identifier ?? "",
                                    "menu": item.menu.map(\.title),
                                ]
                            },
                        ])
                    }
                }
                var alert: Any = NSNull()
                if let current = PlainAlert.current {
                    alert = ["title": current.title, "detail": current.detail, "buttons": current.buttons]
                }
                return [
                    "collapsed": state.collapsed.sorted(), "sections": sections, "alert": alert, "rebuilds": state.rebuilds,
                    "button": AppServices.shared.windows.focused?.window.flatMap(SidebarToggleItemView.find(in:))?.report ?? [:],
                    "dropTargetsOpen": SidebarDropSeam.shared.handler != nil, "e2eDrag": SidebarE2EDrag.lastOutcome, "contextMenu": SidebarE2EDrag.contextMenuTitles
                ] as [String: Any]
            })
    }
}
