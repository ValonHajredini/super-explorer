import AppKit
import SuperExplorerCore

/// Rendered Markdown as one attributed string for the text view: system fonts and colours, TextKit's own list tabs, text tables and
/// text blocks (a rounded box for code, a bar for a quotation). Nothing is loaded and nothing runs: an image is its alt text, raw HTML
/// is shown as text, and a link is a link only when `MarkdownLinks` says it is a web or mail address — and a click on it is still a
/// question to the user (`LinkConfirmation`), never an action.
///
/// Why TextKit and not a web view: the result is a real `NSTextView` — system fonts and colours that follow light / dark / Increase
/// Contrast by themselves, selection and ⌘C / ⌘A / ⌘F from the text view, VoiceOver reads it as text, no second process, no
/// JavaScript engine to switch off and no network stack to lock down — and the test state can read what is drawn.
struct MarkdownRenderer {
    /// What was drawn (the test state, and a sanity check for the unit tests of the model).
    struct Stats: Equatable {
        var headings = 0
        var paragraphs = 0
        var lists = 0
        var tasksOpen = 0
        var tasksDone = 0
        var tables = 0
        var codeBlocks = 0
        var quotes = 0
        var rules = 0
        var links = 0
        var inertLinks = 0
        var images = 0
        /// Tables that show only their first rows, the rows they leave out, and tables shown as rows of text (`MarkdownTableBudget`).
        var tablesCut = 0
        var tableRowsHidden = 0
        var tablesAsText = 0
    }

    private(set) var stats = Stats()
    private var tableBudget = MarkdownTableBudget()
    private let output = NSMutableAttributedString()
    private let bodySize: CGFloat = NSFont.systemFontSize
    private static let listIndent: CGFloat = 22

    private struct Context {
        /// Points from the left edge (nested lists, items that hold several blocks).
        var indent: CGFloat = 0
        /// Text blocks every paragraph of this context sits in (one per quotation level).
        var blocks: [NSTextBlock] = []
        var color: NSColor = .labelColor
    }

    mutating func render(_ blocks: [MarkdownBlock]) -> NSAttributedString {
        emit(blocks, Context())
        if output.string.hasSuffix("\n") { output.deleteCharacters(in: NSRange(location: output.length - 1, length: 1)) }
        return output
    }

    // MARK: blocks

    private mutating func emit(_ blocks: [MarkdownBlock], _ context: Context) {
        for block in blocks { emit(block, context) }
    }

    private mutating func emit(_ block: MarkdownBlock, _ context: Context) {
        switch block {
        case .heading(let level, let inlines):
            stats.headings += 1
            let size: CGFloat = [22, 18, 16, 14, 13, 13][min(max(level, 1), 6) - 1]
            let weight: NSFont.Weight = level <= 2 ? .bold : .semibold
            let color = level >= 5 ? NSColor.secondaryLabelColor : context.color
            appendParagraph(inlines, font: .systemFont(ofSize: size, weight: weight), color: color, context, before: output.length == 0 ? 0 : 12, after: 4)
        case .paragraph(let inlines):
            stats.paragraphs += 1
            appendParagraph(inlines, font: .systemFont(ofSize: bodySize), color: context.color, context, before: 0, after: 8)
        case .code(let language, let text):
            stats.codeBlocks += 1
            appendCode(language: language, text: text, context)
        case .quote(let inner):
            stats.quotes += 1
            var next = context
            next.blocks.append(Self.quoteBlock())
            next.color = .secondaryLabelColor
            emit(inner, next)
        case .list(let ordered, let start, let items):
            stats.lists += 1
            appendList(ordered: ordered, start: start, items: items, context)
        case .table(let table):
            stats.tables += 1
            appendTable(table, context)
        case .rule:
            stats.rules += 1
            let line = NSTextBlock()
            line.setContentWidth(100, type: .percentageValueType)
            line.setBorderColor(NSColor.separatorColor, for: .maxY)
            line.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
            line.setWidth(8, type: .absoluteValueType, for: .margin, edge: .maxY)
            line.setWidth(2, type: .absoluteValueType, for: .padding, edge: .maxY)
            let style = paragraphStyle(context, blocks: context.blocks + [line], before: 4, after: 0)
            output.append(NSAttributedString(string: "\u{00A0}\n", attributes: [.font: NSFont.systemFont(ofSize: 4), .paragraphStyle: style]))
        case .html(let text):
            appendCodeLines(text, language: nil, context, tint: NSColor.secondaryLabelColor)
        }
    }

    /// A box with rounded corners behind code. A text block is a rectangle; this one draws its background rounded.
    private nonisolated final class CodeBlock: NSTextBlock {
        override func drawBackground(withFrame frameRect: NSRect, in controlView: NSView?, characterRange charRange: NSRange, layoutManager: NSLayoutManager) {
            guard let color = backgroundColor else { return }
            color.setFill()
            NSBezierPath(roundedRect: frameRect.insetBy(dx: 0.5, dy: 0), xRadius: 6, yRadius: 6).fill()
        }
    }

