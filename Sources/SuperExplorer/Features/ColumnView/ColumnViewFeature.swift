import AppKit
import SuperExplorerCore

/// View ▸ as Columns (⌘3) and the toolbar's view switch: Finder's column view, a stock `NSBrowser`.
final class ColumnViewFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.addView(
            ViewContribution(
                id: "column", order: 30, label: "Columns", symbol: "rectangle.split.3x1",
                factory: { ColumnViewController(context: $0) },
                // the last column previews the selected file, so the preview pane steps aside while this view is showing
                hidesPreviewPane: true))

        app.commands.add(
            Command(
                // Finder's block: as Icons ⌘1 · as List ⌘2 · as Columns ⌘3 · as Gallery ⌘4, one group of the View menu
                id: "view.as-columns", order: 13, title: String(localized: "as Columns"), keys: KeyChord("cmd+3"), menu: .view(10, order: 3),
                symbol: "rectangle.split.3x1",
                checked: { $0.pane.viewMode == "column" },
                run: { $0.model.setViewMode($0.paneID, "column") }))

        app.testState.add(
            TestStateContribution(id: "column-view") {
                guard let state = ColumnViews.active?.testState else { return NSNull() }
                return state
            })
    }
}
