import AppKit
import SuperExplorerCore
import VisionKit

/// **Live Text and Visual Look Up (X18)** — select, copy and look up the text on a picture, follow its links and phone numbers, and look up
/// what is in it, as Preview does (VisionKit's `ImageAnalyzer` and `ImageAnalysisOverlayView`).
///
/// - The analysis runs off the main thread, for the picture on show only, and a step cancels the one in flight.
/// - The overlay is a subview of the picture itself, so it zooms and pans with it; it takes a mouse press only on text and the Look Up
///   badge, so panning and double-click-to-zoom elsewhere on the picture are the canvas's.
/// - Under e2e only the text is read (`.text`): Visual Look Up asks Apple's service what a picture shows, which a test never does. A
///   Mac where VisionKit says it is not supported shows the picture and nothing else (`liveText.supported` is false in the test state).
@MainActor
final class ViewerLiveText {
    private let overlay = ImageAnalysisOverlayView()
    private var analyzer: ImageAnalyzer?
    private var task: Task<Void, Never>?
    private(set) var path = ""
    private(set) var isAnalyzing = false
    private(set) var transcript = ""
    private(set) var analyses = 0
    private(set) var cancelled = 0

    static var isSupported: Bool { ImageAnalyzer.isSupported }

    /// Put the overlay over `canvas` (once).
    func attach(to canvas: NSImageView) {
        guard overlay.superview == nil, Self.isSupported else { return }
        overlay.frame = canvas.bounds
        overlay.autoresizingMask = [.width, .height]
        overlay.trackingImageView = canvas
        overlay.preferredInteractionTypes = AppServices.shared.environment.isE2E ? [.textSelection] : .automatic
        canvas.addSubview(overlay)
    }

    /// The item on show changed or went: nothing is analysed for it any more, and no marks of the last one stay.
    func reset() {
        if isAnalyzing { cancelled += 1 }
        task?.cancel()
        task = nil
        isAnalyzing = false
        transcript = ""
        path = ""
        overlay.analysis = nil
    }

    /// Analyse `image` (what is drawn, turns included) of the file at `url`.
    func analyze(_ image: NSImage, orientation: CGImagePropertyOrientation, url: URL) {
        guard Self.isSupported else { return }
        if isAnalyzing { cancelled += 1 }
        task?.cancel()
        path = url.path
        transcript = ""
        isAnalyzing = true
        overlay.analysis = nil
        let e2e = AppServices.shared.environment.isE2E
        let analyzer = self.analyzer ?? ImageAnalyzer()
        self.analyzer = analyzer
        task = Task { [weak self] in
            // the work happens in VisionKit's own queues, never on the main thread
            let configuration = ImageAnalyzer.Configuration(e2e ? [.text] : [.text, .machineReadableCode, .visualLookUp])
            let analysis = try? await analyzer.analyze(image, orientation: orientation, configuration: configuration)
            guard !Task.isCancelled, let self, path == url.path else { return }
            isAnalyzing = false
            analyses += 1
            transcript = analysis?.transcript ?? ""
            overlay.analysis = analysis
        }
    }

    var testState: [String: Any] {
        [
            "supported": Self.isSupported, "analyzing": isAnalyzing, "path": path, "textFound": !transcript.isEmpty,
            "text": transcript, "analyses": analyses, "cancelled": cancelled, "attached": overlay.superview != nil,
        ]
    }
}

extension ImageViewerWindowController {
    /// The picture on show is read for text (and what it shows): only a drawn picture of the one on show; a step cancels it.
    func analyzeShownPicture() {
        guard showsDrawnPicture, !slideshow.running, let url = currentURL, let input = canvas.analysisInput else {  // (a slideshow is not read)
            liveText.reset()
            return
        }
        liveText.analyze(input.image, orientation: input.orientation, url: url)
    }

    var liveTextTestState: [String: Any] { liveText.testState }
}
