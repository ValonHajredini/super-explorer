import SuperExplorerCore
import SwiftUI

/// Status bar ▸ "12 items" and, while something is selected, "3 selected".
final class ItemCountFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.statusItems.add(
            StatusItemContribution(id: "status.item-count", order: 10, region: .left) { ctx in
                AnyView(ItemCountView(context: ctx))
            })
        app.statusItems.add(
            StatusItemContribution(id: "status.selection", order: 20, region: .left) { ctx in
                AnyView(SelectionCountView(context: ctx))
            })
    }
}

private struct ItemCountView: View {
    let context: WindowContext
    var body: some View {
        let count = context.model.paneEntries(context.model.activePane.id).entries.count
        Text(Formatting.itemCount(count)).accessibilityIdentifier("status.item-count")
    }
}

private struct SelectionCountView: View {
    let context: WindowContext
    var body: some View {
        let selected = context.model.activePane.selection.count
        if selected > 0 {
            Text(Formatting.selectedCount(selected)).accessibilityIdentifier("status.selection")
        }
    }
}
