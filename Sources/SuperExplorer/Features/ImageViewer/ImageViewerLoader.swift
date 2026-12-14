import AppKit
import SuperExplorerCore

/// Decodes pictures for the viewer so that stepping feels instant: the picture on show is decoded in its passes (`ImageDecodePlan`, with
/// the viewer's bigger first pass), and its neighbours' FIRST pass is decoded ahead. Every decode goes through the shared
/// `ImageDecoding.decodeForPreview` (two at a time, the newest request first, a cancelled one leaves the queue), so a picture stepped
/// past costs nothing and the one just asked for never waits behind the ones decoded ahead.
final class ImageViewerLoader {
    /// A picture's header and its first pass.
    struct Prepared {
        /// The picture's size as shown, from the file's header.
        let header: CGSize?
        /// The long sides to decode at, in order (`ImageDecodePlan.sides`; empty = Quick Look draws it).
        let sides: [Int]
        let first: ImageDecoding.Decoded
    }

    private var ready: [URL: Prepared] = [:]
    private var running: [URL: Task<Prepared?, Never>] = [:]
    /// What was asked to decode ahead, in order (the test state).
    private(set) var aheadRequests: [String] = []

    var readyPaths: [String] { ready.keys.map(\.path).sorted() }
    var runningCount: Int { running.count }

    func prepared(_ url: URL) -> Prepared? { ready[url] }

    /// The first pass of `url`: from memory, or the decode already running for it, or a new one.
    func prepare(_ url: URL) -> Task<Prepared?, Never> {
        if let existing = running[url] { return existing }
        let task = Task { [weak self] () -> Prepared? in
            let header = await ImageDecoding.displaySize(of: url)
            let sides = header.map {
                ImageDecodePlan.sides(width: Int($0.width), height: Int($0.height), quickSide: ImageDecodePlan.viewerQuickSide)
            } ?? []
            // no plan = Quick Look's picture, or a file whose header says nothing: one request, `decode` knows what to do
            let side = sides.first ?? ImageDecoding.maxPixelSize
            // a cancelled request was already taken out of `running` by whoever cancelled it (and the url may be asked for again since)
            guard let decoded = await ImageDecoding.decodeForPreview(url, maxSide: side, hdr: true), !Task.isCancelled else { return nil }
            let prepared = Prepared(header: header, sides: sides, first: decoded)
            self?.running[url] = nil
            self?.ready[url] = prepared
            return prepared
        }
        running[url] = task
        return task
    }

    /// Decode these ahead (the neighbours, nearest first).
    func prefetch(_ urls: [URL]) {
        for url in urls where ready[url] == nil && running[url] == nil {
            aheadRequests.append(url.path)
            _ = prepare(url)
        }
    }

    /// Let go of everything that is not `wanted`: a decode that has not finished is cancelled (it leaves the queue), a bitmap is freed.
    func keep(_ wanted: [URL]) {
        let keep = Set(wanted)
        for (url, task) in running where !keep.contains(url) {
            task.cancel()
            running[url] = nil
        }
        for url in ready.keys where !keep.contains(url) { ready[url] = nil }
    }

    /// The file changed on disk: decode it again.
    func forget(_ url: URL) {
        running[url]?.cancel()
        running[url] = nil
        ready[url] = nil
    }

    func removeAll() { keep([]) }
}
