import AppKit
import SuperExplorerCore

/// Folder Color ▸ — the right-click submenu, the commands (`folder-color.none` … `folder-color.gray`: the test handle and the palette) and
/// File ▸ Folder Color ▸. On macOS 27 a folder's colour IS its Finder colour tag, so choosing one is a tag edit
/// (`TagStore.Operation.folderColor`): one read-modify-write per folder through T1's writer, one step of the undo history
/// ("Undo Folder Color"), failures in T1's sheet.
@MainActor
enum FolderColorMenu {
    /// The line titles, in Finder's order: "No Color", then the seven colours.
    static let choices: [TagColor] = [.none] + TagColor.finderOrder

    static func commandID(_ color: TagColor) -> String { "folder-color.\(color == .none ? "none" : color.englishName.lowercased())" }

    /// Only real folders get a colour: not files, not packages, not links.
    static func appliesTo(_ selection: [FileEntry]) -> Bool {
        !selection.isEmpty && selection.allSatisfy { FolderIcons.shared.applies(to: $0) }
    }

    /// The name on the line: the user's language's standard tag name ("Red", "Rot").
    static func title(_ color: TagColor) -> String {
        color == .none ? String(localized: "No Color") : TagStore.shared.standard.names[color.rawValue]
    }

    /// At most this many folders are read to tick the lines (a ⌘A of 100,000 folders must not stall the menu).
    static let readBudget = 1_000

    /// The colour each selected folder has, read from its tags now (nil = more folders than the budget: nothing is ticked).
    static func colors(of selection: [FileEntry]) -> [TagColor]? {
        guard selection.count <= readBudget else { return nil }
        let standard = TagStore.shared.standard
        return selection.map { entry in
            guard case .tags(let raws) = TagStorage.readRaw(entry.url) else { return TagColor.none }
            return FolderColor.color(ofRaws: raws, standard: standard)
        }
    }

    /// The state of the line for `color`: ticked when every folder has it, a dash when some do.
    static func state(of color: TagColor, in colors: [TagColor]?) -> NSControl.StateValue {
        guard let colors, !colors.isEmpty else { return .off }
        let having = colors.filter { $0 == color }.count
        return having == 0 ? .off : (having == colors.count ? .on : .mixed)
    }

    /// Choose `color` for the selected folders (`.none` = No Color).
    static func choose(_ color: TagColor, for selection: [FileEntry], in ctx: CommandContext) {
        let urls = selection.map(\.url)
        let window = ctx.window.window
        Task { await TagStore.shared.apply(.folderColor(color == .none ? nil : color), to: urls, alertOn: window) }
    }

    // MARK: registration

    static func register(in app: AppRegistry) {
        let submenu = String(localized: "Folder Color")
        let whenFolders: @MainActor (CommandContext) -> Bool = { !$0.isEditingText && appliesTo($0.selection) }

        // File ▸ Folder Color ▸ (right after Tags…) and the palette / test handle: one command per choice
        for (index, color) in choices.enumerated() {
            app.commands.add(
                Command(
                    id: commandID(color), order: 62 + index, title: String(localized: "Folder Color: \(title(color))"),
                    menu: MenuPlacement(menu: .file, group: 60, order: 5 + index, submenu: submenu),
                    when: whenFolders,
                    checked: { ctx in state(of: color, in: colors(of: ctx.selection)) == .on },
                    menuTitle: { _ in title(color) },
                    run: { ctx in choose(color, for: ctx.selection, in: ctx) }))
        }

        // right-click ▸ Folder Color ▸, just before Tags ▸ (C1's `lines`)
        app.contextMenuItems.add(
            .lines(id: "folder-color.menu", order: 0, group: ContextMenuGroup.tags, when: { appliesTo($0.selection) }) { ctx in
                let colors = colors(of: ctx.selection)
                var lines = choices.map { color -> ContextMenuLine in
                    let tag = FinderTag(name: title(color), color: color)
                    return ContextMenuLine(
                        id: "folder-color.menu.\(color == .none ? "none" : color.englishName.lowercased())", title: title(color),
                        image: color == .none ? nil : TagImages.chip(for: tag), state: state(of: color, in: colors),
                        run: { choose(color, for: ctx.selection, in: ctx) })
                }
                lines.insert(.separator(id: "folder-color.menu.separator"), at: 1)
                return [ContextMenuLine(id: "folder-color.menu", title: submenu, symbol: "folder", submenu: lines)]
            })
    }

    /// For the test driver: the lines of the last right-click menu's Folder Color ▸ submenu.
    static var lastMenu: [[String: Any]] {
        ContextMenuBuilder.lastPopup?.items.first { $0.identifier?.rawValue == "folder-color.menu" }?.submenu?.items
            .filter { !$0.isSeparatorItem }
            .map { ["title": $0.title, "state": $0.state == .on ? "on" : ($0.state == .mixed ? "mixed" : "off"), "hasImage": $0.image != nil] } ?? []
    }
}
