import AppKit
import SwiftUI

/// The two checkboxes of Settings ▸ General that make Super Explorer the place folders open (X8): the Desktop / Finder takeover and
/// "at login" (the takeover works only while the app runs). Rows of the General form, in the secondary style the other notes use.
struct FinderTakeoverSettings: View {
    private static let noteWidth: CGFloat = 390

    private let preferences = PreferencesStore.shared
    private let takeover = FinderTakeover.shared
    private let login = LoginItems.shared

    var body: some View {
        let enabled = preferences.preferences.takesOverFinderFolders
        Toggle(isOn: takeoverBinding) { Text("Open folders from the Desktop and Finder in Super Explorer") }
            .padding(.top, 12)
            .accessibilityIdentifier("settings.finder-takeover")
        note(
            Text(takeover.seesDesktopClicks
                ? "Works while Super Explorer is open. Folders on the Desktop open here directly; for others Finder’s window shows for a moment first. Hold ⌥ to keep a folder in Finder."
                : "Works while Super Explorer is open. Finder’s window shows for a moment, then the folder opens here. Hold ⌥ to keep a folder in Finder.")
        )
        .accessibilityIdentifier("settings.finder-takeover.note")

        if enabled && !takeover.seesDesktopClicks {
            note(Text("Super Explorer can open Desktop folders without Finder’s window. macOS asks you to allow that once, in Privacy & Security."))
                .accessibilityIdentifier("settings.finder-takeover.direct-note")
            LabeledContent {
                Button("Open Desktop Folders Directly…") { takeover.askForDesktopClicks() }
                    .accessibilityIdentifier("settings.finder-takeover.direct")
            } label: {
                EmptyView()
            }
        }

        if enabled && takeover.access == .denied {
            note(Text("Super Explorer may not control Finder, so it can’t take folders over. Allow it in System Settings ▸ Privacy & Security ▸ Automation."))
                .accessibilityIdentifier("settings.finder-takeover.denied")
            LabeledContent {
                Button("Open Automation Settings…") { _ = CommandDispatcher.shared.run(commandID: FinderTakeoverFeature.openAutomationSettings) }
                    .accessibilityIdentifier("settings.finder-takeover.open-automation")
            } label: {
                EmptyView()
            }
        }

        Toggle(isOn: loginBinding) { Text("Open Super Explorer at login") }
            .padding(.top, 8)
            .accessibilityIdentifier("settings.open-at-login")
            .onAppear { login.refresh() }
        if login.status == .needsApproval {
            note(Text("Allow Super Explorer in System Settings ▸ General ▸ Login Items."))
                .accessibilityIdentifier("settings.open-at-login.approval")
            LabeledContent {
                Button("Open Login Items Settings…") { login.openSystemSettings() }
                    .accessibilityIdentifier("settings.open-at-login.open-settings")
            } label: {
                EmptyView()
            }
        } else if let failure = login.failure {
            note(Text(verbatim: failure))   // the system's own words: shown as they are, never read as markup
                .accessibilityIdentifier("settings.open-at-login.failure")
        }
    }

    private var takeoverBinding: Binding<Bool> {
        Binding(
            get: { preferences.preferences.takesOverFinderFolders },
            set: { on in preferences.update { $0.takesOverFinderFolders = on } })
    }

    private var loginBinding: Binding<Bool> {
        Binding(get: { login.isOn }, set: { login.set($0) })
    }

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
