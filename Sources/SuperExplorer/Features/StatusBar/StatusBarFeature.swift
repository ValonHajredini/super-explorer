import AppKit
import SuperExplorerCore
import SwiftUI

/// The status bar: "7 items" / "7 items, 3 groups" and "1 selected (3.2 GB)" on the left, the selected item's path as crumbs in the
/// middle, "Macintosh HD · 412 GB of 994 GB free" on the right — long and short wordings by measured fit (`StatusBarLayout`, `StatusFit`).
///
/// Region orders: left — item count 10, selection 20; centre — crumbs 10; right — **disk text 1**, so another story's item at the right
/// (the icon-size slider, order 5) keeps the far-right place Finder gives it. A new item reads `\.statusWording` to offer a short form.
final class StatusBarFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.statusItems.add(
            StatusItemContribution(id: "status.item-count", order: 10, region: .left) { ctx in AnyView(StatusItemCountView(context: ctx)) })
        app.statusItems.add(
            StatusItemContribution(id: "status.selection", order: 20, region: .left) { ctx in AnyView(StatusSelectionView(context: ctx)) })
        app.statusItems.add(
            StatusItemContribution(id: "status.crumbs", order: 10, region: .center) { ctx in AnyView(StatusCrumbsView(context: ctx)) })
        app.statusItems.add(
            StatusItemContribution(id: "status.volume", order: 1, region: .right) { ctx in AnyView(StatusVolumeView(context: ctx)) })

        // Finder's View ▸ Hide Status Bar / Show Status Bar, with Finder's shortcut
        app.commands.add(
            Command(
                id: "view.toggle-status-bar", title: String(localized: "Hide Status Bar"), keys: KeyChord("cmd+/"), menu: .view(40, order: 10),
                menuTitle: { _ in StatusBarVisibility.shared.isHidden ? String(localized: "Show Status Bar") : String(localized: "Hide Status Bar") },
                run: { _ in StatusBarVisibility.shared.toggle() }))

        app.testState.add(TestStateContribution(id: "status-bar") { StatusBarProbe.snapshot() })
        StatusBarProbe.registerE2ECommands(in: app)
    }
}
