import AppKit
import SuperExplorerCore

/// Panes, tabs and their history follow a folder that was renamed, moved (by Cut and Paste, ⌥⌘V, a drag, an undo…) or trashed.
/// Listens to the `FileJournal` and feeds the `FollowMoves` seam; registers the panes of every window as its first follower.
final class FollowMovesFeature: Feature {
    override class func register(in app: AppRegistry) {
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
