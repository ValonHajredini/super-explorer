import Foundation

/// How wide the table's columns are: each fits its widest text among the first rows (a sample, so a 200,000-cell sheet costs a
/// few thousand measurements, not all of them), within bounds so one long cell never takes the whole pane.
public enum SheetLayout {
    public struct Metrics: Sendable {
        /// The width of one character of the table's font, in points.
        public var characterWidth: Double = 6.6
        /// Left + right padding of a cell.
        public var padding: Double = 16
        public var minimum: Double = 44
        public var maximum: Double = 220
        /// Rows looked at.
        public var sampleRows: Int = 200

        public init() {}
    }

    /// Characters of `text` as the table will draw them: a wide (CJK, emoji) character counts twice.
    public static func displayLength(_ text: String) -> Int {
        var length = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x1F300...0x1FAFF, 0x20000...0x3FFFD:
                length += 2
            case 0x200B, 0x200D, 0xFE0F, 0x0300...0x036F:  // zero-width and combining marks
                break
            default:
                length += 1
            }
        }
        return length
    }

    /// A cell's text as the grid draws it: on one line, its line breaks as spaces (a row of the grid is one line high, and a
    /// cell that showed only its first line would hide the rest without a hint). `nil` = the text has no line break.
    public static func singleLine(_ text: String) -> String? {
        guard text.utf8.contains(where: { $0 == 0x0A || $0 == 0x0D }) else { return nil }
        return text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline).joined(separator: " ")
    }

    /// One width per column of `table` (`table.columnCount` of them). `showFormulas` measures the formulas that replace values.
    public static func columnWidths(for table: SheetTable, showFormulas: Bool = false, metrics: Metrics = Metrics()) -> [Double] {
        var longest = [Int](repeating: 0, count: table.columnCount)
        for row in 0..<min(table.rowCount, metrics.sampleRows) {
            for column in 0..<min(table.rows[row].count, table.columnCount) {
                // a multi-line cell is drawn on one line (`singleLine`), so all of it counts
                longest[column] = max(longest[column], displayLength(table.text(row: row, column: column, showFormulas: showFormulas)))
            }
        }
        return longest.map { min(metrics.maximum, max(metrics.minimum, Double($0) * metrics.characterWidth + metrics.padding)) }
    }

    /// The width of the row-number gutter for a table of `rowCount` rows: room for the biggest number.
    public static func gutterWidth(rowCount: Int, characterWidth: Double = 6.6, padding: Double = 14, minimum: Double = 28) -> Double {
        max(minimum, Double(String(max(1, rowCount)).count) * characterWidth + padding)
    }
}
