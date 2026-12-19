import SuperExplorerCore
import SwiftUI

/// Settings ▸ Super Drop (NB3b): the one switch **Receive when closed** — a small helper keeps this computer reachable and shows an icon in
/// the menu bar while Super Explorer is closed. Stock `Form`, the secondary notes the other panes use.
struct SuperDropSettingsView: View {
    private let background = SuperDropBackground.shared

    var body: some View {
        Form {
            Toggle(isOn: Binding(get: { background.isOn }, set: { background.set($0) })) {
                Text("Receive when closed")
            }
            .disabled(!background.isAvailable)
            .accessibilityIdentifier("settings.superdrop.receive-when-closed")
            note(Text("Keeps a small icon in the menu bar."))
                .accessibilityIdentifier("settings.superdrop.note")

            if background.isOn && background.status == .needsApproval {
                note(Text("Allow Super Drop in System Settings ▸ General ▸ Login Items."))
                    .accessibilityIdentifier("settings.superdrop.approval")
                LabeledContent {
                    Button("Open Login Items Settings…") { background.openLoginItemsSettings() }
                        .accessibilityIdentifier("settings.superdrop.open-login-items")
                } label: {
                    EmptyView()
                }
            } else if let failure = background.failure {
                note(Text(verbatim: failure))  // the system's own words, never read as markup
                    .accessibilityIdentifier("settings.superdrop.failure")
            }
            if !background.isAvailable {
                note(Text("This copy of Super Explorer has no Super Drop helper, so it cannot receive files when closed."))
                    .accessibilityIdentifier("settings.superdrop.unavailable")
            }
        }
        .formStyle(.columns)
        .padding(20)
        .frame(width: 640, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { background.refresh() }
    }

    private func note(_ text: Text) -> some View {
        LabeledContent {
            text
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 390, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        } label: {
            EmptyView()
        }
    }
}
