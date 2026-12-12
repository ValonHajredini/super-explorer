import Foundation

// Markdown for the preview, as data. Foundation's own parser (`AttributedString(markdown:)`, GitHub-flavoured: tables, strikethrough,
// autolinks) reads the text; this turns its flat runs-with-intents into a tree of blocks the app styles with TextKit. Nothing here
// executes or fetches anything: raw HTML stays text, an image is its alt text and an address (the app never loads it), a link is a
// string until `MarkdownLinks` says it may be offered.

public struct MarkdownInline: Equatable, Sendable {
    public var text: String
    public var bold = false
    public var italic = false
    public var code = false
    public var strike = false
    /// Raw HTML as the author wrote it (shown as code, never interpreted).
    public var html = false
    /// A hard line break inside a paragraph (`text` is "\n").
    public var lineBreak = false
    /// The destination as written, not yet checked.
    public var link: String?
    /// An image's source as written (`text` is its alt text). Never loaded.
    public var image: String?

    public init(_ text: String, bold: Bool = false, italic: Bool = false, code: Bool = false, strike: Bool = false, link: String? = nil) {
        self.text = text
        self.bold = bold
        self.italic = italic
        self.code = code
        self.strike = strike
        self.link = link
    }
}

public struct MarkdownItem: Equatable, Sendable {
    /// `nil` = a plain item; `false` / `true` = a task item, unticked / ticked (`- [ ]`, `- [x]`).
    public var task: Bool?
    public var blocks: [MarkdownBlock]
    public init(task: Bool? = nil, blocks: [MarkdownBlock]) {
        self.task = task
        self.blocks = blocks
    }
}

public struct MarkdownTable: Equatable, Sendable {
    public enum Alignment: Sendable { case left, center, right }
    public var alignments: [Alignment]
    public var header: [[MarkdownInline]]
    public var rows: [[[MarkdownInline]]]
    public var columnCount: Int { max(alignments.count, header.count, rows.map(\.count).max() ?? 0) }
}

public indirect enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, inlines: [MarkdownInline])
    case paragraph([MarkdownInline])
    case code(language: String?, text: String)
    case quote([MarkdownBlock])
    case list(ordered: Bool, start: Int, items: [MarkdownItem])
    case table(MarkdownTable)
    case rule
    /// A raw HTML block, shown as text.
    case html(String)
}

public enum MarkdownParser {
    /// How deep blocks may nest before the rest is flattened (a file of 5,000 `>` must not recurse 5,000 deep).
    static let maxDepth = 24

    public static func parse(_ source: String) -> [MarkdownBlock] {
        if source.isEmpty { return [] }
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
        guard let attributed = try? AttributedString(markdown: source, options: options) else {
            return [.paragraph([MarkdownInline(source)])]
        }
        let root = Node(kind: nil, identity: 0)
        var orphans = 0
        for run in attributed.runs {
            var inline = MarkdownInline(String(attributed[run.range].characters))
            if let intent = run.inlinePresentationIntent {
                inline.bold = intent.contains(.stronglyEmphasized)
                inline.italic = intent.contains(.emphasized)
                inline.code = intent.contains(.code)
                inline.strike = intent.contains(.strikethrough)
                inline.html = intent.contains(.inlineHTML) || intent.contains(.blockHTML)
                if intent.contains(.softBreak) { inline.text = " " }
                if intent.contains(.lineBreak) { inline.text = "\n"; inline.lineBreak = true }
            }
            inline.link = run.link?.absoluteString
            if let image = run.imageURL { inline.image = image.absoluteString }

            // the runs name their blocks innermost first; walk them outermost first, reusing the node of the same identity
            // (never deeper than `maxDepth`: a file of 5,000 ">" would build a tree whose release recurses 5,000 deep and overflows the stack)
            let path = (run.presentationIntent?.components ?? []).reversed().prefix(maxDepth)
            var node = root
            for component in path {
                if let last = node.children.last, last.identity == component.identity {
                    node = last
                } else {
                    let child = Node(kind: component.kind, identity: component.identity)
                    node.children.append(child)
                    node = child
                }
            }
            if path.isEmpty {
                // a run outside every block: a raw HTML block (or stray text). One node per such run keeps them in order.
                orphans += 1
                let child = Node(kind: nil, identity: -orphans)
                child.isOrphan = true
                node.children.append(child)
                node = child
            }
            node.inlines.append(inline)
        }
        return blocks(of: root)
    }

    // MARK: the tree

    private final class Node {
        let kind: PresentationIntent.Kind?
        let identity: Int
        var children: [Node] = []
        var inlines: [MarkdownInline] = []
        var isOrphan = false
        init(kind: PresentationIntent.Kind?, identity: Int) {
            self.kind = kind
            self.identity = identity
        }
    }

    private static func blocks(of node: Node) -> [MarkdownBlock] {
        node.children.compactMap { block($0) }
    }

    /// What a container holds: its own text (only when the nesting limit cut its children off) and then its child blocks.
    private static func content(of node: Node) -> [MarkdownBlock] {
        (node.inlines.isEmpty ? [] : [.paragraph(node.inlines)]) + blocks(of: node)
    }

