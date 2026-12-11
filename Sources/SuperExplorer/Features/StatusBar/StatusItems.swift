import SuperExplorerCore
import SwiftUI

/// "7 items" / "7 items, 3 groups" — the left of the bar. The short wording drops the groups part.
struct StatusItemCountView: View {
    let context: WindowContext
    @Environment(\.statusWording) private var wording

    var body: some View {
        let model = StatusBarModel.model(for: context)
        let pane = context.model.activePane
        if model.listsFolder(pane) {
            let count = context.model.paneEntries(pane.id).entries.count
            let groups = StatusBarSeams.shared.groupCount?(context.paneContext(pane.id)) ?? 0
            Text(StatusText.items(count, groups: groups, short: wording.left == .short))
                .accessibilityIdentifier("status.item-count")
        }
    }
}

/// "1 selected (3.2 GB)" — short: "· 1 sel.". The count is the selection's; the size is `StatusBarModel`'s sum.
struct StatusSelectionView: View {
    let context: WindowContext
    @Environment(\.statusWording) private var wording

    var body: some View {
        let model = StatusBarModel.model(for: context)
        let pane = context.model.activePane
        let selected = pane.selection.count
        if selected > 0, model.listsFolder(pane) {
            let short = wording.left == .short
            let size = short ? nil : StatusText.selectionSize(model.selectionSummary)
            HStack(spacing: 3) {
                if short { Text("·").accessibilityHidden(true) }
                Text(StatusText.selected(selected, short: short)).accessibilityIdentifier("status.selection")
                if let size {
                    Text(size)
                        .help(helpText(model.selectionSummary))
                        .accessibilityLabel(StatusText.selectionSizeSpoken(model.selectionSummary) ?? size)
                        .accessibilityIdentifier("status.selection-size")
                }
            }
        }
    }

    /// The tooltip: what the total leaves out, while it leaves something out.
    private func helpText(_ summary: SelectionSummary?) -> String {
        guard let summary, summary.folders > 0, !summary.isComplete else { return "" }
        return String(localized: "Folders are not counted in the size yet.")
    }
}

/// "Macintosh HD · 412 GB of 994 GB free" — short "412 GB free" — for the volume of the active pane's folder. Order 1 of the
/// right region, so the icon-size slider (order 5) keeps the far-right place Finder gives it.
struct StatusVolumeView: View {
    let context: WindowContext
    @Environment(\.statusWording) private var wording

    var body: some View {
        let folder = context.model.activePane.path
        if wording.right != .hidden, let volume = VolumesStore.shared.volume(for: folder),
            let text = StatusText.volume(name: volume.name, available: volume.available, total: volume.total, short: wording.right == .short)
        {
            Text(text)
                .help(detail(volume))
                .accessibilityIdentifier("status.volume")
        }
    }

    /// The tooltip: the exact numbers behind the rounded ones.
    private func detail(_ volume: VolumeInfo) -> String {
        guard let available = volume.available, let total = volume.total else { return "" }
        return String(localized: "\(volume.name): \(Formatting.formatSize(available)) available of \(Formatting.formatSize(total))")
    }
}
