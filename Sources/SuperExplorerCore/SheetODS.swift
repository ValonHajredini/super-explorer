import Foundation

// .ods (OpenDocument spreadsheet): a ZIP whose `content.xml` holds every table. Cells carry their DISPLAYED text in `<text:p>`
// (the file stores the formatted result), so a number shows as the spreadsheet formatted it; `table:formula` is the formula
// for the Formulas view. One pass over `content.xml` reads all the tables, each cut at the cell limit.

enum SheetODS {
    static let maxTables = 100

    static func tables(in zip: SheetZipArchive, limits: SheetLimits, cancel: SheetCancel) throws -> [SheetTable] {
        guard zip.contains("content.xml") else { throw SheetError.damaged }
        if try isEncrypted(zip, limits: limits, cancel: cancel) { throw SheetError.passwordProtected }
        let part = try zip.part(named: "content.xml", maxBytes: limits.maxSheetBytes, allowPartial: true, cancel: cancel)
        let handler = ContentHandler(limits: limits, cancel: cancel)
        try SheetXML.parse(part.data, with: handler, partial: !part.complete)
        handler.finish(cut: !part.complete)
        guard !handler.tables.isEmpty else { throw SheetError.damaged }
        return handler.tables
    }

    /// A document saved with a password keeps its ZIP readable and encrypts the parts: the manifest says so per file
    /// (`<manifest:encryption-data>`), and `content.xml` is then bytes no XML parser can read.
    private static func isEncrypted(_ zip: SheetZipArchive, limits: SheetLimits, cancel: SheetCancel) throws -> Bool {
        guard zip.contains("META-INF/manifest.xml") else { return false }
        // a manifest too big to be one, or one that cannot be read, says nothing: content.xml decides
        guard let manifest = try? zip.part(named: "META-INF/manifest.xml", maxBytes: limits.maxPartBytes, allowPartial: true, cancel: cancel) else {
            if cancel() { throw SheetError.cancelled }
            return false
        }
        return manifest.data.range(of: Data("encryption-data".utf8)) != nil
    }

    /// The formula as the user would type it: `of:=SUM([.A1:.A2])` → `SUM(A1:A2)`.
    static func displayFormula(_ raw: String) -> String {
        var text = raw
        if let colon = text.firstIndex(of: ":"), text[..<colon].allSatisfy({ $0.isLetter }), text.index(after: colon) < text.endIndex {
            text = String(text[text.index(after: colon)...])  // the namespace: "of:", "oooc:"
        }
        if text.hasPrefix("=") { text.removeFirst() }
        return text.replacingOccurrences(of: "[.", with: "").replacingOccurrences(of: ":.", with: ":").replacingOccurrences(of: "]", with: "")
    }
}

private final class ContentHandler: SheetXMLHandler {
    var tables: [SheetTable] = []
    private let limits: SheetLimits

    // the table being read
    private var current: SheetTable?
    private var rows: [[SheetCell]] = []
    private var widest = 0
    private var cellCount = 0
    /// The cells of the tables before this one: the document is read in one pass and all of it is kept.
    private var cellsBefore = 0
    private var lastFormulaRow = -1
    private var pendingEmptyRows = 0
    private var tableDone = false
    private var tableDepth = 0

    // the row being read
    private var row: [SheetCell] = []
    private var rowRepeat = 1
    private var rowFormulas: [Int: String] = [:]  // column → formula
    private var inRow = false

    // the cell being read
    private var inCell = false
    private var cellRepeat = 1
    private var valueType = ""
    private var valueAttribute = ""
    private var formula: String?
    private var paragraphs: [String] = []
    private var inParagraph = false
    private var annotationDepth = 0
    private var column = 0

    init(limits: SheetLimits, cancel: SheetCancel) {
        self.limits = limits
        super.init(cancel: cancel)
    }

    func finish(cut: Bool) {
        if current != nil { closeTable() }
        if cut, var last = tables.popLast() {
            last.truncation.insert(.rows)
            tables.append(last)
        }
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
        tick(parser)
        switch elementName {
        case "table":
            tableDepth += 1
            guard tableDepth == 1 else { return }  // a table inside a cell is not a sheet
            if current != nil { closeTable() }
            guard tables.count < Self.tableCap else {
                stop(parser)
                return
            }
            current = SheetTable(name: SheetLimits.clipSheetName(SheetXML.attribute(attributes, local: "name") ?? "Sheet\(tables.count + 1)"))
            rows = []
            widest = 0
            cellCount = 0
            lastFormulaRow = -1
            pendingEmptyRows = 0
            tableDone = false
            // the document's own limit was reached: this sheet has its tab and says it is too large
            if cellsBefore >= limits.maxWorkbookCells { markRowsCut(parser) }
        case "table-row" where tableDepth == 1 && !tableDone:
            inRow = true
            row = []
            column = 0
            rowFormulas = [:]
            rowRepeat = Self.repeatCount(attributes, "number-rows-repeated")
        case "table-cell", "covered-table-cell":
            guard inRow, tableDepth == 1 else { return }
            inCell = true
            cellRepeat = Self.repeatCount(attributes, "number-columns-repeated")
            valueType = SheetXML.attribute(attributes, local: "value-type") ?? ""
            valueAttribute = ""
            switch valueType {
            case "float", "percentage", "currency": valueAttribute = SheetXML.attribute(attributes, local: "value") ?? ""
            case "date": valueAttribute = SheetXML.attribute(attributes, local: "date-value") ?? ""
            case "time": valueAttribute = SheetXML.attribute(attributes, local: "time-value") ?? ""
            case "boolean": valueAttribute = SheetXML.attribute(attributes, local: "boolean-value") ?? ""
            case "string": valueAttribute = SheetXML.attribute(attributes, local: "string-value") ?? ""
            default: break
            }
            formula = SheetXML.attribute(attributes, local: "formula").map(SheetODS.displayFormula)
            paragraphs = []
        case "annotation": annotationDepth += 1
        case "p" where inCell && annotationDepth == 0:
            inParagraph = true
            paragraphs.append("")
        case "s" where inParagraph:
            let count = min(SheetXML.attribute(attributes, local: "c").flatMap { Int($0) } ?? 1, 64)
            appendToParagraph(String(repeating: " ", count: max(1, count)))
        case "tab" where inParagraph: appendToParagraph("\t")
        case "line-break" where inParagraph: appendToParagraph("\n")
        default: break
        }
    }

