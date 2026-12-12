import AppKit
import SuperExplorerCore

// The pieces of the spreadsheet preview's grid: a lightweight text cell, the row-number gutter, and the table itself.
// The grid is a stock view-based `NSTableView` (so 100,000 rows cost the rows on screen), its column letters are the
// table's own header (sticky at the top), and the row numbers are the scroll view's vertical ruler — the system's way to
// keep a gutter fixed while the content scrolls sideways (it is what a code editor's line numbers are).

/// One cell: a single line of text, clipped with an ellipsis, in the table's font. Reused by the table, so `configure` sets everything.
final class SheetCellView: NSTextField {
    static let identifier = NSUserInterfaceItemIdentifier("preview.sheet.cell")
    static let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    static let boldFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.identifier
        isBordered = false
        drawsBackground = false
        isEditable = false
        isSelectable = false
        lineBreakMode = .byTruncatingTail
        usesSingleLineMode = true
        cell?.truncatesLastVisibleLine = true
        font = Self.font
        textColor = .labelColor
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func configure(text: String, address: String, numeric: Bool, bold: Bool) {
        let oneLine = SheetLayout.singleLine(text)
        stringValue = oneLine ?? text
        alignment = numeric ? .right : .left
        font = bold ? Self.boldFont : Self.font
        // the whole text, line breaks and all, for a cell that cannot show it
        toolTip = oneLine != nil || text.count > 24 ? text : nil
        setAccessibilityLabel(oneLine ?? text)
        setAccessibilityIdentifier("preview.sheet.cell:\(address)")
    }
}

/// The row numbers: 1, 2, 3… in the gutter at the left of the grid. Draws only the rows on screen.
final class RowNumberRuler: NSRulerView {
    weak var table: NSTableView?
    private let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)

    override var isFlipped: Bool { true }

    // The ruler keeps the accessibility AppKit gives it (an `AXRuler` child of the scroll area). Do NOT hide it by overriding
    // `isAccessibilityElement` / `accessibilityChildren`: `NSScrollView`'s own `accessibilityChildren` then inserts nil into an
    // array — an Objective-C exception that takes the app down the moment VoiceOver (or the test driver) reads the pane.
    override init(scrollView: NSScrollView?, orientation: NSRulerView.Orientation) {
        super.init(scrollView: scrollView, orientation: orientation)
        ruleThickness = 28
        setAccessibilityLabel(String(localized: "Row numbers"))
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError("not used") }

    /// The numbers drawn for the rows on screen (the driver reads them).
    private(set) var visibleNumbers: [Int] = []

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let table else { return }
        NSColor.controlBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.maxX - 1, y: bounds.minY, width: 1, height: bounds.height).fill()

        let visible = table.rows(in: table.visibleRect)
        guard visible.length > 0 else {
            visibleNumbers = []
            return
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        var numbers: [Int] = []
        for row in visible.location..<NSMaxRange(visible) {
            let rowRect = table.rect(ofRow: row)
            let origin = convert(NSPoint(x: 0, y: rowRect.minY), from: table)
            let label = String(row + 1) as NSString
            let size = label.size(withAttributes: attributes)
            let y = origin.y + (rowRect.height - size.height) / 2
            guard y + size.height >= rect.minY, y <= rect.maxY else { continue }
            label.draw(at: NSPoint(x: bounds.maxX - size.width - 6, y: y), withAttributes: attributes)
            numbers.append(row + 1)
        }
        visibleNumbers = numbers
    }
}

/// The grid. A plain table with the look of a spreadsheet: thin grid lines, small rows, no alternating stripes.
final class SheetGridView: NSTableView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        style = .plain
        rowHeight = 18
        intercellSpacing = NSSize(width: 1, height: 1)
        gridStyleMask = [.solidVerticalGridLineMask, .solidHorizontalGridLineMask]
        gridColor = .separatorColor
        usesAlternatingRowBackgroundColors = false
        backgroundColor = .textBackgroundColor
        allowsColumnReordering = false
        allowsColumnSelection = false
        allowsMultipleSelection = true
        allowsEmptySelection = true
        columnAutoresizingStyle = .noColumnAutoresizing
        focusRingType = .none
        usesAutomaticRowHeights = false
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }
}
