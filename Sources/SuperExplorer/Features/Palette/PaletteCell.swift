import AppKit
import SuperExplorerCore

/// One result of the palette: icon, title, where it is (menu or path), and at the right its shortcut or what it is. Matched
/// letters are bold (in the accent colour on an unselected row). On the selected row everything takes the system's colour for
/// text on the accent.
final class PaletteCell: NSTableCellView {
    private let iconView = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")
    private let trailing = NSTextField(labelWithString: "")
    private var row: PaletteRow?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for view in [iconView, title, hint, trailing] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        textField = title
        imageView = iconView
        title.lineBreakMode = .byTruncatingTail
        hint.lineBreakMode = .byTruncatingMiddle
        trailing.alignment = .right
        title.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        title.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        hint.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        hint.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
        trailing.setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: Metrics.rowIconSize),
            iconView.heightAnchor.constraint(equalToConstant: Metrics.rowIconSize),
            title.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            hint.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 8),
            hint.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            trailing.leadingAnchor.constraint(greaterThanOrEqualTo: hint.trailingAnchor, constant: 8),
            trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            trailing.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyStyle() }
    }

    func configure(_ row: PaletteRow, icon: NSImage, trailingText: String) {
        self.row = row
        iconView.image = icon
        trailing.stringValue = trailingText
        applyStyle()
        setAccessibilityLabel([row.title, row.hint, trailingText].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    private func applyStyle() {
        guard let row else { return }
        let selected = backgroundStyle == .emphasized
        let primary: NSColor = selected ? .alternateSelectedControlTextColor : .labelColor
        let secondary: NSColor = selected ? .alternateSelectedControlTextColor : .secondaryLabelColor
        let size = NSFont.systemFontSize, small = NSFont.smallSystemFontSize
        title.attributedStringValue = Self.text(
            row.title, marks: row.titleMarks, font: .systemFont(ofSize: size), color: primary,
            markFont: .boldSystemFont(ofSize: size), markColor: selected ? primary : .controlAccentColor)
        hint.attributedStringValue = Self.text(
            row.hint, marks: row.hintMarks, font: .systemFont(ofSize: small), color: secondary,
            markFont: .boldSystemFont(ofSize: small), markColor: primary)
        trailing.font = .systemFont(ofSize: small)
        trailing.textColor = secondary
        iconView.contentTintColor = secondary
    }

    private static func text(
        _ string: String, marks: [Int], font: NSFont, color: NSColor, markFont: NSFont, markColor: NSColor
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        let out = NSMutableAttributedString(
            string: string, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
        let marked = Set(marks)
        for (offset, index) in string.indices.enumerated() where marked.contains(offset) {
            out.addAttributes([.font: markFont, .foregroundColor: markColor], range: NSRange(index...index, in: string))
        }
        return out
    }
}

/// A section's title ("Commands", "Recent folders").
final class PaletteHeaderCell: NSTableCellView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        label.textColor = .secondaryLabelColor
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func configure(_ title: String) { label.stringValue = title }
}
