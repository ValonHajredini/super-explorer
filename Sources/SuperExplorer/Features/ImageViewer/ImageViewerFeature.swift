import AppKit
import SuperExplorerCore

/// X17 · Double-click a picture: a viewer window that steps through the folder. The window is `ImageViewerWindowController`; "Open" reaches
/// it through `LinkOpening.apply`, the setting is Settings ▸ General ▸ "Open pictures in Super Explorer's viewer".
final class ImageViewerFeature: Feature {
    override class func register(in app: AppRegistry) {
        // The menu lines of the viewer. They are dimmed while a browser window is the one the menus mean; while the viewer is key it
        // answers them itself (`CommandHandlingWindow`). View ▸ Zoom In / Zoom Out / Zoom to Fit / Actual Size are P1's, the same lines.
        app.commands.add(
            Command(
                id: "imageviewer.previous", order: 1, title: String(localized: "Previous Picture"), menu: .go(50, order: 1),
                when: { _ in false }, run: { _ in }))
        app.commands.add(
            Command(
                id: "imageviewer.next", order: 2, title: String(localized: "Next Picture"), menu: .go(50, order: 2),
                when: { _ in false }, run: { _ in }))
        app.commands.add(
            Command(
                id: "imageviewer.first", order: 3, title: String(localized: "First Picture"), menu: .go(50, order: 3),
                when: { _ in false }, run: { _ in }))
        app.commands.add(
            Command(
                id: "imageviewer.last", order: 4, title: String(localized: "Last Picture"), menu: .go(50, order: 4),
                when: { _ in false }, run: { _ in }))
        app.commands.add(
            Command(
                id: "imageviewer.filmstrip", order: 5, title: String(localized: "Show Filmstrip"), menu: .view(31, order: 1),
                when: { _ in false }, run: { _ in }))

        app.testState.add(
            TestStateContribution(id: "imageviewer") {
                let coordinator = ImageViewerCoordinator.shared
                var state: [String: Any] = ["open": false, "requests": coordinator.requests, "liveControllers": ImageViewerWindowController.liveCount]
                if let viewer = coordinator.controller { state.merge(viewer.testState) { _, new in new } }
                state["opensInViewer"] = PreferencesStore.shared.preferences.opensPicturesInViewer
                return state
            })

        // the app's own renames keep the picture on show (a rename in the browser must not move the viewer on)
        FollowMoves.shared.register("image-viewer") { moves in ImageViewerCoordinator.shared.controller?.followMoves(moves) }

        guard AppServices.shared.environment.isE2E else { return }
        // the viewer is a window the driver can look at (`screenshot {target: "imageviewer"}`) and drive by its window number
        E2EAuxiliaryWindows.register("imageviewer") { ImageViewerCoordinator.shared.controller?.window }
        // An e2e app is never active and so has no key window; these say "the viewer is the key window" (the menus and shortcuts then mean
        // IT, not a browser behind it) and "the pointer is over the picture" (the ‹ › glass buttons), as the real thing would.
        func test(_ id: String, _ run: @escaping @MainActor (ImageViewerWindowController) -> Void) {
            app.commands.add(
                Command(
                    id: "imageviewer.test.\(id)", order: 960, title: "Image viewer test: \(id)", menu: nil,
                    runWithoutWindow: { if let viewer = ImageViewerCoordinator.shared.controller { run(viewer) } },
                    run: { _ in if let viewer = ImageViewerCoordinator.shared.controller { run(viewer) } }))
        }
        test("make-key") { KeyWindowCommands.simulated = $0 }
        test("release-key") { _ in KeyWindowCommands.simulated = nil }
        test("hover-on") { $0.setHovering(true) }
        test("hover-off") { $0.setHovering(false) }
        test("full-screen") { $0.window?.toggleFullScreen(nil) }
        // the user drags and sizes the window
        test("resize") { $0.window?.setFrame(NSRect(x: 120, y: 160, width: 760, height: 560), display: true) }
    }
}
