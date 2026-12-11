import SuperExplorerCore
import SwiftUI

/// The bar under the list. Its three regions (`left` / `center` / `right`) are filled by `statusItems` contributions; how they share the
/// width (and which wording each shows) is `Features/StatusBar/StatusBarLayout`.
struct StatusBarView: View {
    let context: WindowContext

    var body: some View {
        StatusBarLayout(context: context)
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: Metrics.statusBarHeight, maxHeight: Metrics.statusBarHeight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("statusbar")
    }
}
