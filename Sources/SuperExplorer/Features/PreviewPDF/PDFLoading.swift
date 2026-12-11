import Foundation
import PDFKit
import SuperExplorerCore

/// Opening a PDF, off the main thread. PDFKit reads a file lazily (the pages when they are asked for), so opening a 2,000-page book costs
/// the cross-reference table, not the book — but even that is disk and parsing work the main thread never does.
nonisolated enum PDFLoading {
    /// The document at `url`, or `nil` for a file that is not a readable PDF (damaged, empty, not a regular file).
    /// Up to `PDFPreview.inMemoryLimit` the bytes are read once and the document is made from them, so rewriting the file in place cannot
    /// pull pages out from under a mapped file; a bigger file is read by PDFKit on demand and never whole.
    @concurrent
    static func open(_ url: URL) async -> sending PDFDocument? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
            let size = values.fileSize, size > 0
        else { return nil }
        if Int64(size) <= PDFPreview.inMemoryLimit {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return PDFDocument(data: data)
        }
        return PDFDocument(url: url)
    }
}
