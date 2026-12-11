import Foundation

/// The gallery view that is on screen now — what the test driver's `features.gallery` answer describes.
enum GalleryProbe {
    /// The most recent gallery view that appeared (one per pane; today a window has one pane).
    static weak var current: GalleryViewController?
}
