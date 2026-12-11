import AppKit
import SuperExplorerCore
import SwiftUI
import UniformTypeIdentifiers

/// An open group (the GroupOpen artboard), in a system popover on its tile: the colour dot and name (click the name or the pencil to
/// rename it right there), "3 folders · in valon", the folders as tiles with their item counts, an "Add Folder" tile, the colour
/// row (the system tag colours, in Finder's order), "Show in sidebar" and "Ungroup". Clicking a folder goes there. A folder tile's ✕ takes the folder out
/// of the group — the folder itself stays exactly where it is.
struct GroupPopoverView: View {
    let groupID: String
    let context: PaneContext

    @State private var editing = false
    @State private var draft = ""
    @FocusState private var nameFocused: Bool

    private var state: GroupsWindowState { GroupsWindowState.state(for: context.window) }

    var body: some View {
        if let group = GroupsStore.shared.group(groupID) {
            content(group)
        } else {
            Text(String(localized: "This group is gone."))
                .foregroundStyle(.secondary)
                .padding(24)
        }
    }

    private func content(_ group: FolderGroup) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            header(group)
            folderGrid(group)
            Divider()
            colourRow(group)
            // a checkbox is labelled in sentence case (the menus' "Add to Sidebar" / "Hide from Sidebar" are title case)
            Toggle(String(localized: "Show in sidebar"), isOn: Binding(
                get: { group.showInSidebar }, set: { GroupsStore.shared.setShowInSidebar(group.id, $0) }))
                .toggleStyle(.checkbox)
                .accessibilityIdentifier("groups.show-in-sidebar")
            Divider()
            footer(group)
        }
        .padding(16)
        .frame(width: 376)
        .onAppear {
            if state.consumeRenameRequest() { beginRename(group) }
        }
        .onExitCommand { if editing { editing = false } else { state.close() } }
        // a name that is still being typed when the popover goes away (a click outside) is kept, as Finder keeps a name you click away from
        .onDisappear { if editing, let group = GroupsStore.shared.group(groupID) { commitName(group) } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(String(localized: "Group \(group.name)")))
        .accessibilityIdentifier("groups.popover")
    }

    // MARK: header

    private func header(_ group: FolderGroup) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Circle()
                .fill(group.color.color)
                .frame(width: 14, height: 14)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                if editing {
                    TextField(String(localized: "Group name"), text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .font(.headline)
                        .focused($nameFocused)
                        .onSubmit { commitName(group) }
                        .accessibilityLabel(Text(String(localized: "Group name")))
                        .accessibilityIdentifier("groups.name-field")
                } else {
                    Button { beginRename(group) } label: {
                        Text(group.name)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "Rename the group"))
                    .accessibilityLabel(Text(String(localized: "Group name, \(group.name)")))
                    .accessibilityHint(Text(String(localized: "Renames the group")))
                    .accessibilityIdentifier("groups.name")
                }
                Text(subtitle(group))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("groups.subtitle")
            }
            Spacer(minLength: 0)
            Button { editing ? commitName(group) : beginRename(group) } label: {
                Image(systemName: editing ? "checkmark" : "pencil")
            }
            .buttonStyle(.borderless)
            .help(editing ? String(localized: "Done") : String(localized: "Rename the group"))
            .accessibilityLabel(Text(editing ? String(localized: "Done") : String(localized: "Rename")))
            .accessibilityIdentifier("groups.rename-button")
        }
    }

    private func subtitle(_ group: FolderGroup) -> String {
        let parent = PathUtil.folderTitle(PathUtil.url(group.parent), rootName: String(localized: "Macintosh HD"))
        return String(localized: "\(GroupText.folderCount(group.folders.count)) · in \(parent)")
    }

    private func beginRename(_ group: FolderGroup) {
        draft = group.name
        editing = true
        // the field exists on the next turn; focusing it selects its text, so typing replaces the name
        DispatchQueue.main.async { nameFocused = true }
    }

    private func commitName(_ group: FolderGroup) {
        guard editing else { return }
        editing = false
        GroupsStore.shared.rename(group.id, to: draft)
    }

    // MARK: folders

    private func folderGrid(_ group: FolderGroup) -> some View {
        // three rows at most, then it scrolls: a group of thirty folders is not a popover the height of the screen
        ScrollView(.vertical) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 120), spacing: 8, alignment: .top)], alignment: .leading, spacing: 8) {
                ForEach(group.folders, id: \.path) { folder in
                    GroupFolderTile(group: group, folder: folder, context: context)
                }
                AddFolderTile(group: group, context: context)
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 290)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: colour

    private func colourRow(_ group: FolderGroup) -> some View {
        HStack(spacing: 8) {
            Text(String(localized: "Colour"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            // Finder's order (its Tags menu): red, orange, yellow, green, blue, purple, gray — `pickOrder` is only what new groups take
            ForEach(GroupColor.allCases, id: \.self) { colour in
                Button { GroupsStore.shared.recolor(group.id, to: colour) } label: {
                    ZStack {
                        Circle().fill(colour.color)
                        if group.color == colour {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 18, height: 18)
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .help(colour.title)
                .accessibilityLabel(Text(colour.title))
                .accessibilityValue(Text(group.color == colour ? String(localized: "selected") : ""))
                .accessibilityIdentifier("groups.color:\(colour.rawValue)")
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(String(localized: "Colour")))
    }

    // MARK: footer

    private func footer(_ group: FolderGroup) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .center, spacing: 12) {
                Text(String(localized: "A group only shows folders together. Nothing moves on disk."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(String(localized: "Ungroup"), role: .destructive) {
                    GroupsStore.shared.ungroup(group.id)
                }
                .help(String(localized: "Put the folders back in the list; the group goes away"))
                .accessibilityIdentifier("groups.ungroup")
            }
            // D2: the drag gesture is not discoverable otherwise (Finder has none) — one line under the row, the full width, so the
            // popover grows by a line only (G1 keeps a group of many folders under 560 points)
            Text(String(localized: "Hold ⌥⌘ while dropping a folder on another to make a group."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("groups.gesture-hint")
        }
    }
}

// MARK: - a folder of the group

private struct GroupFolderTile: View {
    let group: FolderGroup
    let folder: GroupFolder
    let context: PaneContext
    @State private var hovering = false
    @State private var items: Int?

    private var url: URL { PathUtil.url(folder.path) }
    private var name: String { url.lastPathComponent }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            // the tile opens the folder; the ✕ above it (its own button) takes the folder out of the group
            VStack(spacing: 3) {
                Image(nsImage: AppServices.shared.icons.pathIcon(folder.path, size: 40))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 40, height: 40)
                Text(name)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(items.map { GroupText.itemCount($0) } ?? " ")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(hovering ? 0.08 : 0.04)))
            .contentShape(Rectangle())
            .help(folder.path)
            .onTapGesture { GroupsActions.openFolder(url, in: context) }
            .contextMenu {
                Button(String(localized: "Open")) { GroupsActions.openFolder(url, in: context) }
                Button(String(localized: "Remove from Group")) { GroupsStore.shared.remove(url, from: group.id) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(Text(String(localized: "\(name), folder")))
            .accessibilityValue(Text(items.map { GroupText.itemCount($0) } ?? ""))
            .accessibilityHint(Text(String(localized: "Opens the folder")))
            .accessibilityAction { GroupsActions.openFolder(url, in: context) }
            .accessibilityIdentifier("groups.folder:\(folder.path)")

            // always there for the keyboard and VoiceOver; only drawn while the pointer is over the tile
            Button {
                GroupsStore.shared.remove(url, from: group.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 15))
            }
            .buttonStyle(.plain)
            .padding(3)
            .opacity(hovering ? 1 : 0.01)  // (at 0 the system leaves it out of the accessibility tree and the keyboard)
            .help(String(localized: "Remove \u{201C}\(name)\u{201D} from the group"))
            .accessibilityLabel(Text(String(localized: "Remove \(name) from the group")))
            .accessibilityIdentifier("groups.remove:\(folder.path)")
        }
        .onHover { hovering = $0 }
        .task(id: folder.path) { items = await FolderItemCounter.countAsync(in: url) }
    }
}

private struct AddFolderTile: View {
    let group: FolderGroup
    let context: PaneContext
    @State private var hovering = false

    var body: some View {
        Button {
            GroupsActions.chooseFolders(for: group, in: context)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 40, height: 40)
                Text(String(localized: "Add Folder"))
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                // the artboard's second line (D2: a folder dropped here joins the group)
                Text(String(localized: "or drop one here")).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .foregroundStyle(hovering ? .secondary : .tertiary))
            .background {
                // a folder this group does not hold is over the tile (D2): the accent frame and a light fill
                if GroupDropHighlight.shared.addTile == group.id {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .selectedContentBackgroundColor).opacity(0.35))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .onDrop(of: [UTType.fileURL], delegate: GroupAddFolderDrop(groupID: group.id))
        .help(String(localized: "Choose folders to add to the group, or drop one here"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(String(localized: "Add Folder")))
        .accessibilityHint(Text(String(localized: "Chooses folders to add to the group")))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("groups.add-folder")
    }
}
