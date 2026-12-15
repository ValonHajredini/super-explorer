import Foundation

// The pure model of the spreadsheet preview (P5, Hap's E4.4): what a spreadsheet file becomes once it is read — a few
// sheets, each a table of display strings — plus the limits that keep a huge file cheap and the words that describe it.
// Nothing here touches AppKit; `Features/PreviewSheet` shows the result in an `NSTableView`.

/// The kinds of spreadsheet the preview knows by extension.
public enum SheetFormat: String, Sendable, CaseIterable {
    case csv, tsv
    /// Office Open XML (`.xlsx`, `.xlsm`, `.xltx`, `.xltm`): a ZIP of XML parts.
    case xlsx
    /// OpenDocument spreadsheet (`.ods`, `.ots`): a ZIP whose `content.xml` holds every table.
    case ods
    /// The old binary format (BIFF in an OLE container). Recognised, but not readable without a library: the pane says so.
    case xls

    public static func format(forExtension ext: String) -> SheetFormat? {
        switch ext.lowercased() {
        case "csv": .csv
        case "tsv", "tab": .tsv
        case "xlsx", "xlsm", "xltx", "xltm": .xlsx
        case "ods", "ots": .ods
        case "xls": .xls
        default: nil
        }
    }

    /// Plain text with one table and no sheet tabs.
    public var isPlainText: Bool { self == .csv || self == .tsv }
    /// Can this build draw it?
    public var isReadable: Bool { self != .xls }
}

/// What can go wrong reading a spreadsheet. Every case has plain words (`SheetText.message(for:)`); none is ever thrown at the user.
public enum SheetError: Error, Equatable, Sendable {
    /// The selection moved on: stop, nobody is waiting.
    case cancelled
    /// The file cannot be opened or read.
    case unreadable
    /// Not a spreadsheet, or a damaged one (a broken ZIP, malformed XML, a missing part).
    case damaged
    /// An Office file in the old encrypted container.
    case passwordProtected
    /// A size check refused it before it was inflated (a ZIP bomb, a part far bigger than any real spreadsheet).
    case tooLarge
    /// A format this build does not read (the old `.xls`).
    case unsupported
}

/// One cell as the table shows it.
public struct SheetCell: Sendable, Equatable {
    public var text: String
    /// A number or date: right-aligned, like Excel.
    public var isNumeric: Bool

    public init(text: String, isNumeric: Bool = false) {
        self.text = text
        self.isNumeric = isNumeric
    }

    public static let empty = SheetCell(text: "")
    public var isEmpty: Bool { text.isEmpty }
}

public struct SheetCellAddress: Sendable, Hashable {
    public var row: Int
    public var column: Int
    public init(row: Int, column: Int) {
        self.row = row
        self.column = column
    }
}

/// What a limit cut off.
public struct SheetTruncation: Sendable, Equatable, OptionSet {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    /// More rows (or cells) than the preview reads: the table ends where the limit did.
    public static let rows = SheetTruncation(rawValue: 1)
    /// More columns than the preview shows.
    public static let columns = SheetTruncation(rawValue: 2)
}

/// One sheet: rows of display text, plus the formulas of the cells that have one.
public struct SheetTable: Sendable {
    public var name: String
    /// Row-major; a row holds cells up to its last filled one (never trailing empties), so it can be shorter than `columnCount`.
    public var rows: [[SheetCell]]
    /// The widest row (at most `SheetLimits.maxColumns`).
    public var columnCount: Int
    /// The formula text (without the leading `=`) of the cells that have one. A formula cell's `rows` text is its cached value.
    public var formulas: [SheetCellAddress: String]
    public var truncation: SheetTruncation

    public init(
        name: String, rows: [[SheetCell]] = [], columnCount: Int = 0, formulas: [SheetCellAddress: String] = [:],
        truncation: SheetTruncation = []
    ) {
        self.name = name
        self.rows = rows
        self.columnCount = columnCount
        self.formulas = formulas
        self.truncation = truncation
    }

    public var rowCount: Int { rows.count }
    public var isEmpty: Bool { rows.isEmpty }
    public var hasFormulas: Bool { !formulas.isEmpty }

    /// The cell at `row`, `column`; `nil` when the row ends before it (an empty cell).
    public func cell(row: Int, column: Int) -> SheetCell? {
        guard rows.indices.contains(row), rows[row].indices.contains(column) else { return nil }
        return rows[row][column]
    }

    /// The text a cell shows: its cached value, or — in Formulas mode, for a cell that has one — `=formula`.
    public func text(row: Int, column: Int, showFormulas: Bool) -> String {
        if showFormulas, let formula = formulas[SheetCellAddress(row: row, column: column)] { return "=" + formula }
        return cell(row: row, column: column)?.text ?? ""
    }

    public func isNumeric(row: Int, column: Int, showFormulas: Bool) -> Bool {
        if showFormulas, formulas[SheetCellAddress(row: row, column: column)] != nil { return false }
        return cell(row: row, column: column)?.isNumeric ?? false
    }

    /// The first row reads as a header when it has something in it and every filled cell is plain text (no number, no formula).
    public var firstRowLooksLikeHeader: Bool {
        guard let first = rows.first else { return false }
        var filled = false
        for (column, cell) in first.enumerated() where !cell.isEmpty {
            if cell.isNumeric || formulas[SheetCellAddress(row: 0, column: column)] != nil { return false }
            filled = true
        }
        return filled
    }
}

