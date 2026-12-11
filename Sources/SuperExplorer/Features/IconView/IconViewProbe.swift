import Foundation

/// The icon view that is on screen now — what the test driver's `features.icon-view` answer describes.
enum IconViewProbe {
    /// The most recent icon view that appeared (one per pane; today a window has one pane).
    static weak var current: IconViewController?
}
