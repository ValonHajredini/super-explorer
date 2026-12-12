import SwiftUI
import SuperExplorerCore

/// Get Info's "Tags" line (I1's seam `GetInfoSeams.tagsRow`): the item's tags with their colour chips, in the order the file keeps
/// them, live — a tag set or taken off anywhere (here, Finder, a terminal) shows at once. Read only; File ▸ Tags… and right-click ▸
/// Tags ▸ change them. No line for an untagged item.
struct TagsInfoRow: View {
    let urls: [URL]

    var body: some View {
        let store = TagStore.shared
        let _ = store.generation  // observed: the line follows every change the store hears of
        let tags = urls.count == 1 ? (store.tags(for: urls[0]) ?? []) : []
        if !tags.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(String(localized: "Tags") + ":")
                    .foregroundStyle(.secondary)
                    .frame(width: GetInfoMetrics.labelWidth, alignment: .trailing)
                // one Text (it wraps like the other lines): chip, name, chip, name…
                tags.enumerated().reduce(Text(verbatim: "")) { line, item in
                    let chip = Text(Image(nsImage: TagImages.chip(for: item.element, size: 10))).baselineOffset(-1)
                    let gap = item.offset == 0 ? "" : "   "
                    return Text("\(line)\(gap)\(chip) \(item.element.name)")
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(String(localized: "Tags: \(store.accessibilityText(for: tags))"))
                .accessibilityIdentifier("get-info.row.tags")
            }
        }
    }
}
