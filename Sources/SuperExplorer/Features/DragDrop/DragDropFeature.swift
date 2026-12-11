import AppKit
import SuperExplorerCore

/// Drag and drop like Finder (D1). The shared logic is `FileDrop`; the list (`TableDragDrop`) and the icon grid (`GridDragDrop`) are
/// the drag sources and drop targets; this feature installs the sidebar's drop handler and reports what happened to the test driver.
///
/// - The sidebar's rows take drops through SB1's `SidebarDropSeam`: a drop on a row moves / copies into that row's folder.
/// - e2e only: the command `dragdrop.e2e-drop` performs a drop on a pane (see `DragDropE2E`).
final class DragDropFeature: Feature {
    override class func register(in app: AppRegistry) {
        // before the first window: the sidebar builds its rows with or without drop destinations depending on this
        SidebarDropSeam.shared.delegate = { folder, window in SidebarRowDrop(folder: folder, window: window) }
        SidebarDropSeam.shared.handler = { drop in  // (the fallback: SwiftUI's own drop destination, used only without a delegate)
            FileDrop.shared.record("sidebar", urls: drop.urls, folder: drop.folder)
            let decision = FileDrop.shared.decide(urls: drop.urls, into: drop.folder)
            return FileDrop.shared.perform(decision, into: drop.folder, in: drop.window)
        }

        if AppServices.shared.environment.isE2E {
            app.commands.add(Command(id: "dragdrop.e2e-drop", order: 910, title: "E2E Drop Files") { ctx in DragDropE2E.run(in: ctx.window) })
            app.commands.add(Command(id: "dragdrop.e2e-pathcontrol", order: 911, title: "E2E Host Path Control") { ctx in DragDropE2E.hostPathControl(in: ctx.window) })
        }

        app.testState.add(
            TestStateContribution(id: "dragdrop") {
                let drop = FileDrop.shared
                var surface: [String: Any] = [:]
                if let context = AppServices.shared.windows.focused?.context, let active = DropSurfaces.shared.surface(for: context.model.activePane.id) {
                    surface = active.dropState
                }
                return [
                    "ownDrag": drop.ownDrag?.map(\.path) ?? [], "dragChangeCount": drop.dragPasteboard.changeCount,
                    "log": drop.log,
                    "e2e": DragDropE2E.lastOutcome, "sidebarSpring": SidebarSpring.shared.state,
                    "surface": surface, "pathControl": DragDropE2E.pathControlState,
                ] as [String: Any]
            })
    }
}
