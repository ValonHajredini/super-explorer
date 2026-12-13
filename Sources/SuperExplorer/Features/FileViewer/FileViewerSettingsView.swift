import SuperExplorerCore
import SwiftUI

/// The rows Settings ▸ General shows for "Show in Finder" (X7): the checkbox, an explanation, and — when another app holds the
/// setting — who. The checkbox shows the system's real state (`FileViewerStore` looks again each time the pane appears and the app
/// comes forward).
struct FileViewerSettingsRows: View {
    private static let noteWidth: CGFloat = 390
    private let store = FileViewerStore.shared

    var body: some View {
        Group {
            Toggle(isOn: isOn) { Text("Use Super Explorer for “Show in Finder”") }
                .disabled(!store.canSet)
                .padding(.top, 12)
                .accessibilityIdentifier("settings.file-viewer")
            if let name = store.otherName {
                note(Text("Now: \(name)"))
                    .accessibilityIdentifier("settings.file-viewer-now")
            }
            note(
                Text(
                    "When another app shows a file in Finder, it opens in Super Explorer instead. Folders you open on the Desktop or in Finder still open in Finder, unless you turn on the option below."
                )
            )
            .accessibilityIdentifier("settings.file-viewer-note")
        }
        .onAppear { store.refresh() }
    }

    private var isOn: Binding<Bool> {
        Binding(get: { store.isOn }, set: { store.set(on: $0) })
    }

    /// A small grey line under the control above it.
    private func note(_ text: Text) -> some View {
        LabeledContent {
            text
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: Self.noteWidth, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        } label: {
            EmptyView()
        }
    }
}
