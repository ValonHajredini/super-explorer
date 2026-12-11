import AppKit
import SuperExplorerCore

/// Images in the preview pane: fitted to the pane, zoomable and rotatable, with the picture's size in a toolbar under it. The first renderer on `previewRenderers`
/// (score 20) — the pattern the later renderers (text, PDF, media, HTML, sheets) follow: `match` scores an entry, `make`
/// builds a view controller (adopt `PreviewRendering` / `PreviewZoomable` for what the pane can ask of it).
final class PreviewImageFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.previewRenderers.add(
            PreviewRendererContribution(
                id: "preview.image", order: 20,
                match: { entry in
                    !entry.isDirectoryOnDisk && PreviewKinds.isImage(contentType: entry.contentTypeIdentifier, ext: entry.ext) ? 20 : 0
                },
                make: { entry in ImagePreviewViewController(entry: entry) }))
        // what the decoder did, and how many image renderers are alive (the pane must let go of the ones the selection passed)
        app.testState.add(
            TestStateContribution(id: "preview-image") {
                let stats = ImageDecoding.stats
                return [
                    "requests": stats.requests, "decoded": stats.decoded, "cancelled": stats.cancelled, "inFlight": stats.inFlight,
                    "peakInFlight": stats.peakInFlight, "liveRenderers": ImagePreviewViewController.live,
                ] as [String: Any]
            })
    }
}
