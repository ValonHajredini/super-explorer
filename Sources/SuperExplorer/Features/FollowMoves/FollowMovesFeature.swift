import AppKit
import SuperExplorerCore

/// Panes, tabs and their history follow a folder that was renamed, moved (by Cut and Paste, ⌥⌘V, a drag, an undo…) or trashed.
/// Listens to the `FileJournal` and feeds the `FollowMoves` seam; registers the panes of every window as its first follower.
final class FollowMovesFeature: Feature {
    override class func register(in app: AppRegistry) {
        // the view remembered per folder (V1): a renamed folder keeps its icons / list / columns. The memories before the panes, so a
        // pane that arrives at its folder's new name finds them already there.
        FollowMoves.shared.register("folder-views", onMoves: { FolderViewStore.shared.followMoves($0) })
        // the sort and columns remembered per folder (L1): a renamed folder keeps its order
        FollowMoves.shared.register("list-view", onMoves: { ListSettingsStore.shared.followMoves($0) })
        // folder groups (G1): the folders a group holds, and the folder it lives in; a trashed folder leaves its group
        FollowMoves.shared.register("groups", onMoves: { moves in GroupsStore.shared.followMoves(moves.map { ($0.from.path, $0.to.path) }) })
        FollowMoves.shared.register("groups", onTrashed: { GroupsStore.shared.forget(trashed: $0) })
        // the launcher bar's sets (LB1): a renamed folder keeps its apps
        FollowMoves.shared.register("launcher", onMoves: { LauncherStore.shared.followMoves($0) })
        // every window's panes: what they show, their history, their selection
        FollowMoves.shared.register(
            "panes",
            onMoves: { moves in
                for controller in AppServices.shared.windows.controllers { controller.context.model.followMoves(moves) }
            })
        FollowMoves.shared.register(
            "panes",
            onTrashed: { trashed in
                for controller in AppServices.shared.windows.controllers { controller.context.model.followTrashed(trashed) }
            })

        FileJournal.observe { FollowMoves.shared.follow($0) }

        app.testState.add(
            TestStateContribution(id: "followMoves") { ["followers": FollowMoves.shared.registeredIDs] as [String: Any] })
    }
}
