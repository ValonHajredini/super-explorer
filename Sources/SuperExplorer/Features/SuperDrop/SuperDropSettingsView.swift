import SuperExplorerCore
import SwiftUI

/// Settings ▸ Super Drop (NB3b): the one switch **Receive when closed** — a small helper keeps this computer reachable and shows an icon in
/// the menu bar while Super Explorer is closed. Stock `Form`, the secondary notes the other panes use.
struct SuperDropSettingsView: View {
    private let background = SuperDropBackground.shared
    private let trust = SuperDropTrust.shared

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

            // NB7 (§14): the computers the person trusts and the ones they blocked
            Section {
                computers(trust.book.trusted, kind: "trusted", empty: String(localized: "No computer is trusted yet. Choose Trust… in a computer’s menu on the map.")) { entry in
                    Button(String(localized: "Stop Trusting")) { trust.stopTrusting(entry.id) }
                        .accessibilityIdentifier("settings.superdrop.stop-trusting:\(entry.id.string)")
                }
            } header: {
                Text("Trusted computers").font(.headline)
            }
            Section {
                computers(trust.book.blocked, kind: "blocked", empty: String(localized: "No computer is blocked.")) { entry in
                    Button(String(localized: "Unblock")) { trust.unblock(entry.id) }
                        .accessibilityIdentifier("settings.superdrop.unblock:\(entry.id.string)")
                }
            } header: {
                Text("Blocked computers").font(.headline)
            }
        }
        .formStyle(.columns)
        .padding(20)
        .frame(width: 640, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            background.refresh()
            trust.reload()
        }
    }

    /// One list: name, short ID, since — and the one action. A stock grid of labelled rows.
    @ViewBuilder private func computers<Action: View>(
        _ list: [SuperDropTrustEntry], kind: String, empty: String, @ViewBuilder action: @escaping (SuperDropTrustEntry) -> Action
    ) -> some View {
        if list.isEmpty {
            note(Text(verbatim: empty))
                .accessibilityIdentifier("settings.superdrop.\(kind).empty")
        } else {
            ForEach(list, id: \.id) { entry in
                LabeledContent {
                    action(entry)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(verbatim: entry.name).lineLimit(1).truncationMode(.middle)
                            if kind == "trusted" { SuperDropTrustedSeal() }
                        }
                        .accessibilityIdentifier("settings.superdrop.\(kind).name:\(entry.id.string)")
                        Text("\(entry.id.shortString) · since \(entry.since.formatted(.dateTime.day().month().year()))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("settings.superdrop.\(kind).detail:\(entry.id.string)")
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("settings.superdrop.\(kind):\(entry.id.string)")
            }
        }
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
