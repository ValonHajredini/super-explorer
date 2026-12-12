import Foundation
import Observation
import Synchronization
import SuperExplorerCore

/// Everything the preview needs of a text file, worked out off the main thread (the read, the decoding, the colours, the Markdown parse).
nonisolated struct LoadedText: Sendable {
    var model: TextDecoding.Model
    /// Syntax colours of `model.text` (code; and Markdown's source). Empty for plain text.
    var spans: [HighlightSpan]
    /// Where each line of `model.text` starts (UTF-16), for the line-number gutter.
    var lineStarts: [Int]
    /// Markdown only: the document, parsed from the first `TextDecoding.maxRenderedMarkdown` characters.
    var blocks: [MarkdownBlock]?
    /// Markdown only: the rendering stopped short of the end of the text read.
    var renderCut: Bool
    /// UTF-16 length that got colours (a file is coloured up to `SyntaxHighlighter.limit`).
    var coloredLength: Int
}

nonisolated enum TextLoadResult: Sendable {
    case unreadable
    case loaded(LoadedText)
}

/// What the text preview's loader has done (the driver reads it: `features.preview-text`).
nonisolated struct TextLoadStats: Sendable {
    var requests = 0
    var loaded = 0
    var cancelled = 0
    var inFlight = 0
    var peakInFlight = 0
}

nonisolated enum TextLoader {
    /// At most this many files are read and prepared at once, the newest request first (`LIFOGate`): arrowing through a folder of
    /// logs faster than they load leaves the ones stepped past in the queue — their renderer is released, its task cancelled, and a
    /// cancelled request leaves the queue without reading its megabyte.
    static let maxConcurrent = 2
    private static let gate = LIFOGate(limit: maxConcurrent)
    private static let statistics = Mutex(TextLoadStats())
    static var stats: TextLoadStats { statistics.withLock { $0 } }

    /// e2e only (`SE_E2E=1` + `SE_PREVIEW_DELAY_MS`, the image renderer's variable): every load waits this long (cancellably) once it
    /// has its slot, so a test can step on faster than files load and watch the stepped-past ones be cancelled.
    private static let e2eDelayMilliseconds: Int = {
        let env = ProcessInfo.processInfo.environment
        guard env["SE_E2E"] == "1" else { return 0 }
        return env["SE_PREVIEW_DELAY_MS"].flatMap { Int($0) }.map { max(0, $0) } ?? 0
    }()

    /// Reads and prepares the file: bounded and cancellable. `nil` = the calling task was cancelled (the selection moved on);
    /// a file that is gone, unreadable or not a regular file is `.unreadable`.
    @concurrent static func load(_ url: URL, kind: TextKind) async -> TextLoadResult? {
        statistics.withLock { $0.requests += 1 }
        do { try await gate.acquire() } catch {
            statistics.withLock { $0.cancelled += 1 }
            return nil
        }
        statistics.withLock {
            $0.inFlight += 1
            $0.peakInFlight = max($0.peakInFlight, $0.inFlight)
        }
        if e2eDelayMilliseconds > 0 { try? await Task.sleep(for: .milliseconds(e2eDelayMilliseconds)) }
        let result = Task.isCancelled ? nil : prepare(url, kind: kind)
        await gate.release()
        let cancelled = result == nil || Task.isCancelled
        statistics.withLock {
            $0.inFlight -= 1
            if cancelled { $0.cancelled += 1 } else { $0.loaded += 1 }
        }
        return cancelled ? nil : result
    }

    /// The read, the decoding, the colours and the Markdown parse, with a look at the task's cancellation between the steps.
    private static func prepare(_ url: URL, kind: TextKind) -> TextLoadResult? {
        guard let read = try? TextFileReader.read(url) else { return .unreadable }
        if Task.isCancelled { return nil }
        let model = TextDecoding.build(bytes: read.bytes, fileSize: read.fileSize)
        guard model.content == .text else {
            return .loaded(LoadedText(model: model, spans: [], lineStarts: [], blocks: nil, renderCut: false, coloredLength: 0))
        }
        if Task.isCancelled { return nil }
        var spans: [HighlightSpan] = []
        var blocks: [MarkdownBlock]?
        var cut = false
        let lineStarts = TextDecoding.lineStartOffsets(of: model.text)
        switch kind.type {
        case .text:
            break
        case .code:
            spans = SyntaxHighlighter.spans(in: model.text, language: kind.language)
        case .markdown:
            spans = SyntaxHighlighter.spans(in: model.text, language: .markdown)
            if Task.isCancelled { return nil }
            let prefix = TextDecoding.markdownPrefix(model.text)
            cut = prefix != nil
            blocks = MarkdownParser.parse(prefix ?? model.text)
        }
        let colored = kind.type == .text ? 0 : SyntaxHighlighter.scannedLength(of: model.text)
        return .loaded(LoadedText(model: model, spans: spans, lineStarts: lineStarts, blocks: blocks, renderCut: cut, coloredLength: colored))
    }
}

/// What the pane's information rows say about the text file that is shown ("Lines", "Encoding"): the renderer files them when the
/// read is done, the rows read them (an `@Observable`, so the pane's list updates by itself).
@Observable
final class TextFacts {
    static let shared = TextFacts()

    struct Facts: Equatable {
        var lines: String?
        var encoding: String?
    }

    private struct Key: Hashable {
        var path: String
        var size: Int64?
        var modified: Date?
    }

    private var facts: [Key: Facts] = [:]
    private var order: [Key] = []

    private func key(_ entry: FileEntry) -> Key { Key(path: entry.url.path, size: entry.size, modified: entry.modified) }

    func facts(for entry: FileEntry) -> Facts? { facts[key(entry)] }

    func set(_ value: Facts, for entry: FileEntry) {
        let k = key(entry)
        if facts[k] == nil { order.append(k) }
        facts[k] = value
        if order.count > 64 { facts[order.removeFirst()] = nil }
    }
}
