import Foundation
import PDFKit
import Synchronization
import SuperExplorerCore

/// What the PDF preview's loader has done (the driver reads it: `features.preview-pdf`).
nonisolated struct PDFLoadStats: Sendable {
    var requests = 0
    var opened = 0
    var failed = 0
    var cancelled = 0
    var inFlight = 0
    var peakInFlight = 0
}

/// Opening a PDF, off the main thread. PDFKit reads a file lazily (the pages when they are asked for), so opening a 2,000-page book costs
/// the cross-reference table, not the book — but even that is disk and parsing work the main thread never does.
nonisolated enum PDFLoading {
    /// At most this many PDFs are opened at once, the newest request first (`LIFOGate`): holding ↓ through a folder of PDFs leaves the
    /// ones stepped past in the queue — their renderer is released, its task cancelled, and a cancelled request leaves the queue without
    /// reading a byte. One that is already being read is finished but not shown.
    static let maxConcurrent = 2
    private static let gate = LIFOGate(limit: maxConcurrent)
    private static let statistics = Mutex(PDFLoadStats())
    static var stats: PDFLoadStats { statistics.withLock { $0 } }

    enum Opened: @unchecked Sendable {
        case document(PDFDocument)
        /// Not a readable PDF (damaged, empty, not a regular file).
        case failed
    }

    /// The document at `url` for the preview pane: bounded and cancellable. `nil` = the calling task was cancelled (the selection moved on).
    @concurrent
    static func openForPreview(_ url: URL) async -> Opened? {
        statistics.withLock { $0.requests += 1 }
        do { try await gate.acquire() } catch {
            statistics.withLock { $0.cancelled += 1 }
            return nil
        }
        statistics.withLock {
            $0.inFlight += 1
            $0.peakInFlight = max($0.peakInFlight, $0.inFlight)
        }
        let result: Opened? = Task.isCancelled ? nil : open(url)
        await gate.release()
        let cancelled = result == nil || Task.isCancelled
        statistics.withLock {
            $0.inFlight -= 1
            if cancelled {
                $0.cancelled += 1
            } else if case .document = result {
                $0.opened += 1
            } else {
                $0.failed += 1
            }
        }
        return cancelled ? nil : result
    }

    /// Up to `PDFPreview.inMemoryLimit` the bytes are read once and the document is made from them, so rewriting the file in place cannot
    /// pull pages out from under a mapped file; a bigger file is read by PDFKit on demand and never whole.
    private static func open(_ url: URL) -> Opened {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
            let size = values.fileSize, size > 0
        else { return .failed }
        let document: PDFDocument?
        if Int64(size) <= PDFPreview.inMemoryLimit {
            guard let data = try? Data(contentsOf: url) else { return .failed }
            document = PDFDocument(data: data)
        } else {
            document = PDFDocument(url: url)
        }
        return document.map(Opened.document) ?? .failed
    }
}
