import AppKit
import SuperExplorerCore

/// Name column: the entry's real icon + its name. System label colour: the table flips it to the selection text colour
/// itself (a view-based table sets `backgroundStyle` on its cell, which the `textField` follows).
final class NameCellView: NSTableCellView {
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")

    /// The name's text field (F1's rename puts it into edit mode through `ListViewHandle.beginRename`).
    var nameField: NSTextField { label }
    /// The tooltip the name currently carries: the full name while it is cut off, else none.
    var nameToolTip: String? { label.toolTip }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = Metrics.bodyFont
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.truncatesLastVisibleLine = true
        addSubview(iconView)
        addSubview(label)
        textField = label
        imageView = iconView
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.cellSidePadding),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: Metrics.rowIconSize),
            iconView.heightAnchor.constraint(equalToConstant: Metrics.rowIconSize),
            label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func configure(with entry: FileEntry, icon: NSImage, style: ListRowStyle = ListRowStyle()) {
        label.stringValue = entry.name
        iconView.image = icon
        setAccessibilityLabel(entry.name)
        label.toolTip = nil
        alphaValue = style.dimmed ? ListRowStyle.dimmedAlpha : 1
        needsLayout = true
    }

    /// A name that does not fit shows its full text in a tooltip (Q2.7) — set once the label has its final width, so a column
    /// dragged wider takes the tooltip away and one dragged narrower brings it back.
    override func layout() {
        super.layout()
        let tip = CellTips.truncatedText(of: label)
        if label.toolTip != tip { label.toolTip = tip }
    }
}

/// Date / Kind / Size / Tags columns: one line of secondary text (system secondary label colour).
final class TextCellView: NSTableCellView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = Metrics.bodyFont
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func configure(text: String, alignment: NSTextAlignment, style: ListRowStyle = ListRowStyle()) {
        label.stringValue = text
        label.alignment = alignment
        label.toolTip = nil
        setAccessibilityLabel(text)
        alphaValue = style.dimmed ? ListRowStyle.dimmedAlpha : 1
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let tip = CellTips.truncatedText(of: label)
        if label.toolTip != tip { label.toolTip = tip }
    }
}

enum CellTips {
    /// The label's text when it is wider than the label (it is being cut off), else `nil`.
    static func truncatedText(of label: NSTextField) -> String? {
        let text = label.stringValue
        guard !text.isEmpty, label.bounds.width > 0 else { return nil }
        let needed = label.attributedStringValue.size().width
        return needed > label.bounds.width + 0.5 ? text : nil
    }
}
