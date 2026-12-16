import SuperExplorerCore
import SwiftUI

/// Settings ▸ Updates (X19): the version, **Check for Updates**, what it found (the "available" line in green, with **Update Now** and
/// **What's New**), when it last looked, and whether the app looks by itself.
struct UpdatesSettingsView: View {
    private let updater = Updater.shared

    var body: some View {
        let state = updater.state
        Form {
            Text(UpdateWords.versionLine(updater.aboutInfo))
                .font(.headline)
                .accessibilityIdentifier("updates.version")

            HStack(spacing: 12) {
                Button(String(localized: "Check for Updates")) { CommandDispatcher.shared.run(commandID: "updates.check") }
                    .disabled(!UpdateSchedule.mayCheckNow(state))
                    .accessibilityIdentifier("updates.check")
                if case .checking = state { ProgressView().controlSize(.small) }
            }
            .padding(.top, 8)

            let status = UpdateWords.status(state)
            if !status.isEmpty {
                Text(status)
                    .foregroundStyle(statusColor(state))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("updates.status")
                    .padding(.top, 4)
            }

            if let known = updater.known, offersInstall(state) {
                HStack(spacing: 12) {
                    Button(installTitle(state)) { CommandDispatcher.shared.run(commandID: "updates.install") }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        .disabled(state.isBusy)
                        .accessibilityIdentifier("updates.install")
                    Button(String(localized: "What's New")) { AppServices.shared.opener.openLink(known.pageURL) }
                        .accessibilityIdentifier("updates.whats-new")
                }
                .padding(.top, 4)
            }

            Text(UpdateWords.lastChecked(updater.settings.lastChecked))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("updates.last-checked")
                .padding(.top, 8)

            Toggle(isOn: Binding(get: { updater.automatic }, set: { updater.setAutomatic($0) })) {
                Text("Automatically check for updates")
            }
            .accessibilityIdentifier("updates.automatic")
            .padding(.top, 12)
        }
        .formStyle(.columns)
        .padding(20)
        .frame(width: 640, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func statusColor(_ state: UpdateState) -> Color {
        switch state {
        case .available, .downloading, .preparing, .readyToRestart: .green
        default: .primary
        }
    }

    private func offersInstall(_ state: UpdateState) -> Bool {
        switch state {
        case .available, .downloading, .preparing, .readyToRestart, .failed, .checking: true
        case .idle, .upToDate: false
        }
    }

    private func installTitle(_ state: UpdateState) -> String {
        if case .readyToRestart = state { return String(localized: "Restart to Update") }
        return String(localized: "Update Now")
    }
}
