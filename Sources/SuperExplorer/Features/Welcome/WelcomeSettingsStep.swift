import AppKit
import SuperExplorerCore
import SwiftUI

/// Step 5, "Make it yours": the same switches as Settings, bound to the same stores (`PreferencesStore`, `FileViewerStore`, `LoginItems`) —
/// there is no second copy of any state here. Everything starts as it is on this Mac (off for a new user).
struct WelcomeSettingsStep: View {
    private let flow = WelcomeFlow.shared
    private let preferences = PreferencesStore.shared
    private let fileViewer = FileViewerStore.shared
    private let login = LoginItems.shared

    var body: some View {
        VStack(spacing: 0) {
            Spacer().frame(height: 48)
            VStack(spacing: 6) {
                Text("Make it yours")
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("welcome.title")
                Text("You can change all of this later in Settings.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("welcome.subtitle")
            }
            Spacer().frame(height: 24)
            VStack(spacing: 16) {
                foldersCard
                switchesCard
            }
            .frame(width: WelcomeRootView.columnWidth)
            Spacer(minLength: 0)
        }
        .onAppear {
            fileViewer.refresh()
            login.refresh()
        }
    }

    // MARK: your folders

    private var foldersCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Your folders")
                .font(.headline)
            HStack(alignment: .top, spacing: 16) {
                Text("macOS asks before an app may see your Desktop, Documents and Downloads. Allow them now, so it does not interrupt you later.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Allow Access…") { flow.allowAccess(home: AppServices.shared.environment.home) }
                    .disabled(flow.isAsking)
                    .accessibilityIdentifier("welcome.allow-access")
            }
            if !flow.access.isEmpty || flow.isAsking {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(WelcomeFolders.names, id: \.self) { name in
                        if let answer = flow.access[name] {
                            HStack(spacing: 6) {
                                Image(systemName: answer == .allowed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(answer == .allowed ? Color.green : Color.orange)
                                    .accessibilityHidden(true)
                                Text(WelcomeFolders.line(name: name, answer: answer))
                            }
                            .font(.subheadline)
                            .accessibilityIdentifier("welcome.access.\(name)")
                        } else if flow.asking == name {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small).scaleEffect(0.8).frame(width: 16, height: 16)
                                Text("\(name)…")
                            }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("welcome.access.\(name)")
                        }
                    }
                    if flow.anyRefused {
                        Button("Open Privacy Settings…") { PrivacySettings.open(.filesAndFolders) }
                            .controlSize(.small)
                            .padding(.top, 3)
                            .accessibilityIdentifier("welcome.open-privacy")
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
    }

    // MARK: the choices

    private var switchesCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Default view:")
                Spacer(minLength: 12)
                SettingsPopUp(
                    lines: viewLines, selection: preferences.preferences.defaultView ?? "", identifier: "welcome.default-view",
                    label: String(localized: "Default view"),
                    pick: { id in preferences.update { $0.defaultView = id.isEmpty ? nil : id } }
                )
                .fixedSize()
            }
            .padding(.vertical, 10)
            divider
            switchRow(
                title: String(localized: "Use Super Explorer for “Show in Finder”"),
                note: String(localized: "Other apps show files here instead of in Finder."),
                isOn: Binding(get: { fileViewer.isOn }, set: { fileViewer.set(on: $0) }), identifier: "welcome.switch.file-viewer"
            )
            .disabled(!fileViewer.canSet)
            divider
            switchRow(
                title: String(localized: "Open folders from the Desktop and Finder here"),
                note: String(localized: "Works while Super Explorer is open. macOS asks you to allow it once."),
                isOn: Binding(
                    get: { preferences.preferences.takesOverFinderFolders },
                    set: { on in preferences.update { $0.takesOverFinderFolders = on } }),
                identifier: "welcome.switch.finder-takeover")
            divider
            switchRow(
                title: String(localized: "Open Super Explorer at login"), note: nil,
                isOn: Binding(get: { login.isOn }, set: { login.set($0) }), identifier: "welcome.switch.login")
            if login.status == .needsApproval {
                HStack(spacing: 10) {
                    Text("Allow Super Explorer in System Settings ▸ General ▸ Login Items.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("welcome.login.approval")
                    Spacer(minLength: 8)
                    Button("Open Login Items Settings…") { login.openSystemSettings() }
                        .controlSize(.small)
                        .accessibilityIdentifier("welcome.login.open-settings")
                }
                .padding(.bottom, 10)
            } else if let failure = login.failure {
                Text(verbatim: failure)  // the system's own words, shown as they are
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 10)
                    .accessibilityIdentifier("welcome.login.failure")
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
    }

    private var divider: some View { Divider().opacity(0.6) }

    private func switchRow(title: String, note: String?, isOn: Binding<Bool>, identifier: String) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let note {
                    Text(note)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityIdentifier(identifier)
        }
        .padding(.vertical, 8)
    }

    /// The lines Settings ▸ General's "Default view" pop-up has.
    private var viewLines: [SettingsPopUp.Line] {
        [.init(title: String(localized: "Same as current"), value: ""), .separator]
            + PreferencesStore.views.map { .init(title: $0.label, value: $0.id) }
    }
}
