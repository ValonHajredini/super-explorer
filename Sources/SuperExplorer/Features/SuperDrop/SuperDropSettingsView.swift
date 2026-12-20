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

            // NB7 (§14): the computers the person trusts and the ones they blocked. Stock column form: the title in the label column,
            // the rows (name, short ID and date on one side, the one button on the other) in the content column.
            if trust.damaged {
                LabeledContent {
                    Text("The list of trusted and blocked computers could not be read completely. Nobody is trusted from what was lost, and a computer you blocked may be able to ask again. Check the lists below.")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                        .frame(width: Self.contentWidth, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.superdrop.trust-damaged")
                } label: {
                    EmptyView()
                }
            }
            Divider()
            computers(
                String(localized: "Trusted computers"), trust.book.trusted, kind: "trusted",
                empty: String(localized: "No computer is trusted yet. Choose Trust… in a computer’s menu on the map.")
            ) { entry in
                Button(String(localized: "Stop Trusting")) { trust.stopTrusting(entry.id) }
                    .accessibilityIdentifier("settings.superdrop.stop-trusting:\(entry.id.string)")
            }
            computers(String(localized: "Blocked computers"), trust.book.blocked, kind: "blocked", empty: String(localized: "No computer is blocked.")) { entry in
                Button(String(localized: "Unblock")) { trust.unblock(entry.id) }
                    .accessibilityIdentifier("settings.superdrop.unblock:\(entry.id.string)")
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

    static let contentWidth: CGFloat = 390

    /// One list: its title in the label column; a row per computer in the content column — name (and the seal), short ID and date, and the one action.
    @ViewBuilder private func computers<Action: View>(
        _ title: String, _ list: [SuperDropTrustEntry], kind: String, empty: String, @ViewBuilder action: @escaping (SuperDropTrustEntry) -> Action
    ) -> some View {
        LabeledContent(title) {
            if list.isEmpty {
                Text(verbatim: empty)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: Self.contentWidth, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.superdrop.\(kind).empty")
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(list, id: \.id) { entry in
                        HStack(alignment: .center, spacing: 12) {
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
                            Spacer(minLength: 8)
                            action(entry)
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("settings.superdrop.\(kind):\(entry.id.string)")
                    }
                }
                .frame(width: Self.contentWidth, alignment: .leading)
            }
        }
    }

    private func note(_ text: Text) -> some View {
        LabeledContent {
            text
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: Self.contentWidth, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        } label: {
            EmptyView()
        }
    }
}
