import AppKit
import SuperExplorerCore

/// A name column's cell (icon in `imageView`, name in `textField`), which knows which part of it IS the file.
protocol FileNameCell: NSTableCellView {}

extension FileNameCell {
    /// Is `point` (this cell's coordinates) on the icon or on the name's text — the parts of a row that ARE the file, as in
    /// Finder? The empty rest of the cell is background: a drag from there draws a selection rectangle (MS1).
    func isOnFile(_ point: NSPoint) -> Bool {
        guard let icon = imageView, let name = textField else { return true }
        let textEnd = name.frame.minX + min(ceil(name.attributedStringValue.size().width) + 4, name.frame.width)
        return point.x >= icon.frame.minX && point.x <= textEnd
    }
}

/// Name column: the entry's real icon + its name. System label colour: the table flips it to the selection text colour
/// itself (a view-based table sets `backgroundStyle` on its cell, which the `textField` follows).
final class NameCellView: NSTableCellView, FileNameCell {
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    /// The row style's `nameAccessory` (tag dots), at the trailing edge; no width while there is none.
    private let accessoryView = NSImageView()
    private var accessoryWidth: NSLayoutConstraint!
    private var accessoryGap: NSLayoutConstraint!
    private var entryName = ""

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
        accessoryView.translatesAutoresizingMaskIntoConstraints = false
        accessoryView.imageScaling = .scaleNone
        accessoryView.isHidden = true
        addSubview(iconView)
        addSubview(label)
        addSubview(accessoryView)
        textField = label
        imageView = iconView
        accessoryWidth = accessoryView.widthAnchor.constraint(equalToConstant: 0)
        accessoryGap = accessoryView.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 0)
        // the name gives way to the accessory, never the other way round
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.cellSidePadding),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: Metrics.rowIconSize),
            iconView.heightAnchor.constraint(equalToConstant: Metrics.rowIconSize),
            label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            accessoryGap,
            accessoryWidth,
            accessoryView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            accessoryView.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func configure(with entry: FileEntry, icon: NSImage, style: ListRowStyle = ListRowStyle()) {
        entryName = entry.name
        label.stringValue = entry.name
        iconView.image = icon
        label.toolTip = nil
        apply(style)
    }

    /// The icon the cell shows right now (the test driver samples it — X16).
    var shownIcon: NSImage? { iconView.image }

    /// A better icon for the same entry arrived (a folder's Quick Look icon, X16): swapped in place.
    func setIcon(_ icon: NSImage) {
        if iconView.image !== icon { iconView.image = icon }
    }

    /// The row style alone (the name and the icon stay: a name that is being edited is not touched).
    func apply(_ style: ListRowStyle) {
        alphaValue = style.dimmed ? ListRowStyle.dimmedAlpha : 1
        let image = style.nameAccessory
        if accessoryView.image !== image { accessoryView.image = image }
        accessoryView.isHidden = image == nil
        accessoryWidth.constant = image.map { ceil($0.size.width) } ?? 0
        accessoryGap.constant = image == nil ? 0 : 6
        accessoryView.setAccessibilityLabel(style.nameAccessoryLabel)
        setAccessibilityLabel(style.nameAccessoryLabel.map { "\(entryName), \($0)" } ?? entryName)
        needsLayout = true
    }

    /// The accessory the cell shows right now (the test driver reads it).
    var hasAccessory: Bool { !accessoryView.isHidden }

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
        label.alignment = alignment
        label.toolTip = nil
        apply(style, text: text)
    }

    /// The row style and the text it may have changed (a Tags cell after a tag was added).
    func apply(_ style: ListRowStyle, text: String) {
        if label.stringValue != text { label.stringValue = text }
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
