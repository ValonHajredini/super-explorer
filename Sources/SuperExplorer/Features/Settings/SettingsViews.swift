import AppKit
import SuperExplorerCore
import SwiftUI

/// Settings ▸ General: where new windows and tabs open, the view they start in, hidden files. Every change applies at once.
struct GeneralSettingsView: View {
    /// The explanations wrap at this width (a column form does not wrap them by itself).
    private static let noteWidth: CGFloat = 390

    private let store = PreferencesStore.shared

    var body: some View {
        let preferences = store.preferences
        Form {
            Picker(selection: newWindows) {
                Text("Current folder").tag(AppPreferences.NewWindows.current)
                Text("Home folder").tag(AppPreferences.NewWindows.home)
                Text("Chosen folder").tag(AppPreferences.NewWindows.folder)
            } label: {
                Text("New windows and tabs open:")
            }
            .pickerStyle(.radioGroup)
            .accessibilityIdentifier("settings.new-windows")

            LabeledContent {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if let folder = preferences.folder {
                            Image(nsImage: AppServices.shared.icons.pathIcon(folder, size: 16))
                                .accessibilityHidden(true)
                            Text(PathUtil.folderTitle(PathUtil.url(folder), rootName: String(localized: "Macintosh HD")))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(folder)
                                .accessibilityIdentifier("settings.folder-name")
                        }
                        Button("Choose Folder…") { store.chooseFolder(in: SettingsWindowController.shared.window) }
                            .accessibilityIdentifier("settings.choose-folder")
                    }
                    if preferences.effectiveNewWindows == .folder && store.folderMissing {
                        Text("That folder is gone. New windows and tabs open in the current folder until you choose another.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(width: Self.noteWidth, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("settings.folder-gone")
                    }
                }
            } label: {
                EmptyView()
            }
            .padding(.bottom, 12)

            Picker(selection: defaultView) {
                Text("Same as current").tag("")
                ForEach(PreferencesStore.views, id: \.id) { view in
                    Text(view.label).tag(view.id)
                }
            } label: {
                Text("Default view:")
            }
            .pickerStyle(.radioGroup)
            .horizontalRadioGroupLayout()
            .accessibilityIdentifier("settings.default-view")

            LabeledContent {
                Text("Used by new windows and tabs. A folder you chose a view for keeps it.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: Self.noteWidth, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            } label: {
                EmptyView()
            }

            Toggle(isOn: showHidden) { Text("Show hidden files") }
                .padding(.top, 12)
                .accessibilityIdentifier("settings.show-hidden")
        }
        .formStyle(.columns)
        .padding(20)
        .frame(width: 640)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var newWindows: Binding<AppPreferences.NewWindows> {
        Binding(
            get: { store.preferences.effectiveNewWindows },
            set: { choice in
                // no folder chosen yet: ask for one — the choice moves only when there is one
                if choice == .folder && store.preferences.folder == nil {
                    store.chooseFolder(in: SettingsWindowController.shared.window)
                } else {
                    store.update { $0.newWindows = choice }
                    Task { await store.verifyFolder() }
                }
            })
    }

    private var defaultView: Binding<String> {
        Binding(
            get: { store.preferences.defaultView ?? "" },
            set: { id in store.update { $0.defaultView = id.isEmpty ? nil : id } })
    }

    private var showHidden: Binding<Bool> {
        Binding(get: { store.preferences.showHidden }, set: { store.setShowHidden($0) })
    }
}

/// Settings ▸ Sidebar: which sections show. Favorites is always there, as the places of the sidebar.
struct SidebarSettingsView: View {
    var body: some View {
        Form {
            LabeledContent {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Drop Stack", isOn: dropStack)
                        .accessibilityIdentifier("settings.sidebar.dropstack")
                    section(String(localized: "Groups"), id: "groups")
                    section(String(localized: "Locations"), id: "locations")
                    section(String(localized: "Tags"), id: "tags")
                    Text("Favorites are always shown.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
            } label: {
                Text("Show these sections:")
            }
        }
        .formStyle(.columns)
        .padding(20)
        .frame(width: 640)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func section(_ title: String, id: String) -> some View {
        Toggle(
            title,
            isOn: Binding(
                get: { PreferencesStore.shared.preferences.showsSection(id) },
                set: { shown in PreferencesStore.shared.update { $0.setSection(id, shown: shown) } })
        )
        .accessibilityIdentifier("settings.sidebar.\(id)")
    }

    /// The same choice as View ▸ Hide Drop Stack.
    private var dropStack: Binding<Bool> {
        Binding(
            get: { !DropStackVisibility.shared.isHidden },
            set: { shown in if shown == DropStackVisibility.shared.isHidden { DropStackVisibility.shared.toggle() } })
    }
}
