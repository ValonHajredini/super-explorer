import AppKit
import SuperExplorerCore
import SwiftUI

/// Settings ▸ General: where new windows and tabs open, the view they start in, hidden files. Every change applies at once.
/// The choices are pop-up menus, as Finder's "New Finder windows show" is: the places, the chosen folder with its icon, "Other…".
struct GeneralSettingsView: View {
    /// The explanations wrap at this width (a column form does not wrap them by itself).
    private static let noteWidth: CGFloat = 390
    /// The value of the "Other…" line, which asks for a folder and is never the choice.
    private static let other = "other"

    private let store = PreferencesStore.shared

    var body: some View {
        let preferences = store.preferences
        Form {
            LabeledContent {
                SettingsPopUp(
                    lines: places, selection: preferences.effectiveNewWindows.rawValue, identifier: "settings.new-windows",
                    label: String(localized: "New windows open"), pick: choose(place:)
                )
                .fixedSize()
                .help(preferences.chosenFolder?.path ?? "")
            } label: {
                Text("New windows open:")
            }

            if preferences.effectiveNewWindows == .folder && store.folderMissing {
                note("That folder is gone. New windows open in the current folder until you choose another.")
                    .accessibilityIdentifier("settings.folder-gone")
            }

            LabeledContent {
                SettingsPopUp(
                    lines: tabPlaces, selection: preferences.newTabs.rawValue, identifier: "settings.new-tabs",
                    label: String(localized: "New tabs open"),
                    pick: { place in if let choice = AppPreferences.NewTabs(rawValue: place) { store.update { $0.newTabs = choice } } }
                )
                .fixedSize()
            } label: {
                Text("New tabs open:")
            }

            LabeledContent {
                SettingsPopUp(
                    lines: viewLines, selection: preferences.defaultView ?? "", identifier: "settings.default-view",
                    label: String(localized: "Default view"), pick: { id in store.update { $0.defaultView = id.isEmpty ? nil : id } }
                )
                .fixedSize()
            } label: {
                Text("Default view:")
            }
            .padding(.top, 12)

            note("Used by new windows and tabs. A folder you chose a view for keeps it.")

            Toggle(isOn: showHidden) { Text("Show hidden files") }
                .padding(.top, 12)
                .accessibilityIdentifier("settings.show-hidden")

            Toggle(isOn: opensPicturesInViewer) { Text("Open pictures and videos in Super Explorer’s viewer") }
                .padding(.top, 12)
                .accessibilityIdentifier("settings.image-viewer")

            note("A picture or video you open shows in a window of its own that steps through the folder’s pictures and videos with the arrow keys. Off, they open in your default app.")

            FileViewerSettingsRows()

            FinderTakeoverSettings()  // X8: open folders from the Desktop and Finder here; open at login
        }
        .formStyle(.columns)
        .padding(20)
        .frame(width: 640)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var places: [SettingsPopUp.Line] {
        let home = AppServices.shared.environment.home.path
        var lines = [
            SettingsPopUp.Line(title: String(localized: "Current folder"), value: AppPreferences.NewWindows.current.rawValue),
            SettingsPopUp.Line(title: String(localized: "Home folder"), value: AppPreferences.NewWindows.home.rawValue, iconPath: home),
        ]
        if let folder = store.preferences.folder {
            let title = PathUtil.folderTitle(PathUtil.url(folder), rootName: String(localized: "Macintosh HD"))
            lines.append(.init(title: title, value: AppPreferences.NewWindows.folder.rawValue, iconPath: folder))
        }
        lines += [.separator, .init(title: String(localized: "Other…"), value: Self.other)]
        return lines
    }

    private var tabPlaces: [SettingsPopUp.Line] {
        let home = AppServices.shared.environment.home
        return [
            .init(
                title: String(localized: "Desktop"), value: AppPreferences.NewTabs.desktop.rawValue,
                iconPath: home.appendingPathComponent("Desktop", isDirectory: true).path),
            .init(title: String(localized: "Current folder"), value: AppPreferences.NewTabs.current.rawValue),
            .init(title: String(localized: "Home folder"), value: AppPreferences.NewTabs.home.rawValue, iconPath: home.path),
            .separator,
            .init(title: String(localized: "Same as new windows"), value: AppPreferences.NewTabs.windows.rawValue),
        ]
    }

    private var viewLines: [SettingsPopUp.Line] {
        [.init(title: String(localized: "Same as current"), value: ""), .separator]
            + PreferencesStore.views.map { .init(title: $0.label, value: $0.id) }
    }

    private func choose(place: String) {
        if place == Self.other {
            store.chooseFolder(in: SettingsWindowController.shared.window)
        } else if let choice = AppPreferences.NewWindows(rawValue: place) {
            store.update { $0.newWindows = choice }
            Task { await store.verifyFolder() }
        }
    }

    /// A small grey line under the control above it.
    private func note(_ text: LocalizedStringKey) -> some View {
        LabeledContent {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: Self.noteWidth, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        } label: {
            EmptyView()
        }
    }

    private var opensPicturesInViewer: Binding<Bool> {
        Binding(get: { store.preferences.opensPicturesInViewer }, set: { on in store.update { $0.opensPicturesInViewer = on } })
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
