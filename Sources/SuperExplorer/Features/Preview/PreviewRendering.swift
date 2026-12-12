import AppKit
import SuperExplorerCore

/// What a preview renderer's view controller may adopt (everything is optional; a plain `NSViewController` is a renderer too).
@MainActor
protocol PreviewRendering: AnyObject {
    /// The same file changed on disk (new size / date): refresh in place and keep the view state (zoom, scroll). Return `false`
    /// to have the pane make a fresh controller from the contribution instead.
    func update(entry: FileEntry) -> Bool
    /// What the renderer adds to the test driver's `state` (`features.preview.renderer`): JSON-compatible values only.
    var testState: [String: Any] { get }
}

extension PreviewRendering {
    func update(entry: FileEntry) -> Bool { false }
    var testState: [String: Any] { [:] }
}

/// A renderer that zooms (an image, later a PDF or text): View ▸ Zoom In / Zoom Out / Zoom to Fit / Actual Size
/// (⌘+ ⌘− ⌘9 ⌘0) act on it while the preview pane shows it.
@MainActor
protocol PreviewZoomable: AnyObject {
    var canZoomIn: Bool { get }
    var canZoomOut: Bool { get }
    var canZoomToFit: Bool { get }
    var canActualSize: Bool { get }
    func zoomIn()
    func zoomOut()
    func zoomToFit()
    func actualSize()
}
