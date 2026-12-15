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
                id: "imageviewer.previous", order: 1, title: String(localized: "Previous Item"), menu: .go(50, order: 1),
                when: { _ in false }, run: { _ in }))
        app.commands.add(
            Command(
                id: "imageviewer.next", order: 2, title: String(localized: "Next Item"), menu: .go(50, order: 2),
                when: { _ in false }, run: { _ in }))
        app.commands.add(
            Command(
                id: "imageviewer.first", order: 3, title: String(localized: "First Item"), menu: .go(50, order: 3),
                when: { _ in false }, run: { _ in }))
        app.commands.add(
            Command(
                id: "imageviewer.last", order: 4, title: String(localized: "Last Item"), menu: .go(50, order: 4),
                when: { _ in false }, run: { _ in }))
        app.commands.add(
            Command(
                id: "imageviewer.filmstrip", order: 5, title: String(localized: "Show Filmstrip"), menu: .view(31, order: 1),
                when: { _ in false }, run: { _ in }))

        // X18 · what Preview does with a picture: turn it (the chords are taken from the browser's lines while the viewer is key —
        // `ViewerMenuKeys`), print it, hand it to another app, trim a video, run the slideshow.
        func viewerLine(
            _ id: String, order: Int, _ title: String, keys: String? = nil, symbol: String? = nil, menu: MenuPlacement
        ) {
            app.commands.add(
                Command(
                    id: id, order: order, title: title, keys: keys.flatMap { KeyChord($0) }, menu: menu, symbol: symbol,
                    when: { _ in false }, run: { _ in }))
        }
        viewerLine("imageviewer.rotate-left", order: 6, String(localized: "Rotate Left"), symbol: "rotate.left", menu: .view(32, order: 1))
        viewerLine("imageviewer.rotate-right", order: 7, String(localized: "Rotate Right"), symbol: "rotate.right", menu: .view(32, order: 2))
        viewerLine("imageviewer.slideshow", order: 8, String(localized: "Start Slideshow"), keys: "cmd+shift+f", symbol: "play.rectangle", menu: .view(33, order: 1))
        viewerLine("imageviewer.trim", order: 9, String(localized: "Trim…"), symbol: "scissors", menu: .edit(60, order: 1))
        viewerLine("imageviewer.open-editor", order: 10, String(localized: "Open in Preview"), symbol: "pencil.tip.crop.circle", menu: .file(11, order: 1))
        viewerLine("imageviewer.desktop-picture", order: 11, String(localized: "Set Desktop Picture"), symbol: "photo.on.rectangle", menu: .file(21, order: 1))
        viewerLine("imageviewer.print", order: 12, String(localized: "Print…"), keys: "cmd+p", symbol: "printer", menu: .file(60, order: 1))

        ViewerRotateUndo.didWrite = { ImageViewerCoordinator.shared.controller?.fileWasTurned($0) }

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
        test("make-key") { $0.simulateKey(true) }
        test("release-key") { $0.simulateKey(false) }
        // X18 seams: the slideshow's clock is `SE_SLIDESHOW_INTERVAL_MS`; these drive what a press would
        test("slideshow-start") { $0.startSlideshow() }
        test("slideshow-end") { $0.endSlideshow() }
        test("reduce-motion-on") { $0.forcedReduceMotion = true }
        test("reduce-motion-off") { $0.forcedReduceMotion = false }
        test("inspector-toggle") { $0.toggleInspector() }
        // Trim without the trim bar: the range comes from the file `SE_TEST_TRIM` names inside the user data (`<start> <end>` seconds)
        test("trim-export") { $0.exportTrimFromSeam() }
        test("trim-cancel") { $0.cancelTrim() }
        test("hover-on") { $0.setHovering(true) }
        test("hover-off") { $0.setHovering(false) }
        test("full-screen") { $0.window?.toggleFullScreen(nil) }
        // the user drags and sizes the window
        // wide enough for every tool (the toolbar folds into its » menu when the window is narrow, as any toolbar does), and as narrow as allowed
        test("widen") { $0.window?.setFrame(NSRect(x: 80, y: 120, width: 1240, height: 720), display: true) }
        test("narrow") { viewer in
            let size = ImageViewerLayout.minContentSize
            viewer.window?.setContentSize(NSSize(width: size.width, height: size.height))
        }
        test("resize") { $0.window?.setFrame(NSRect(x: 120, y: 160, width: 760, height: 560), display: true) }
    }
}