    static let tableCap = SheetODS.maxTables

    /// A `number-…-repeated` attribute, kept between 1 and a little over a sheet's real size (1,048,576 rows): a file can write
    /// any number there, and the sums of these must never overflow.
    private static func repeatCount(_ attributes: [String: String], _ name: String) -> Int {
        min(max(SheetXML.attribute(attributes, local: name).flatMap { Int($0) } ?? 1, 1), 1 << 21)
    }

    private func appendToParagraph(_ text: String) {
        guard !paragraphs.isEmpty, paragraphs[paragraphs.count - 1].utf8.count < limits.maxCellCharacters * 4 else { return }
        paragraphs[paragraphs.count - 1] += text
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inParagraph, annotationDepth == 0 { appendToParagraph(string) }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch elementName {
        case "p": inParagraph = false
        case "annotation": annotationDepth = max(0, annotationDepth - 1)
        case "table-cell", "covered-table-cell":
            guard inCell else { return }
            inCell = false
            finishCell()
        case "table-row" where inRow:
            inRow = false
            finishRow(parser)
        case "table":
            tableDepth = max(0, tableDepth - 1)
        default: break
        }
    }

    private func finishCell() {
        let text = limits.clip(paragraphs.isEmpty ? displayFromValue() : paragraphs.joined(separator: "\n"))
        let numeric = ["float", "percentage", "currency", "date", "time"].contains(valueType)
        let repeatCount = max(1, min(cellRepeat, limits.maxColumns))
        if text.isEmpty, formula == nil {
            column += max(1, cellRepeat)  // empty cells (a whole row's tail is "repeated 16384 times"): just a gap
            return
        }
        for _ in 0..<repeatCount {
            guard column < limits.maxColumns else {
                current?.truncation.insert(.columns)
                break
            }
            while row.count < column { row.append(.empty) }
            row.append(SheetCell(text: text, isNumeric: numeric))
            if let formula { rowFormulas[column] = limits.clip(formula) }
            column += 1
        }
        if cellRepeat > repeatCount { column += cellRepeat - repeatCount }
    }

    /// A cell with no `<text:p>` shows its stored value.
    private func displayFromValue() -> String { valueAttribute }

    private func finishRow(_ parser: XMLParser) {
        while let last = row.last, last.isEmpty { row.removeLast() }
        guard !tableDone else { return }
        if row.isEmpty, rowFormulas.isEmpty {
            pendingEmptyRows += max(1, rowRepeat)  // blank rows only count once something follows them
            return
        }
        let repeatCount = max(1, min(rowRepeat, 1000))  // a repeated filled row is repeated, with a bound
        // what the row costs is what it stores: its cells up to the last filled one (the empty ones before it too) and every
        // formula past them — a sheet of formulas with no cached value, repeated a thousand times, must reach the limit too
        let stored = row.count + rowFormulas.keys.count { $0 >= row.count }
        for _ in 0..<repeatCount {
            if rows.count + pendingEmptyRows >= limits.maxRows {
                markRowsCut(parser)
                return
            }
            if pendingEmptyRows > 0 {
                rows.append(contentsOf: [[SheetCell]](repeating: [], count: min(pendingEmptyRows, limits.maxRows - rows.count)))
                pendingEmptyRows = 0
            }
            let index = rows.count
            rows.append(row)
            widest = max(widest, row.count)
            for (formulaColumn, formula) in rowFormulas {
                current?.formulas[SheetCellAddress(row: index, column: formulaColumn)] = formula
                widest = max(widest, formulaColumn + 1)  // a formula with no value yet is still a column of the sheet
            }
            if !rowFormulas.isEmpty { lastFormulaRow = index }
            cellCount += stored
            if cellCount >= limits.maxCells || cellsBefore + cellCount >= limits.maxWorkbookCells {
                markRowsCut(parser)
                return
            }
        }
    }

    /// The table stops here; the rest of this sheet is skipped (the next `<table:table>` starts the next one).
    private func markRowsCut(_ parser: XMLParser) {
        current?.truncation.insert(.rows)
        tableDone = true
    }

    private func closeTable() {
        guard var table = current else { return }
        // blank rows at the end are not part of the sheet — but a row of formulas with no cached value is
        while rows.count > lastFormulaRow + 1, let last = rows.last, last.isEmpty { rows.removeLast() }
        cellsBefore += max(cellCount, rows.count)  // a blank row kept before a value is memory too
        table.rows = rows
        table.columnCount = min(widest, limits.maxColumns)
        tables.append(table)
        current = nil
        rows = []
    }
}
