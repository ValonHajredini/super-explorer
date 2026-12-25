import SuperExplorerCore
import SwiftUI

/// The three regions of the status bar — `[left] [centre: the selection's path] [right]` — and the one decision that needs
/// measuring: which wording each side shows so that nothing is cut or overlapped (Hap's `statusFit`, Q2.8).
///
/// The items are `statusItems` contributions, so they are views the bar cannot ask "how wide would you be in your short form".
/// It renders every side invisibly in each wording it can have (`measuring`, off screen, hidden from accessibility), reads their
/// natural widths and hands them with the bar's width to `StatusFit.choose` (Core, unit-tested); the answer goes back to the items as
/// `\.statusWording`. The widths depend on the content, never on the wording on screen, so measuring cannot feed back into itself.
/// The centre takes what the sides leave (`Color.clear` sets its size, the crumbs are an overlay) and shortens itself.
struct StatusBarLayout: View {
    let context: WindowContext

    /// Space between two regions. The crumbs' own divider and the regions' inner spacing are the views' business.
    static let gap: CGFloat = 12

    private enum Side: Hashable { case leftFull, leftShort, rightFull, rightShort, rightHidden }
    @State private var barWidth: CGFloat = 0
    @State private var measured: [Side: CGFloat] = [:]

    var body: some View {
        let model = StatusBarModel.model(for: context)
        let items = context.registry.statusItems.items
        let left = items.filter { $0.region == .left }
        let centre = items.filter { $0.region == .center }
        let right = items.filter { $0.region == .right }

        let centerUsed = model.crumbTarget(context.model.activePane) != nil || (StatusBarSeams.shared.centerContent?(context) ?? false)
        let widths = fitWidths
        let wording = widths.map { StatusFit.choose(bar: barWidth, gap: Self.gap, widths: $0, centerUsed: centerUsed) } ?? .full
        let report = StatusLayoutReport(wording: wording, barWidth: barWidth, widths: widths, centerUsed: centerUsed)

        HStack(spacing: Self.gap) {
            leftRegion(left, wording)
                .layoutPriority(2)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(String(localized: "Items and selection"))
                .accessibilityIdentifier("status.left")
            Color.clear
                .frame(maxWidth: .infinity, minHeight: 1)
                .overlay(alignment: .leading) { HStack(spacing: 8) { ForEach(centre) { $0.view(context) } } }
                .clipped()
            rightRegion(right, wording)
                .layoutPriority(1)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(String(localized: "Disk space"))
                .accessibilityIdentifier("status.right")
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { barWidth = $0 }
        .background(alignment: .leading) { measuring(left: left, right: right) }
        .onAppear { model.start() }
        // the bar is hidden (View ▸ Hide Status Bar) or its window closed: nothing follows the pane any more
        .onDisappear { model.stop() }
        .onChange(of: report.wording, initial: true) { model.layoutReport = report }
        .onChange(of: report.barWidth) { model.layoutReport = report }
        .onChange(of: report.widths) { model.layoutReport = report }
        .onChange(of: report.centerUsed) { model.layoutReport = report }
    }

    // MARK: regions

    private func leftRegion(_ items: [StatusItemContribution], _ wording: StatusFit.Wording) -> some View {
        // "7 items  1 selected (3.2 GB)" — in the short wording the items join up: "7 items · 1 sel."
        HStack(spacing: wording.left == .full ? 16 : 4) { ForEach(items) { $0.view(context) } }
            .environment(\.statusWording, wording)
    }

    private func rightRegion(_ items: [StatusItemContribution], _ wording: StatusFit.Wording) -> some View {
        HStack(spacing: Self.gap) { ForEach(items) { $0.view(context) } }
            .environment(\.statusWording, wording)
    }

    // MARK: measuring

    /// Every wording of both sides, laid out at natural width where nobody sees them.
    private func measuring(left: [StatusItemContribution], right: [StatusItemContribution]) -> some View {
        func wording(_ l: StatusFit.Left, _ r: StatusFit.Right) -> StatusFit.Wording { StatusFit.Wording(left: l, right: r) }
        return ZStack(alignment: .leading) {
            leftRegion(left, wording(.full, .full)).fixedSize().measure(.leftFull, in: $measured)
            leftRegion(left, wording(.short, .full)).fixedSize().measure(.leftShort, in: $measured)
            rightRegion(right, wording(.full, .full)).fixedSize().measure(.rightFull, in: $measured)
            rightRegion(right, wording(.full, .short)).fixedSize().measure(.rightShort, in: $measured)
            rightRegion(right, wording(.full, .hidden)).fixedSize().measure(.rightHidden, in: $measured)
        }
        .environment(\.statusIsMeasured, true)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var fitWidths: StatusFit.Widths? {
        guard let lf = measured[.leftFull], let ls = measured[.leftShort], let rf = measured[.rightFull],
            let rs = measured[.rightShort], let rh = measured[.rightHidden], barWidth > 0
        else { return nil }
        return StatusFit.Widths(leftFull: lf, leftShort: ls, rightFull: rf, rightShort: rs, rightHidden: rh)
    }
}

private extension View {
    /// Writes this view's width into `widths[key]` whenever it changes.
    func measure<Key: Hashable>(_ key: Key, in widths: Binding<[Key: CGFloat]>) -> some View {
        onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { widths.wrappedValue[key] = $0 }
    }
}
