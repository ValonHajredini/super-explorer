import AppKit
import SuperExplorerCore

/// View ▸ as Gallery (⌘4), the toolbar's view switch and the gallery view: Finder's — a big preview of the selected item over a strip
/// of thumbnails (`GalleryViewController`). It is only a `views` contribution and a command: the view switch lists every registered
/// view, the per-folder view memory (`FolderViewMemoryFeature`) remembers it like the others.
final class GalleryViewFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.addView(
            ViewContribution(
                id: "gallery", order: 40, label: String(localized: "Gallery"), symbol: "square.grid.3x1.below.line.grid.1x2",
                factory: { GalleryViewController(context: $0) },
                // Finder keeps its Preview pane (name, kind, dates, tags, actions) beside the gallery: the gallery's caption is two lines,
                // never an info card, so P1's preview pane stays wherever the user wants it (only the column view previews by itself)
                hidesPreviewPane: false))

        app.commands.add(
            Command(
                id: "view.as-gallery", order: 14, title: String(localized: "as Gallery"), keys: KeyChord("cmd+4"), menu: .view(10, order: 4),
                symbol: "square.grid.3x1.below.line.grid.1x2",
                checked: { $0.pane.viewMode == "gallery" },
                run: { $0.model.setViewMode($0.paneID, "gallery") }))

        app.testState.add(
            TestStateContribution(id: "gallery") {
                GalleryProbe.current?.snapshot() ?? [:]
            })

        // scripted strip scrolling to measure how evenly the frames come (never offered to a user)
        if AppServices.shared.environment.isE2E {
            app.commands.add(
                Command(
                    id: "gallery.bench-scroll", order: 900, title: "Benchmark Gallery Scrolling",
                    when: { $0.pane.viewMode == "gallery" },
                    run: { _ in
                        // points per second; `SE_GALLERY_BENCH_SPEED` overrides the default (a firm trackpad flick)
                        let speed = ProcessInfo.processInfo.environment["SE_GALLERY_BENCH_SPEED"].flatMap(Double.init) ?? 4000
                        GalleryProbe.current?.startScrollBench(speed: CGFloat(speed))
                    }))
            for (id, title, toEnd) in [("gallery.scroll-to-end", "Scroll Gallery Strip to the End", true), ("gallery.scroll-to-start", "Scroll Gallery Strip to the Start", false)] {
                app.commands.add(
                    Command(
                        id: id, order: 901, title: title, when: { $0.pane.viewMode == "gallery" },
                        run: { _ in GalleryProbe.current?.scroll(toEnd: toEnd) }))
            }
        }
    }
}
