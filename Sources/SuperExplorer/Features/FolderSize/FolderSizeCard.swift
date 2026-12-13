import AppKit
import SuperExplorerCore
import SwiftUI

/// What the sidebar disk card says about the folder it follows — one place for the words, so the card and the test driver's
/// `state.features["folder-size"].diskCard` can never disagree.
struct FolderSizeCardModel: Equatable {
    var kind: FolderSizePolicy.Target.Kind
    var path: String
    var kicker: String
    var name: String
    /// "3.2 GB", "Calculating… 1.2 GB" or "—" (a volume's root until "Calculate" is pressed).
    var size: String
    /// "Light blue in the bar = Documents" / "Too small to show in the bar"; nil while there is no slice to explain.
    var legend: String?
    var isCalculating: Bool
    /// A volume's root, not measured until the person says so.
    var needsCalculate: Bool
    /// The bar: nil until the folder is measured (or when it lives on another volume).
    var segments: DiskBar.Segments?

    @MainActor
    static func make(context: WindowContext, volume: VolumeInfo) -> FolderSizeCardModel? {
        let state = FolderSizeWindowState.state(for: context)
        guard let target = state.target else { return nil }
        let store = FolderSizeStore.shared
        _ = store.version  // answers coming in redraw the card
        // (the root of the start-up disk is "/" to a URL: the card says the disk's name)
        let name = target.url.isFilesystemRoot ? volume.name : target.url.lastPathComponent
        var model = FolderSizeCardModel(
            kind: target.kind, path: target.url.path, kicker: DiskBar.kicker(target.kind), name: name, size: "—", legend: nil,
            isCalculating: false, needsCalculate: false, segments: nil)
        guard state.targetIsMeasured else {
            model.needsCalculate = true
            return model
        }
        guard let result = store.result(of: target.url) else {
            model.isCalculating = true
            model.size = FolderSizeText.calculating(soFar: store.progressBytes(of: target.url))
            return model
        }
        model.size = result.isUnreadable ? "—" : Formatting.formatSize(result.bytes)
        if !result.isUnreadable, state.onCardVolume, let total = volume.total, let available = volume.available {
            let segments = DiskBar.segments(total: total, used: max(0, total - available), highlight: result.bytes)
            model.segments = segments
            model.legend = DiskBar.legend(name: name, tooSmall: segments.highlightTooSmall)
        }
        return model
    }
}

/// The disk card's usage bar: the accent for what is used, a light blue slice of it for the selected / current folder, the system's
/// quaternary fill for what is free. System colours only.
struct FolderSizeDiskBar: View {
    let context: WindowContext
    let volume: VolumeInfo

    var body: some View {
        let model = FolderSizeCardModel.make(context: context, volume: volume)
        let fraction = volume.usedFraction ?? 0
        let segments = model?.segments ?? DiskBar.Segments(used: fraction, highlight: 0, highlightTooSmall: false)
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Rectangle().fill(.quaternary)
                HStack(spacing: 0) {
                    Rectangle().fill(Color.accentColor).frame(width: width * segments.used)
                    // (the legend calls the slice light blue, so it is the system's blue whatever the accent is)
                    Rectangle().fill(Color.blue.mix(with: .white, by: 0.55)).frame(width: width * segments.highlight)
                        .accessibilityIdentifier("folder-size.card.slice")
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityIdentifier("folder-size.card.bar")
        .accessibilityLabel(String(localized: "\(volume.name) capacity"))
        .accessibilityValue(String(localized: "\(Int((fraction * 100).rounded())) percent used"))
    }
}

/// "Selected folder · Documents · 3.2 GB" and "Light blue in the bar = Documents", under the card's caption.
struct FolderSizeCardFooter: View {
    let context: WindowContext
    let volume: VolumeInfo

    var body: some View {
        if let model = FolderSizeCardModel.make(context: context, volume: volume) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(nsImage: AppServices.shared.icons.pathIcon(model.path, size: 16))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(model.kicker)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("folder-size.card.kicker")
                        HStack(spacing: 4) {
                            Text(model.name)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .accessibilityIdentifier("folder-size.card.name")
                            Spacer(minLength: 4)
                            if model.needsCalculate {
                                Button(String(localized: "Calculate")) { FolderSizeWindowState.state(for: context).calculate() }
                                    .controlSize(.small)
                                    .accessibilityIdentifier("folder-size.card.calculate")
                            } else {
                                Text(model.size)
                                    .font(.caption.weight(.semibold))
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .accessibilityIdentifier("folder-size.card.size")
                            }
                        }
                    }
                }
                if let legend = model.legend {
                    Text(legend)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("folder-size.card.legend")
                }
            }
            .padding(.top, 4)
        }
    }
}
