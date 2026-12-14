import AppKit
import QuickLookThumbnailing

/// Whether Quick Look can draw a file at all (it makes a real thumbnail, not the generic icon): the question the viewer asks when ImageIO
/// cannot decode a picture, before it hands the picture to a `QLPreviewView`.
enum QuickLookDrawable {
    static func canDraw(_ url: URL) async -> Bool {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 128, height: 128), scale: 1, representationTypes: .thumbnail)
        return (try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)) != nil
    }
}
