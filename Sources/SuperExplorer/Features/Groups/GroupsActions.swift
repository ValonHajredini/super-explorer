import AppKit
import SuperExplorerCore

/// What the user does with groups from outside the popover: make one from the selection (File ▸ New Group with Selection, the
/// right-click menu, the strip's New Group tile), open one (the sidebar), add folders to one.
@MainActor
enum GroupsActions {
    /// Does this pane show groups? Not while another view replaces the folder (search results), and not for a view that lists no
    /// folder (a terminal).
    static func showsGroups(_ pane: PaneState) -> Bool {
        let registry = AppRegistry.shared
        if registry.paneOverrides.items.contains(where: { $0.when(pane) }) { return false }
        return registry.view(for: pane.viewMode)?.isHidden != true
    }

    /// How many groups `pane` shows above its list (the status bar's "3 groups", the icon view's header).
    static func visibleCount(in pane: PaneState) -> Int {
        showsGroups(pane) ? GroupsStore.shared.book.groups(in: pane.path.path).count : 0
    }

    // MARK: making

    /// The folders of the selection a group can take: real folders directly inside the pane's folder (a package is a file).
    static func selectedFolders(_ ctx: CommandContext) -> [FileEntry] {
        ctx.selection.filter { $0.isDirectory && $0.url.parentFolder == ctx.path.fileNormalized }
    }

    static func canMakeGroup(_ ctx: CommandContext) -> Bool {
        !ctx.isEditingText && showsGroups(ctx.pane) && !selectedFolders(ctx).isEmpty
    }

    /// Make a group in the pane's folder from the selected folders — named "New Group" and opened with its name ready to be typed
    /// over, as Finder's New Folder with Selection leaves the name for you. With nothing selected (`allowEmpty`: the strip's New
    /// Group tile) the group starts empty and the popover offers "Add Folder".
    @discardableResult
    static func newGroup(_ ctx: CommandContext, allowEmpty: Bool = false) -> FolderGroup? {
        let folders = selectedFolders(ctx)
        guard !folders.isEmpty || allowEmpty else { return nil }
        let group = GroupsStore.shared.create(parent: ctx.path, folders: folders.map(\.url))
        GroupsWindowState.state(for: ctx.window).open(group.id, in: ctx.paneID, rename: true)
        return group
    }

    // MARK: opening

    /// A sidebar row: go to the folder the group lives in, with the group open over it.
    static func open(_ group: FolderGroup, in context: WindowContext) {
        // the strip the group opens over belongs to a file pane: from a terminal (TM1) that is the one beside it
        guard let id = context.model.revealFilePane(near: context.model.activePane.id), let pane = context.model.pane(id) else { return }
        let parent = PathUtil.url(group.parent)
        if pane.path.fileNormalized != parent {
            context.model.navigate(pane.id, to: parent)
        } else if pane.isSearching {
            context.model.setSearch(pane.id, nil)  // the strip is the folder's, not the results'
        }
        GroupsWindowState.state(for: context).open(group.id, in: pane.id)
    }

    /// A folder tile of an open group: go there in the pane the group was opened from.
    static func openFolder(_ url: URL, in context: PaneContext) {
        context.model.activatePane(context.paneID)
        context.model.navigate(context.paneID, to: url)
        GroupsWindowState.state(for: context.window).close()
    }

    // MARK: adding

    /// "Add Folder…": the system's folder chooser as a sheet on the window, starting in the folder the group lives in. The popover
    /// closes while the sheet is up and comes back with the folders added. Under `SE_E2E=1` a test hands the choice over in
    /// `<SE_USER_DATA>/e2e-groups-pick.json` (`{"paths": [...]}`) — the system's panel is out of reach of the driver.
    static func chooseFolders(for group: FolderGroup, in context: PaneContext) {
        let state = GroupsWindowState.state(for: context.window)
        func finish(_ urls: [URL]) {
            if !urls.isEmpty { GroupsStore.shared.add(urls, to: group.id) }
            state.open(group.id, in: context.paneID)
        }
        let env = AppServices.shared.environment
        if env.isE2E {
            let file = env.userData.appendingPathComponent("e2e-groups-pick.json")
            if let data = try? Data(contentsOf: file), let job = try? JSONDecoder().decode([String: [String]].self, from: data) {
                try? FileManager.default.removeItem(at: file)
                finish((job["paths"] ?? []).map { PathUtil.url($0) })
                return
            }
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.directoryURL = PathUtil.url(group.parent)
        panel.prompt = String(localized: "Add to Group")
        panel.message = String(localized: "Choose folders to add to “\(group.name)”.")
        state.close()
        guard let window = context.window.window else {
            if panel.runModal() == .OK { finish(panel.urls.map(\.fileNormalized)) }
            return
        }
        panel.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated { finish(response == .OK ? panel.urls.map(\.fileNormalized) : []) }
        }
    }

    /// Folders among `urls` (dropped on "Add Folder", from the Finder or from a list here); anything else is ignored.
    static func folders(among urls: [URL]) -> [URL] {
        urls.filter { GroupBookmarks.isFolder($0.path) && !Packages.isPackageName($0.lastPathComponent) }.map(\.fileNormalized)
    }
}
