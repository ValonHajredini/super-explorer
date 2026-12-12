import AppKit
import SuperExplorerCore

/// The colours of the syntax kinds: system colours only, so light and dark, Increase Contrast and a non-blue accent all work with no
/// table of our own. The kinds follow Xcode's habits (keywords pink, types purple, strings red, numbers blue, comments quiet).
enum SyntaxPalette {
    /// The attribute that remembers which kind a coloured run is (the test state and the heading weight read it).
    static let tokenKey = NSAttributedString.Key("superexplorer.syntax-token")

    static func color(for kind: SyntaxKind) -> NSColor {
        switch kind {
        case .keyword: return .systemPink
        case .type: return .systemPurple
        case .string: return .systemRed
        case .number: return .systemBlue
        case .comment: return .secondaryLabelColor
        case .function: return .systemIndigo
        case .attribute: return .systemBrown
        case .literal: return .systemPink
        case .property: return .systemTeal
        case .tag: return .systemPink
        case .variable: return .systemTeal
        case .heading: return .systemBlue
        case .link: return .linkColor
        case .emphasis: return .systemOrange
        case .inserted: return .systemGreen
        case .deleted: return .systemRed
        case .meta: return .systemBrown
        }
    }

    /// Headings are set a notch heavier than the rest of the source.
    static func isBold(_ kind: SyntaxKind) -> Bool { kind == .heading }
}

/// The fonts of the text preview: the system's monospaced font for source and plain text.
enum TextFonts {
    static let codeSize: CGFloat = 12
    static var code: NSFont { .monospacedSystemFont(ofSize: codeSize, weight: .regular) }
    static var codeBold: NSFont { .monospacedSystemFont(ofSize: codeSize, weight: .semibold) }
}

/// Source and plain text as an attributed string: one monospaced font, the system's label colour, the syntax colours on top.
enum CodeText {
    static func attributed(text: String, spans: [HighlightSpan]) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byCharWrapping  // a long URL or token has no space to break at
        style.lineSpacing = 1
        // a tab is four columns of this font, not the 28 points of a text view's default
        let columnWidth = ("0" as NSString).size(withAttributes: [.font: TextFonts.code]).width
        style.defaultTabInterval = columnWidth * 4
        style.tabStops = []
        let result = NSMutableAttributedString(
            string: text, attributes: [.font: TextFonts.code, .foregroundColor: NSColor.labelColor, .paragraphStyle: style])
        let length = result.length
        for span in spans where span.location >= 0 && span.end <= length {
            let range = NSRange(location: span.location, length: span.length)
            var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: SyntaxPalette.color(for: span.kind), SyntaxPalette.tokenKey: span.kind.rawValue]
            if SyntaxPalette.isBold(span.kind) { attributes[.font] = TextFonts.codeBold }
            result.addAttributes(attributes, range: range)
        }
        return result
    }
}
