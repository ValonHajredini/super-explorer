import AppKit
import SuperExplorerCore

/// The large picture on the info card. It starts as the file's `NSWorkspace` icon; a feature that can do better (V1's Quick Look
/// thumbnails: a PDF's first page, a video frame…) sets `thumbnail` once from its `Feature.register(in:)`. The card shows the
/// icon at once and swaps the thumbnail in when it arrives; returning `nil` keeps the icon.
@MainActor
enum PreviewArtwork {
    /// `(entry, size in points)` → a thumbnail, or `nil`. Called off the card's `.task`, so it may take its time and is cancelled
    /// when the selection moves on.
    static var thumbnail: (@MainActor (FileEntry, CGFloat) async -> NSImage?)?

    /// The icon `NSWorkspace` has for this entry (a folder's own icon, a package's, a custom one), at `size` points.
    static func icon(for entry: FileEntry, size: CGFloat) -> NSImage {
        _ = FolderIconsGeneration.shared.value  // X16: the card is redrawn when a folder's Quick Look icon arrives (read inside a SwiftUI body)
        return AppServices.shared.icons.pathIcon(entry.url.path, size: size)
    }
}