    private static func block(_ node: Node) -> MarkdownBlock? {
        if node.isOrphan {
            let text = node.inlines.map(\.text).joined()
            let trimmed = text.trimmingCharacters(in: .newlines)
            return trimmed.isEmpty ? nil : .html(trimmed)
        }
        guard let kind = node.kind else { return nil }
        switch kind {
        case .paragraph:
            return .paragraph(node.inlines)
        case .header(let level):
            return .heading(level: level, inlines: node.inlines)
        case .codeBlock(let hint):
            var text = node.inlines.map(\.text).joined()
            if text.hasSuffix("\n") { text.removeLast() }
            return .code(language: hint?.isEmpty == false ? hint : nil, text: text)
        case .thematicBreak:
            return .rule
        case .blockQuote:
            return .quote(content(of: node))
        case .orderedList, .unorderedList:
            var start = 1
            var items: [MarkdownItem] = []
            for child in node.children {
                guard case .listItem(let ordinal)? = child.kind else { continue }
                if items.isEmpty { start = ordinal }
                var body = content(of: child)
                items.append(MarkdownItem(task: takeTaskMarker(&body), blocks: body))
            }
            if case .orderedList = kind { return .list(ordered: true, start: start, items: items) }
            return .list(ordered: false, start: 1, items: items)
        case .listItem:
            return nil  // only reached through its list
        case .table(let columns):
            return .table(table(node, columns: columns))
        case .tableHeaderRow, .tableRow, .tableCell:
            return nil
        @unknown default:
            return .paragraph(node.inlines)
        }
    }

    /// `[ ] ` / `[x] ` at the start of an item's first paragraph: removes it and says which it was.
    private static func takeTaskMarker(_ blocks: inout [MarkdownBlock]) -> Bool? {
        guard case .paragraph(var inlines)? = blocks.first, let first = inlines.first, !first.code, first.link == nil else { return nil }
        let text = first.text
        let state: Bool
        if text.hasPrefix("[ ] ") || text == "[ ]" { state = false } else if text.hasPrefix("[x] ") || text.hasPrefix("[X] ") || text == "[x]" || text == "[X]" { state = true } else { return nil }
        inlines[0].text = String(text.dropFirst(min(4, text.count)))
        if inlines[0].text.isEmpty { inlines.removeFirst() }
        blocks[0] = .paragraph(inlines)
        return state
    }

    private static func table(_ node: Node, columns: [PresentationIntent.TableColumn]) -> MarkdownTable {
        func cells(_ row: Node) -> [[MarkdownInline]] { row.children.filter { if case .tableCell = $0.kind { return true } else { return false } }.map(\.inlines) }
        var header: [[MarkdownInline]] = []
        var rows: [[[MarkdownInline]]] = []
        for child in node.children {
            switch child.kind {
            case .tableHeaderRow?: header = cells(child)
            case .tableRow?: rows.append(cells(child))
            default: break
            }
        }
        let alignments = columns.map { column -> MarkdownTable.Alignment in
            switch column.alignment {
            case .center: return .center
            case .right: return .right
            default: return .left
            }
        }
        return MarkdownTable(alignments: alignments, header: header, rows: rows)
    }
}

// MARK: - how much of a table is drawn as a table

/// A text table is laid out whole: TextKit measures every cell before it can place the first row, on the main thread. Measured in the
/// pane, 3,000 cells take about a tenth of a second, 60,000 take sixteen seconds and 200 columns take seconds whatever the rows. So a
/// rendered document draws a bounded number of cells as real tables: a long table shows its first rows and says how many there are, a
/// table too wide for any pane (or one that comes after the document's budget is spent) is shown as its rows of text. Source always
/// shows all of it.
public struct MarkdownTableBudget: Equatable, Sendable {
    /// More columns than this cannot be read in a pane of 240 to 640 points, and cost the most to lay out.
    public static let maxColumns = 24
    /// Cells of one table that are drawn (its header row included).
    public static let maxCellsPerTable = 2_000
    /// Cells of all the tables of one document.
    public static let maxCellsPerDocument = 10_000

    public enum Plan: Equatable, Sendable {
        /// A real table with its header and the first `rows` body rows.
        case grid(rows: Int)
        /// The rows as lines of text.
        case text
    }

    public private(set) var cellsLeft: Int

    public init(cells: Int = MarkdownTableBudget.maxCellsPerDocument) { cellsLeft = cells }

    /// What to draw of a table of `columns` columns and `rows` body rows; takes what it grants out of the document's budget.
    public mutating func plan(columns: Int, rows: Int) -> Plan {
        guard columns > 0, columns <= Self.maxColumns else { return .text }
        let cells = min(Self.maxCellsPerTable, cellsLeft)
        let fits = cells / columns - 1  // body rows beside the header
        guard fits >= min(max(rows, 0), 1) else { return .text }
        let shown = min(max(rows, 0), fits)
        cellsLeft -= (shown + 1) * columns
        return .grid(rows: shown)
    }
}

// MARK: - links

/// What a click on a link in a rendered document may do. The preview is a picture of the file, not a browser: a link is never followed
/// on its own. A web or mail address is offered (open in the default browser after the user confirms, or copy it); every other
/// destination — a relative path, a `file:` URL, `javascript:`, `data:`, an app's own scheme — is not a link at all.
public enum MarkdownLinks {
    public static let allowedSchemes: Set<String> = ["http", "https", "mailto"]

    /// The URL to offer, or `nil` when the destination must stay inert.
    public static func offered(_ destination: String) -> URL? {
        let trimmed = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 2_000, !trimmed.contains(where: { $0.isNewline || $0 == "\0" }) else { return nil }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), allowedSchemes.contains(scheme) else { return nil }
        if scheme != "mailto", (url.host() ?? "").isEmpty { return nil }
        return url
    }
}
