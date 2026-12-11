import SuperExplorerCore
import SwiftUI

/// The bar under the list. Its three regions (`left` / `center` / `right`) are filled by `statusItems` contributions.
struct StatusBarView: View {
    let context: WindowContext

    var body: some View {
        let items = context.registry.statusItems.items
        HStack(spacing: 16) {
            ForEach(items.filter { $0.region == .left }) { $0.view(context) }
            Spacer(minLength: 8)
            ForEach(items.filter { $0.region == .center }) { $0.view(context) }
            Spacer(minLength: 8)
            ForEach(items.filter { $0.region == .right }) { $0.view(context) }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: Metrics.statusBarHeight, maxHeight: Metrics.statusBarHeight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("statusbar")
    }
}
