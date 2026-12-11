import AppKit
import SuperExplorerCore

/// What the test driver reports about groups (`features.groups`) and the test-only commands (`SE_E2E=1` only).
@MainActor
enum GroupsProbe {
    static func snapshot() -> [String: Any] {
        let store = GroupsStore.shared
        var out: [String: Any] = [
            "groups": store.groups.map { group -> [String: Any] in
                [
                    "id": group.id, "name": group.name, "color": group.color.rawValue, "parent": group.parent,
                    "folders": group.paths, "showInSidebar": group.showInSidebar, "bookmarks": group.folders.filter { $0.bookmark != nil }.count,
                    "away": store.isAway(group),
                ]
            },
            "saved": store.hasSavedFile, "refreshCount": store.refreshCount, "drop": GroupDropHighlight.shared.state,
        ]
        if let controller = AppServices.shared.windows.focused {
            let context = controller.context
            let pane = context.model.activePane
            let state = GroupsWindowState.state(for: context)
            out["strip"] = [
                "groups": GroupsActions.showsGroups(pane) ? store.book.groups(in: pane.path.path).map(\.id) : [],
                "count": GroupsActions.visibleCount(in: pane),
            ] as [String: Any]
            out["open"] = state.openGroupID.map { ["group": $0, "pane": state.openPaneID?.raw ?? ""] } ?? NSNull()
        }
        if let popover = popoverWindow() {
            let f = popover.frame
            out["popover"] = [
                "windowNumber": popover.windowNumber, "class": String(describing: type(of: popover)),
                "frame": ["x": f.minX, "y": f.minY, "width": f.width, "height": f.height],
            ] as [String: Any]
        }
        return out
    }

    /// The system popover that shows a group, if one is up (an `NSPopover` draws in a window of its own).
    static func popoverWindow() -> NSWindow? {
        NSApp.windows.first { $0.isVisible && String(describing: type(of: $0)).contains("Popover") }
    }

    static func registerE2ECommands(in app: AppRegistry) {
        // (the popover shows in the compositor picture of its window — `screencapture -l` of the popover alone fails — and the "Add Folder"
        // panel is the system's: a test hands its choice in `<userData>/e2e-groups-pick.json`, see `GroupsActions`)
        app.commands.add(
            Command(
                id: "groups.test.close-popover", order: 931, title: "Close the group popover",
                run: { GroupsWindowState.state(for: $0.window).close() }))
        // what the app does when it comes forward (an e2e app is never brought forward): look every folder up again
        app.commands.add(
            Command(
                id: "groups.test.app-came-forward", order: 932, title: "Look the groups' folders up again",
                run: { _ in Task { await GroupsStore.shared.refresh() } }))
    }
}
