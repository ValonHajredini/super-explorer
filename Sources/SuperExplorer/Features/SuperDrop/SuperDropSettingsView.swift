import SuperExplorerCore
import SwiftUI

/// Settings ▸ Super Drop (NB3b): the one switch **Receive when closed** — a small helper keeps this computer reachable and shows an icon in
/// the menu bar while Super Explorer is closed. Stock `Form`, the secondary notes the other panes use.
struct SuperDropSettingsView: View {
    private let background = SuperDropBackground.shared
    private let trust = SuperDropTrust.shared
    private let visibility = SuperDropVisibilityCenter.shared
    private let receive = SuperDropReceiveCenter.shared
    private let bluetooth = SuperDropBluetoothCenter.shared
    private let passOn = SuperDropPassOnCenter.shared

    private let profile = SuperDropProfileCenter.shared
    /// What the Name field holds as it is typed (trimmed when the field is left).
    @State private var nameDraft = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        Form {
            // NB10 (§17.6): this Mac's own name and colour, as the other computers see them
            LabeledContent(String(localized: "Name")) {
                TextField(String(localized: "Name"), text: $nameDraft, prompt: Text(verbatim: SuperDropMachine.computerName(environment: AppServices.shared.environment)))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: Self.contentWidth)
                    .focused($nameFocused)
                    .onChange(of: nameDraft) { _, new in
                        let shown = profile.setName(new)
                        if shown != new { nameDraft = shown }
                    }
                    .onChange(of: nameFocused) { _, focused in
                        if !focused { nameDraft = SuperDropProfile.normalized(name: nameDraft) ?? "" }
                    }
                    .onSubmit { nameDraft = SuperDropProfile.normalized(name: nameDraft) ?? "" }
                    .accessibilityLabel(String(localized: "Name"))
                    .accessibilityIdentifier("settings.superdrop.name")
            }
            note(SuperDropProfile.isAtLimit(nameDraft) ? Text("That is as long as a name can be (63 bytes).") : Text("Leave it empty to use this computer’s name. Other computers see this name."))
                .accessibilityIdentifier(SuperDropProfile.isAtLimit(nameDraft) ? "settings.superdrop.name-limit" : "settings.superdrop.name-note")
            LabeledContent(String(localized: "Colour")) {
                SettingsPopUp(
                    lines: [.init(title: String(localized: "Automatic"), value: "automatic"), .separator]
                        + SuperDropIdenticon.hueNames.map { .init(title: SuperDropColourText.title($0), value: $0) },
                    selection: profile.profile.colour ?? "automatic", identifier: "settings.superdrop.colour", label: String(localized: "Colour")
                ) { value in profile.setColour(value == "automatic" ? nil : value) }
                .fixedSize()
            }
            note(Text("The colour of this Mac’s picture on other computers’ maps."))
                .accessibilityIdentifier("settings.superdrop.colour-note")
            Divider()
            // NB9 (§16.1): who can see this Mac, for the network it is on now
            LabeledContent(String(localized: "Who can see this Mac")) {
                SettingsPopUp(
                    lines: SuperDropVisibility.allCases.map { .init(title: $0.choiceText, value: $0.rawValue) },
                    selection: visibility.mode.rawValue, identifier: "settings.superdrop.visibility", label: String(localized: "Who can see this Mac")
                ) { value in
                    if let choice = SuperDropVisibility(rawValue: value) { visibility.choose(choice) }
                }
                .fixedSize()
            }
            note(Text(visibility.isNew ? String(localized: "This is a new network, so nobody can see this Mac here until you choose.") : String(localized: "This choice is remembered for this network.")))
                .accessibilityIdentifier("settings.superdrop.visibility-note")
            LabeledContent(String(localized: "Save received files to")) {
                SettingsPopUp(
                    lines: receiveLines, selection: receive.resolution.isChosen ? Self.chosen : Self.downloads,
                    identifier: "settings.superdrop.receive-folder", label: String(localized: "Save received files to")
                ) { value in
                    switch value {
                    case Self.downloads: receive.useDownloads()
                    case Self.other: receive.chooseFolder(in: SettingsWindowController.shared.window)
                    default: break
                    }
                }
                .fixedSize()
            }
            if let text = receive.noticeText {
                LabeledContent {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: text)
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("settings.superdrop.receive-notice")
                        Spacer(minLength: 8)
                        Button(String(localized: "OK")) { receive.dismissNotice() }
                            .controlSize(.small)
                            .accessibilityIdentifier("settings.superdrop.receive-notice-dismiss")
                    }
                    .frame(width: Self.contentWidth, alignment: .leading)
                } label: {
                    EmptyView()
                }
            }
            Divider()
            // NB13 (§20.1): Bluetooth, off until it is ticked here (or on the map): only then does macOS ask
            Toggle(isOn: Binding(get: { bluetooth.enabled }, set: { bluetooth.setEnabled($0) })) {
                Text("Use Bluetooth to arrange the map")
            }
            .accessibilityIdentifier("settings.superdrop.bluetooth")
            note(Text("Super Drop measures roughly how far the other computers are and puts them on the map where they really are. The signal has no name and changes every 15 minutes. Files never go over Bluetooth."))
                .accessibilityIdentifier("settings.superdrop.bluetooth-note")
            if let problem = bluetooth.problemText {
                note(Text(verbatim: problem))
                    .accessibilityIdentifier("settings.superdrop.bluetooth-problem")
                if bluetooth.problemIsPermission {
                    LabeledContent {
                        Button("Open Bluetooth Settings…") { bluetooth.openPrivacySettings() }
                            .accessibilityIdentifier("settings.superdrop.bluetooth-open-settings")
                    } label: {
                        EmptyView()
                    }
                }
            }
            Divider()
            Toggle(isOn: Binding(get: { background.isOn }, set: { background.set($0) })) {
                Text("Receive when closed")
            }
            .disabled(!background.isAvailable)
            .accessibilityIdentifier("settings.superdrop.receive-when-closed")
            note(Text("Keeps a small icon in the menu bar."))
                .accessibilityIdentifier("settings.superdrop.note")
            // NB15 (§22.1): the same switch, with Bluetooth on, also keeps the map ready; this says what it does now
            note(
                bluetooth.isEnabled
                    ? Text("With Bluetooth on, the helper also keeps watch for trusted computers near this Mac while Super Explorer is closed, so the map is ready when you open it. It listens for 2 seconds in every 30. macOS may ask once more, for Super Drop.")
                    : Text("Turn on Bluetooth above and the helper also keeps watch for trusted computers near this Mac while Super Explorer is closed."))
                .accessibilityIdentifier("settings.superdrop.ready-note")
            // NB16 (§23.10): the Bluetooth watch also passes other computers' signals on, so a far computer can be seen and asked
            Toggle(isOn: Binding(get: { passOn.helpOn }, set: { passOn.setHelp($0) })) {
                Text("Help pass signals on")
            }
            .disabled(!background.isAvailable)
            .accessibilityIdentifier("settings.superdrop.help-pass-on")
            note(
                background.isAvailable
                    ? Text("Passes on the signals of other computers, with no names, so a computer that is out of reach of one Mac can be seen and asked through another. Nothing you receive or send goes through it, and you are never asked.")
                    : Text("Needs “Receive when closed” above, which is not available here."))
                .accessibilityIdentifier("settings.superdrop.help-pass-on-note")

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
                    .fixedSize()
                    .accessibilityIdentifier("settings.superdrop.stop-trusting:\(entry.id.string)")
            } detail: { entry in
                // under the name, on its own line: beside the button it wrapped over three lines and the button was cut to "Stop Trusti…"
                Toggle(String(localized: "Accept without asking"), isOn: Binding(get: { entry.acceptWithoutAsking }, set: { trust.setAcceptWithoutAsking(entry.id, $0) }))
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .lineLimit(1)
                    .help(String(localized: "Files from this computer arrive at once, with a notification instead of a question."))
                    .accessibilityIdentifier("settings.superdrop.accept-without-asking:\(entry.id.string)")
            }
            computers(String(localized: "Blocked computers"), trust.book.blocked, kind: "blocked", empty: String(localized: "No computer is blocked.")) { entry in
                Button(String(localized: "Unblock")) { trust.unblock(entry.id) }
                    .fixedSize()
                    .accessibilityIdentifier("settings.superdrop.unblock:\(entry.id.string)")
            } detail: { _ in
                EmptyView()
            }
        }
        .formStyle(.columns)
        .padding(20)
        .frame(width: 640, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            nameDraft = profile.profile.name ?? ""
            background.refresh()
            trust.reload()
            receive.refresh()
        }
    }

    static let contentWidth: CGFloat = 390
    private static let downloads = "downloads"
    private static let chosen = "chosen"
    private static let other = "other"

    private var receiveLines: [SettingsPopUp.Line] {
        let downloadsPath = SuperDropReceiving.downloadsFolder(environment: AppServices.shared.environment).path
        var lines = [SettingsPopUp.Line(title: String(localized: "Downloads"), value: Self.downloads, iconPath: downloadsPath)]
        if receive.resolution.isChosen {
            lines.append(.init(title: receive.title, value: Self.chosen, iconPath: receive.resolution.folder.path))
        }
        lines += [.separator, .init(title: String(localized: "Other…"), value: Self.other)]
        return lines
    }

    /// One list: its title in the label column; a row per computer in the content column — name (and the seal), short ID and date, and the one action.
    @ViewBuilder private func computers<Action: View, Detail: View>(
        _ title: String, _ list: [SuperDropTrustEntry], kind: String, empty: String, @ViewBuilder action: @escaping (SuperDropTrustEntry) -> Action,
        @ViewBuilder detail: @escaping (SuperDropTrustEntry) -> Detail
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
                                detail(entry)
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

/// The eight hue names of rule book §4 in the person's language (the wire carries the English names only).
enum SuperDropColourText {
    static func title(_ name: String?) -> String {
        switch name {
        case nil: String(localized: "Automatic")
        case "red": String(localized: "Red")
        case "orange": String(localized: "Orange")
        case "yellow": String(localized: "Yellow")
        case "green": String(localized: "Green")
        case "teal": String(localized: "Teal")
        case "blue": String(localized: "Blue")
        case "purple": String(localized: "Purple")
        case "pink": String(localized: "Pink")
        default: name ?? ""
        }
    }
}