    private static func quoteBlock() -> NSTextBlock {
        let block = NSTextBlock()
        block.setContentWidth(100, type: .percentageValueType)
        block.setBorderColor(NSColor.tertiaryLabelColor, for: .minX)
        block.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
        block.setWidth(10, type: .absoluteValueType, for: .padding, edge: .minX)
        return block
    }

    private func paragraphStyle(_ context: Context, blocks: [NSTextBlock]? = nil, before: CGFloat, after: CGFloat, indent: CGFloat? = nil, alignment: NSTextAlignment = .natural) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        let left = indent ?? context.indent
        style.firstLineHeadIndent = left
        style.headIndent = left
        style.paragraphSpacingBefore = before
        style.paragraphSpacing = after
        style.lineSpacing = 2
        style.alignment = alignment
        style.lineBreakMode = .byWordWrapping
        style.textBlocks = blocks ?? context.blocks
        return style
    }

    private mutating func appendParagraph(_ inlines: [MarkdownInline], font: NSFont, color: NSColor, _ context: Context, before: CGFloat, after: CGFloat) {
        let style = paragraphStyle(context, before: before, after: after)
        let text = NSMutableAttributedString(attributedString: attributed(inlines, font: font, color: color))
        text.append(NSAttributedString(string: "\n"))
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        output.append(text)
    }

    private mutating func appendCode(language: String?, text: String, _ context: Context) {
        let syntax = language.flatMap { SyntaxLanguage(fenceInfo: $0) }
        appendCodeLines(text, language: syntax, context, tint: nil)
    }

    /// Lines of code in one rounded box (the lines share one text block, which is what makes them one box).
    private mutating func appendCodeLines(_ text: String, language: SyntaxLanguage?, _ context: Context, tint: NSColor?) {
        let block = CodeBlock()
        block.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06)
        block.setContentWidth(100, type: .percentageValueType)  // a text block with no width is as narrow as its text engine likes
        block.setWidth(8, type: .absoluteValueType, for: .padding)
        block.setWidth(8, type: .absoluteValueType, for: .margin, edge: .maxY)
        let spans = language.map { SyntaxHighlighter.spans(in: text, language: $0) } ?? []
        let colored = NSMutableAttributedString(attributedString: CodeText.attributed(text: text, spans: spans))
        if let tint { colored.addAttribute(.foregroundColor, value: tint, range: NSRange(location: 0, length: colored.length)) }
        colored.append(NSAttributedString(string: "\n", attributes: [.font: TextFonts.code]))
        let style = paragraphStyle(context, blocks: context.blocks + [block], before: 0, after: 0)
        style.lineBreakMode = .byCharWrapping
        colored.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: colored.length))
        output.append(colored)
    }

    // MARK: lists

    private mutating func appendList(ordered: Bool, start: Int, items: [MarkdownItem], _ context: Context) {
        var number = start
        for item in items {
            var marker: NSAttributedString
            if let done = item.task {
                if done { stats.tasksDone += 1 } else { stats.tasksOpen += 1 }
                marker = NSAttributedString(
                    string: done ? "\u{2611}" : "\u{2610}",
                    attributes: [.font: NSFont.systemFont(ofSize: bodySize + 1), .foregroundColor: done ? NSColor.controlAccentColor : NSColor.secondaryLabelColor])
            } else if ordered {
                marker = NSAttributedString(string: "\(number).", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: bodySize, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor])
            } else {
                marker = NSAttributedString(string: "\u{2022}", attributes: [.font: NSFont.systemFont(ofSize: bodySize + 3, weight: .bold), .foregroundColor: NSColor.secondaryLabelColor])
            }
            number += 1
            let textIndent = context.indent + Self.listIndent
            var inner = context
            inner.indent = textIndent
            var rest = item.blocks[...]
            if case .paragraph(let inlines)? = rest.first {
                // the first paragraph carries the marker: marker, a tab to the text's column, the text
                rest = rest.dropFirst()
                let style = paragraphStyle(context, before: 0, after: item.blocks.count > 1 || !rest.isEmpty ? 2 : 4, indent: textIndent)
                style.firstLineHeadIndent = context.indent
                style.tabStops = [NSTextTab(textAlignment: .left, location: textIndent)]
                let line = NSMutableAttributedString(attributedString: marker)
                line.append(NSAttributedString(string: "\t"))
                line.append(attributed(inlines, font: .systemFont(ofSize: bodySize), color: item.task == true ? NSColor.secondaryLabelColor : context.color))
                line.append(NSAttributedString(string: "\n"))
                line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
                output.append(line)
            } else {
                // an item that starts with something other than text (a code block, a nested list): the marker stands alone first
                let style = paragraphStyle(context, before: 0, after: 2, indent: textIndent)
                style.firstLineHeadIndent = context.indent
                let line = NSMutableAttributedString(attributedString: marker)
                line.append(NSAttributedString(string: "\n"))
                line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
                output.append(line)
            }
            emit(Array(rest), inner)
        }
    }

    // MARK: tables

    private mutating func appendTable(_ table: MarkdownTable, _ context: Context) {
        let columns = table.columnCount
        guard columns > 0 else { return }
        // a text table is laid out whole, on the main thread: only so many cells are drawn as one (see `MarkdownTableBudget`)
        let shownRows: Int
        switch tableBudget.plan(columns: columns, rows: table.rows.count) {
        case .text:
            stats.tablesAsText += 1
            appendTableAsText(table, context)
            return
        case .grid(let rows):
            shownRows = rows
        }
        defer {
            if shownRows < table.rows.count {
                stats.tablesCut += 1
                stats.tableRowsHidden += table.rows.count - shownRows
                appendCaption(
                    String(localized: "Showing the first \(shownRows.formatted()) of \(table.rows.count.formatted()) rows. Source has them all."), context)
            }
        }
        let grid = NSTextTable()
        grid.numberOfColumns = columns
        grid.collapsesBorders = true
        grid.setContentWidth(100, type: .percentageValueType)
        let rows = [table.header] + table.rows.prefix(shownRows)
        for (rowIndex, row) in rows.enumerated() {
            let isHeader = rowIndex == 0
            let isLast = rowIndex == rows.count - 1
            for column in 0..<columns {
                let block = NSTextTableBlock(table: grid, startingRow: rowIndex, rowSpan: 1, startingColumn: column, columnSpan: 1)
                block.setBorderColor(NSColor.separatorColor)
                block.setWidth(0.5, type: .absoluteValueType, for: .border)
                block.setWidth(5, type: .absoluteValueType, for: .padding)
                if isHeader { block.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06) }
                if isLast { block.setWidth(8, type: .absoluteValueType, for: .margin, edge: .maxY) }
                let alignment: NSTextAlignment
                switch column < table.alignments.count ? table.alignments[column] : .left {
                case .center: alignment = .center
                case .right: alignment = .right
                case .left: alignment = .left
                }
                let style = paragraphStyle(context, blocks: context.blocks + [block], before: 0, after: 0, alignment: alignment)
                let cell = NSMutableAttributedString(
                    attributedString: attributed(
                        column < row.count ? row[column] : [],
                        font: isHeader ? .systemFont(ofSize: bodySize, weight: .semibold) : .systemFont(ofSize: bodySize), color: context.color))
                cell.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: bodySize)]))
                cell.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: cell.length))
                output.append(cell)
            }
        }
    }

    /// A table that is not drawn as one: each row a line of text, the cells set apart by " | ", in the box code gets.
    private mutating func appendTableAsText(_ table: MarkdownTable, _ context: Context) {
        let rows = ([table.header] + table.rows).map { row in row.map { cell in cell.map(\.text).joined() }.joined(separator: " | ") }
        appendCodeLines(rows.joined(separator: "\n"), language: nil, context, tint: nil)
        let columns = table.columnCount
        appendCaption(
            columns > MarkdownTableBudget.maxColumns
                ? String(localized: "A table of \(columns.formatted()) columns is shown as text.")
                : String(localized: "This document has many large tables: this one is shown as text."), context)
    }

    /// A quiet line under a block that says what the preview left out.
    private mutating func appendCaption(_ text: String, _ context: Context) {
        let style = paragraphStyle(context, before: 0, after: 8)
        output.append(
            NSAttributedString(
                string: text + "\n",
                attributes: [.font: NSFont.preferredFont(forTextStyle: .caption1), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style]))
    }

    // MARK: text

    private mutating func attributed(_ inlines: [MarkdownInline], font base: NSFont, color: NSColor) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for inline in inlines {
            var font = base
            var foreground = color
            var attributes: [NSAttributedString.Key: Any] = [:]
            var text = inline.text
            if inline.lineBreak { text = "\u{2028}" }  // a line break inside the paragraph, not a new paragraph
            if inline.bold || inline.italic {
                var traits: NSFontDescriptor.SymbolicTraits = []
                if inline.bold { traits.insert(.bold) }
                if inline.italic { traits.insert(.italic) }
                let descriptor = base.fontDescriptor.withSymbolicTraits(base.fontDescriptor.symbolicTraits.union(traits))
                font = NSFont(descriptor: descriptor, size: base.pointSize) ?? base
            }
            if inline.code || inline.html {
                font = .monospacedSystemFont(ofSize: base.pointSize * 0.92, weight: inline.bold ? .semibold : .regular)
                attributes[.backgroundColor] = NSColor.labelColor.withAlphaComponent(inline.html ? 0.0 : 0.08)
                if inline.html { foreground = .secondaryLabelColor }
            }
            if inline.strike {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                foreground = .secondaryLabelColor
            }
            if inline.image != nil {
                // never loaded: the alt text stands in, in the quiet colour a missing picture gets
                stats.images += 1
                text = inline.text.isEmpty ? String(localized: "[Image]") : String(localized: "[Image: \(inline.text)]")
                foreground = .secondaryLabelColor
                font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            }
            if let destination = inline.link {
                if let url = MarkdownLinks.offered(destination) {
                    stats.links += 1
                    attributes[.link] = url
                } else {
                    stats.inertLinks += 1
                }
                attributes[.toolTip] = destination
            }
            attributes[.font] = font
            attributes[.foregroundColor] = foreground
            result.append(NSAttributedString(string: text, attributes: attributes))
        }
        return result
    }
}
