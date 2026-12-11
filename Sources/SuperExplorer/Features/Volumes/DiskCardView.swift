import SuperExplorerCore
import SwiftUI

/// The card pinned to the bottom of the sidebar: the volume the active pane's folder lives on, how full it is (the system's
/// capacity bar) and "120 GB available of 494 GB". It re-reads the free space when the pane goes somewhere and every 30 s
/// while the sidebar is on screen.
struct DiskCardView: View {
    let context: WindowContext

    var body: some View {
        let store = VolumesStore.shared
        let folder = context.model.activePane.path
        let volume = store.volume(for: folder)
        Group {
            if let volume, let fraction = volume.usedFraction, let caption = DiskUsage.caption(available: volume.available, total: volume.total) {
                VStack(alignment: .leading, spacing: 6) {
                    Label(volume.name, systemImage: volume.symbol)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .accessibilityIdentifier("sidebar.disk-card.name")
                    Gauge(value: fraction) { EmptyView() }
                        .gaugeStyle(.linearCapacity)
                        .tint(.accentColor)
                        .accessibilityLabel("\(volume.name) capacity")
                        .accessibilityValue("\(Int((fraction * 100).rounded())) percent used")
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("sidebar.disk-card.caption")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        .task(id: folder) { await store.refreshCapacity(for: folder) }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                await store.refreshCapacity(for: context.model.activePane.path)
            }
        }
    }
}