/// How much of a file the preview reads. A 2 GB spreadsheet must never be read whole.
public struct SheetLimits: Sendable, Equatable {
    /// Cells per sheet — every cell a row stores, up to its last filled one, and every formula; the table ends at the end of
    /// the row that reaches it.
    public var maxCells: Int
    /// Cells of a whole document that is read in one pass (an .ods): the sheets after the one that reaches it show nothing
    /// and say so.
    public var maxWorkbookCells = 4_000_000
    public var maxRows = 1_048_576
    /// Columns drawn (an `NSTableView` column is a real object).
    public var maxColumns = 200
    /// A cell's text is cut here (Excel's own limit is 32,767), so one pathological cell cannot bloat the table.
    public var maxCellCharacters = 1_000
    /// Bytes read of a sheet's XML (inflated) or of a CSV file.
    public var maxSheetBytes = 50 * 1024 * 1024
    /// Bytes of the small parts (workbook, relationships, styles): anything bigger is refused, not read.
    public var maxPartBytes = 8 * 1024 * 1024
    /// Bytes of `sharedStrings.xml` read.
    public var maxSharedStringsBytes = 50 * 1024 * 1024

    public init(maxCells: Int) { self.maxCells = maxCells }

    /// XLSX / ODS: parsing XML costs, so 200,000 cells.
    public static let xml = SheetLimits(maxCells: 200_000)
    /// CSV / TSV: cheap to read, and a 100,000-row file should show all its rows.
    public static let text = SheetLimits(maxCells: 1_000_000)

    func clip(_ text: String) -> String { Self.cut(text, to: maxCellCharacters) }

    /// A sheet's name as a tab shows it: Excel allows 31 characters, a file can write megabytes.
    static func clipSheetName(_ name: String) -> String { cut(name, to: 100) }

    /// `text` in at most `characters` characters, "…" where it was cut. One character can be made of any number of combining
    /// marks (and drawing such a one holds the table for minutes), so the code points are bounded too.
    private static func cut(_ text: String, to characters: Int) -> String {
        // (a text of that many bytes or fewer has that many characters or fewer: most cells never count theirs)
        guard text.utf8.count > characters else { return text }
        let scalars = text.unicodeScalars
        var bounded = text
        if let end = scalars.index(scalars.startIndex, offsetBy: characters * 4, limitedBy: scalars.endIndex), end < scalars.endIndex {
            bounded = String(scalars[..<end])
        }
        if bounded.count > characters { return String(bounded.prefix(characters)) + "…" }
        return bounded.utf8.count < text.utf8.count ? bounded + "…" : text
    }
}

/// Spreadsheet column names: 0 → A, 25 → Z, 26 → AA, 701 → ZZ, 702 → AAA.
public enum SheetColumns {
    public static func letters(_ index: Int) -> String {
        var n = max(0, index) + 1
        var out: [UInt8] = []
        while n > 0 {
            let remainder = (n - 1) % 26
            out.append(UInt8(65 + remainder))
            n = (n - 1) / 26
        }
        return String(decoding: out.reversed(), as: UTF8.self)
    }

    /// `"B7"` → (row 6, column 1); `"AA1"` → (0, 26). `nil` when it is not a cell reference.
    public static func address(of reference: String) -> SheetCellAddress? {
        var column = 0
        var digits = 0
        var row = 0
        var sawLetter = false
        for byte in reference.utf8 {
            switch byte {
            case 65...90, 97...122:
                guard digits == 0 else { return nil }
                column = column * 26 + Int(byte & 0xDF) - 64
                sawLetter = true
                if column > 1_000_000 { return nil }
            case 48...57:
                guard sawLetter else { return nil }
                row = row * 10 + Int(byte) - 48
                digits += 1
                if row > 100_000_000 { return nil }
            case 36:  // $ of an absolute reference
                continue
            default: return nil
            }
        }
        guard sawLetter, digits > 0, row > 0 else { return nil }
        return SheetCellAddress(row: row - 1, column: column - 1)
    }
}

/// The words of the spreadsheet preview.
public enum SheetText {
    /// "7 rows × 4 columns".
    public static func dimensions(rows: Int, columns: Int) -> String {
        let r = rows == 1 ? String(localized: "1 row") : String(localized: "\(rows.formatted()) rows")
        let c = columns == 1 ? String(localized: "1 column") : String(localized: "\(columns.formatted()) columns")
        return "\(r) × \(c)"
    }

    /// "Showing the first 50,000 rows" / "… and 200 columns" — what the status line says when a limit cut the table.
    public static func truncated(rows: Int, columns: Int, cut: SheetTruncation) -> String {
        let r = rows.formatted(), c = columns.formatted()
        if cut.contains(.rows) && cut.contains(.columns) { return String(localized: "Showing the first \(r) rows and \(c) columns") }
        if cut.contains(.columns) { return String(localized: "Showing the first \(c) columns") }
        return String(localized: "Showing the first \(r) rows")
    }

    /// The status line under the table.
    public static func status(for table: SheetTable) -> String {
        if table.isEmpty {
            // nothing of it was read: the document's cell limit was reached in the sheets before it
            return table.truncation.contains(.rows) ? String(localized: "Too large to preview") : String(localized: "Empty sheet")
        }
        if !table.truncation.isEmpty {
            return truncated(rows: table.rowCount, columns: table.columnCount, cut: table.truncation)
        }
        return dimensions(rows: table.rowCount, columns: table.columnCount)
    }

    /// Plain words for what went wrong; shown in the middle of the preview area.
    public static func message(for error: SheetError) -> String {
        switch error {
        case .cancelled, .unreadable: String(localized: "This spreadsheet can’t be shown. It may be damaged or unreadable.")
        case .damaged: String(localized: "This spreadsheet can’t be shown. It may be damaged or in an unsupported format.")
        case .passwordProtected: String(localized: "This spreadsheet is protected with a password, so it can’t be shown.")
        case .tooLarge: String(localized: "This spreadsheet is too large to preview. Open it to see everything.")
        case .unsupported: String(localized: "Preview not available for this format.")
        }
    }
}
