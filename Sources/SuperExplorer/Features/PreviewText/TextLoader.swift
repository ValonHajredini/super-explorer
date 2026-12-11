import Foundation
import Observation
import SuperExplorerCore

/// Everything the preview needs of a text file, worked out off the main thread (the read, the decoding, the colours, the Markdown parse).
struct LoadedText: Sendable {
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

enum TextLoadResult: Sendable {
    case unreadable
    case loaded(LoadedText)
}

enum TextLoader {
    /// Reads and prepares the file. Cancellable between the steps; a file that is gone, unreadable or not a regular file is `.unreadable`.
    @concurrent static func load(_ url: URL, kind: TextKind) async -> TextLoadResult {
        guard let read = try? TextFileReader.read(url) else { return .unreadable }
        if Task.isCancelled { return .unreadable }
        let model = TextDecoding.build(bytes: read.bytes, fileSize: read.fileSize)
        guard model.content == .text else {
            return .loaded(LoadedText(model: model, spans: [], lineStarts: [], blocks: nil, renderCut: false, coloredLength: 0))
        }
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
            if Task.isCancelled { return .unreadable }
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
