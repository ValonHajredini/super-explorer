import AppKit
import SuperExplorerCore

/// The toolbar's View and layout pull-down (X25, `ViewLayoutMenu`). The list is real; icon and column are placeholders — dimmed
/// lines — until V1 / V2 register a real `views` contribution with the same id (which replaces the placeholder).
final class ViewSwitchFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.addView(ViewContribution(id: "icon", order: 10, label: String(localized: "Icons"), symbol: "square.grid.2x2", factory: nil))
        app.addView(ViewContribution(id: "column", order: 30, label: String(localized: "Columns"), symbol: "rectangle.split.3x1", factory: nil))

        // X25: the two switches (views, pane layouts) are one pull-down, "View and layout"; the layout lines are SP1's commands
        app.toolbarItems.add(
            ToolbarItemContribution(
                id: ViewLayoutMenu.itemID, order: 10, placement: .trailing, label: String(localized: "View"),
                make: { ViewLayoutMenu.makeItem(context: $0) },
                refresh: { item, _ in item.viewLayoutMenu?.update(item) }))
        app.testState.add(TestStateContribution(id: "view-layout") { ViewLayoutProbe.snapshot() })
        // the real pull-down, opened for a moment: what AppKit shows of the menu (never offered to a user)
        if AppServices.shared.environment.isE2E {
            app.commands.add(
                Command(id: "view-layout.e2e-open-probe", order: 900, title: "Open the View and Layout Menu for a Moment", run: { _ in ViewLayoutProbe.probeOpenMenu() }))
        }
    }
}
