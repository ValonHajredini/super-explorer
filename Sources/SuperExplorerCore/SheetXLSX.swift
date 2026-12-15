import Foundation

// .xlsx (Office Open XML) read by hand: a ZIP of `xl/workbook.xml` (sheet names, date system), `xl/_rels/workbook.xml.rels`
// (which part is which sheet), `xl/sharedStrings.xml`, `xl/styles.xml` (number formats) and `xl/worksheets/sheetN.xml`.
// A formula cell shows its CACHED value (`<v>`); nothing is ever evaluated. A workbook opens by reading only the small parts;
// a sheet is parsed when it is asked for.

struct XLSXSheetRef: Sendable {
    var name: String
    var path: String
    var hidden: Bool
}

/// What `xl/workbook.xml` and its relationships say.
struct XLSXLayout: Sendable {
    var sheets: [XLSXSheetRef]
    var date1904: Bool
    var sharedStringsPath: String?
    var stylesPath: String?
}

enum SheetXLSX {
    // MARK: layout

    static func layout(of zip: SheetZipArchive, limits: SheetLimits, cancel: SheetCancel) throws -> XLSXLayout {
        guard zip.contains("[Content_Types].xml") || zip.contains("xl/workbook.xml") else { throw SheetError.damaged }
        if zip.contains("EncryptedPackage") { throw SheetError.passwordProtected }
        let workbookPath = try officeDocumentPath(in: zip, limits: limits, cancel: cancel) ?? "xl/workbook.xml"
        guard zip.contains(workbookPath) else { throw SheetError.damaged }
        let workbook = WorkbookHandler(cancel: cancel)
        try SheetXML.parse(try zip.part(named: workbookPath, maxBytes: limits.maxPartBytes, allowPartial: false, cancel: cancel).data, with: workbook)

        let folder = directory(of: workbookPath)
        let relsPath = folder + (folder.isEmpty ? "" : "/") + "_rels/" + fileName(of: workbookPath) + ".rels"
        var relationships: [String: Relationship] = [:]
        if zip.contains(relsPath) {
            let rels = RelationshipsHandler(cancel: cancel)
            try SheetXML.parse(try zip.part(named: relsPath, maxBytes: limits.maxPartBytes, allowPartial: false, cancel: cancel).data, with: rels)
            relationships = rels.relationships
        }

        var sheets: [XLSXSheetRef] = []
        for (index, sheet) in workbook.sheets.enumerated() {
            let target = sheet.relationshipID.flatMap { relationships[$0]?.target }
            // a workbook with no relationships part names its sheets sheet1.xml, sheet2.xml… in order
            let path = target.map { resolve($0, from: folder) } ?? "\(folder)/worksheets/sheet\(index + 1).xml"
            sheets.append(XLSXSheetRef(name: sheet.name, path: path, hidden: sheet.hidden))
        }
        guard !sheets.isEmpty else { throw SheetError.damaged }

        func part(ofType suffix: String) -> String? {
            relationships.values.first { $0.type.hasSuffix(suffix) }.map { resolve($0.target, from: folder) }
        }
        return XLSXLayout(
            sheets: sheets, date1904: workbook.date1904,
            sharedStringsPath: part(ofType: "/sharedStrings") ?? (zip.contains("xl/sharedStrings.xml") ? "xl/sharedStrings.xml" : nil),
            stylesPath: part(ofType: "/styles") ?? (zip.contains("xl/styles.xml") ? "xl/styles.xml" : nil))
    }

    /// The part `_rels/.rels` names as the office document.
    private static func officeDocumentPath(in zip: SheetZipArchive, limits: SheetLimits, cancel: SheetCancel) throws -> String? {
        guard zip.contains("_rels/.rels") else { return nil }
        let rels = RelationshipsHandler(cancel: cancel)
        try SheetXML.parse(try zip.part(named: "_rels/.rels", maxBytes: limits.maxPartBytes, allowPartial: false, cancel: cancel).data, with: rels)
        guard let target = rels.relationships.values.first(where: { $0.type.hasSuffix("/officeDocument") })?.target else { return nil }
        return resolve(target, from: "")
    }

    static func directory(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    static func fileName(of path: String) -> String {
        path.lastIndex(of: "/").map { String(path[path.index(after: $0)...]) } ?? path
    }

    /// A relationship target against the folder of the part that has it: `worksheets/sheet1.xml`, `/xl/worksheets/sheet1.xml`,
    /// `../x/y.xml`.
    static func resolve(_ target: String, from folder: String) -> String {
        var parts: [Substring] = target.hasPrefix("/") ? [] : folder.split(separator: "/")
        for piece in target.split(separator: "/") {
            switch piece {
            case ".", "": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(piece)
            }
        }
        return parts.joined(separator: "/")
    }

    // MARK: shared strings and styles

    static func sharedStrings(in zip: SheetZipArchive, layout: XLSXLayout, limits: SheetLimits, cancel: SheetCancel) throws -> [String] {
        guard let path = layout.sharedStringsPath, zip.contains(path) else { return [] }
        let part = try zip.part(named: path, maxBytes: limits.maxSharedStringsBytes, allowPartial: true, cancel: cancel)
        let handler = SharedStringsHandler(limits: limits, cancel: cancel)
        try SheetXML.parse(part.data, with: handler, partial: !part.complete)
        return handler.strings
    }

    static func styles(in zip: SheetZipArchive, layout: XLSXLayout, limits: SheetLimits, cancel: SheetCancel) throws -> XLSXStyles {
        guard let path = layout.stylesPath, zip.contains(path) else { return XLSXStyles(cellFormatIDs: [], customCodes: [:]) }
        let part = try zip.part(named: path, maxBytes: limits.maxPartBytes, allowPartial: true, cancel: cancel)
        let handler = StylesHandler(cancel: cancel)
        // a damaged styles part only costs the number formats (the numbers show as General) — a hostile one refuses the workbook
        switch SheetXML.prolog(of: part.data) {
        case .doctype, .foreignEncoding: throw SheetError.damaged
        case .unreadable: return XLSXStyles(cellFormatIDs: [], customCodes: [:])
        case .element: break
        }
        do { try SheetXML.parse(part.data, with: handler, partial: true) } catch SheetError.cancelled { throw SheetError.cancelled } catch {
            if handler.hostile { throw SheetError.damaged }
        }
        return XLSXStyles(cellFormatIDs: handler.cellFormatIDs, customCodes: handler.customCodes)
    }

    // MARK: a sheet

    static func table(
        named name: String, in zip: SheetZipArchive, path: String, layout: XLSXLayout, strings: [String], formats: XLSXFormats,
        limits: SheetLimits, cancel: SheetCancel
    ) throws -> SheetTable {
        guard zip.contains(path) else { throw SheetError.damaged }
        let part = try zip.part(named: path, maxBytes: limits.maxSheetBytes, allowPartial: true, cancel: cancel)
        let handler = SheetDataHandler(name: name, strings: strings, formats: formats, limits: limits, cancel: cancel)
        try SheetXML.parse(part.data, with: handler, partial: !part.complete)
        handler.finish()
        var table = handler.table
        if !part.complete { table.truncation.insert(.rows) }
        return table
    }
}

// MARK: styles → formats

/// `cellXfs` (the number format id of each style) and the workbook's own format codes.
struct XLSXStyles: Sendable {
    var cellFormatIDs: [Int]
    var customCodes: [Int: String]
}

/// The formats of a workbook, made on demand, and the formatter that uses them. Per read; not shared.
final class XLSXFormats {
    private let styles: XLSXStyles
    /// By number-format id, not by style: a file can write 65,000 styles that all name one long code, and each code is
    /// worth reading once.
    private(set) var cache: [Int: SheetNumberFormat?] = [:]
    let formatter: SheetValueFormatter

    init(styles: XLSXStyles, date1904: Bool, locale: Locale = .current) {
        self.styles = styles
        formatter = SheetValueFormatter(date1904: date1904, locale: locale)
    }

    func format(forStyle style: Int) -> SheetNumberFormat? {
        guard styles.cellFormatIDs.indices.contains(style) else { return nil }
        let id = styles.cellFormatIDs[style]
        if let cached = cache[id] { return cached }
        let result = styles.customCodes[id].map { SheetNumberFormat(code: $0) } ?? SheetNumberFormat.builtin(id: id)
        cache.updateValue(result, forKey: id)
        return result
    }
}

// MARK: XML handlers

private struct Relationship {
    var target: String
    var type: String
}

private final class RelationshipsHandler: SheetXMLHandler {
    var relationships: [String: Relationship] = [:]

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
        guard elementName == "Relationship", let id = attributes["Id"], let target = attributes["Target"] else { return }
        if attributes["TargetMode"] == "External" { return }  // never followed
        relationships[id] = Relationship(target: target, type: attributes["Type"] ?? "")
    }
}

private final class WorkbookHandler: SheetXMLHandler {
    struct Sheet {
        var name: String
        var relationshipID: String?
        var hidden: Bool
    }
    var sheets: [Sheet] = []
    var date1904 = false

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
        switch elementName {
        case "workbookPr":
            if let value = attributes["date1904"] { date1904 = value == "1" || value == "true" }
        case "sheet":
            guard sheets.count < 512 else { return }
            let state = attributes["state"] ?? "visible"
            let name = SheetLimits.clipSheetName(attributes["name"] ?? "Sheet\(sheets.count + 1)")
            sheets.append(Sheet(name: name, relationshipID: SheetXML.attribute(attributes, local: "id"), hidden: state != "visible"))
        default: break
        }
    }
}

private final class StylesHandler: SheetXMLHandler {
    var customCodes: [Int: String] = [:]
    var cellFormatIDs: [Int] = []
    static let maxCodeBytes = 1024
    static let maxCustomCodes = 1000
    static let maxCellFormats = 65_536
    private var inCellXfs = false

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
        tick(parser)
        switch elementName {
        case "numFmt":
            // Excel's own limits and a little more: a code is at most 255 characters and a workbook has a few hundred of them.
            // A longer code is not a format (the cell shows its plain number); every code costs a formatter when it is used.
            guard let id = attributes["numFmtId"].flatMap({ Int($0) }), let code = attributes["formatCode"] else { break }
            if code.utf8.count <= Self.maxCodeBytes, customCodes.count < Self.maxCustomCodes || customCodes[id] != nil { customCodes[id] = code }
        case "cellXfs":
            inCellXfs = true
        case "xf":
            if inCellXfs, cellFormatIDs.count < Self.maxCellFormats { cellFormatIDs.append(attributes["numFmtId"].flatMap { Int($0) } ?? 0) }
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "cellXfs" { inCellXfs = false }
    }
}

private final class SharedStringsHandler: SheetXMLHandler {
    var strings: [String] = []
    private let limits: SheetLimits
    private var current = ""
    private var inItem = false
    private var inText = false
    /// Depth inside a phonetic run (`rPh`, Japanese readings): its `<t>` is not part of the string.
    private var phoneticDepth = 0

    init(limits: SheetLimits, cancel: SheetCancel) {
        self.limits = limits
        super.init(cancel: cancel)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
        tick(parser)
        switch elementName {
        case "si":
            inItem = true
            current = ""
        case "rPh": phoneticDepth += 1
        case "t": inText = inItem && phoneticDepth == 0
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText, current.utf8.count < limits.maxCellCharacters * 4 { current += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch elementName {
        case "t": inText = false
        case "rPh": phoneticDepth = max(0, phoneticDepth - 1)
        case "si":
            inItem = false
            strings.append(limits.clip(current))
        default: break
        }
    }
}

/// One `<worksheet>`: rows of `<c>` cells.
private final class SheetDataHandler: SheetXMLHandler {
    let strings: [String]
    let formats: XLSXFormats
    let limits: SheetLimits
    var table: SheetTable

    private var rows: [[SheetCell]] = []
    private var row: [SheetCell] = []
    private var rowIndex = -1
    private var inRow = false
    private var cellCount = 0
    private var widest = 0
    private var lastFormulaRow = -1

    // the cell being read
    private var inCell = false
    private var column = 0
    private var nextColumn = 0
    private var cellType = ""
    private var styleIndex = 0
    private var value = ""
    private var inlineText = ""
    private var formulaText = ""
    private var formulaAttributes: [String: String] = [:]
    private var capturing: Capture?
    private var inInlineString = false
    private var inPhonetic = 0
    private var rowFormulas: [SheetCellAddress: String] = [:]
    private var sharedFormulas: [String: (formula: String, row: Int, column: Int)] = [:]

    private enum Capture { case value, formula, inline }

    init(name: String, strings: [String], formats: XLSXFormats, limits: SheetLimits, cancel: SheetCancel) {
        self.strings = strings
        self.formats = formats
        self.limits = limits
        table = SheetTable(name: name)
        super.init(cancel: cancel)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
        tick(parser)
        switch elementName {
        case "row":
            if let r = attributes["r"].flatMap({ Int($0) }), r >= 1 { rowIndex = r - 1 } else { rowIndex += 1 }
            if rowIndex >= limits.maxRows {
                table.truncation.insert(.rows)
                stop(parser)
                return
            }
            inRow = true
            row = []
            nextColumn = 0
        case "c" where inRow:
            inCell = true
            if let address = attributes["r"].flatMap({ SheetColumns.address(of: $0) }) { column = address.column } else { column = nextColumn }
            nextColumn = column + 1
            cellType = attributes["t"] ?? "n"
            styleIndex = attributes["s"].flatMap { Int($0) } ?? 0
            value = ""
            inlineText = ""
            formulaText = ""
            formulaAttributes = [:]
        case "v" where inCell: capturing = .value
        case "f" where inCell:
            capturing = .formula
            formulaAttributes = attributes
        case "is" where inCell: inInlineString = true
        case "rPh" where inInlineString: inPhonetic += 1
        case "t" where inInlineString && inPhonetic == 0: capturing = .inline
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        switch capturing {
        case .value: if value.utf8.count < limits.maxCellCharacters * 4 { value += string }
        case .formula: if formulaText.utf8.count < limits.maxCellCharacters * 4 { formulaText += string }
        case .inline: if inlineText.utf8.count < limits.maxCellCharacters * 4 { inlineText += string }
        case nil: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch elementName {
        case "v", "f", "t": capturing = nil
        case "rPh": inPhonetic = max(0, inPhonetic - 1)
        case "is": inInlineString = false
        case "c" where inCell:
            inCell = false
            finishCell()
        case "row" where inRow:
            inRow = false
            finishRow(parser)
        default: break
        }
    }

    private func finishCell() {
        guard column < limits.maxColumns else {
            table.truncation.insert(.columns)
            return
        }
        let (text, numeric) = display()
        let formula = formulaForCell()
        guard !text.isEmpty || formula != nil else { return }
        while row.count < column { row.append(.empty) }
        let cell = SheetCell(text: limits.clip(text), isNumeric: numeric)
        if row.count == column { row.append(cell) } else { row[column] = cell }
        if let formula { rowFormulas[SheetCellAddress(row: rowIndex, column: column)] = limits.clip(formula) }
    }

    private func finishRow(_ parser: XMLParser) {
        while let last = row.last, last.isEmpty { row.removeLast() }
        while rows.count < rowIndex { rows.append([]) }
        if rows.count == rowIndex { rows.append(row) } else if rowIndex >= 0, rowIndex < rows.count { rows[rowIndex] = row }
        widest = max(widest, row.count)
        // what the row costs is what it stores: its cells up to the last filled one (the empty ones before a value in column
        // GR are 199 cells of memory) and every formula past them — so neither a sparse sheet nor one made of formulas with no
        // cached value gets past the limit
        cellCount += row.count
        if !rowFormulas.isEmpty {
            // a formula with no cached value is an empty cell, but its column is part of the sheet (the Formulas view shows it)
            for address in rowFormulas.keys {
                widest = max(widest, address.column + 1)
                if address.column >= row.count { cellCount += 1 }
            }
            lastFormulaRow = max(lastFormulaRow, rowIndex)
            table.formulas.merge(rowFormulas) { _, new in new }
            rowFormulas.removeAll(keepingCapacity: true)
        }
        row = []
        if cellCount >= limits.maxCells {
            table.truncation.insert(.rows)
            stop(parser)
        }
    }

    /// The text of the cell and whether it is a number (right-aligned).
    private func display() -> (String, Bool) {
        switch cellType {
        case "s":
            guard let index = Int(value.trimmingCharacters(in: .whitespacesAndNewlines)), strings.indices.contains(index) else { return ("", false) }
            return (strings[index], false)
        case "inlineStr": return (inlineText, false)
        case "str": return (value, false)
        case "b": return (value == "1" ? "TRUE" : value.isEmpty ? "" : "FALSE", false)
        case "e": return (value, false)
        case "d": return (isoDate(value), true)
        default:  // n
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return ("", false) }
            guard let number = Double(trimmed) else { return (trimmed, false) }
            return (formats.formatter.string(for: number, format: formats.format(forStyle: styleIndex)), true)
        }
    }

    private func isoDate(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let date = try? Date(trimmed, strategy: .iso8601) else { return trimmed }
        return date.formatted(.dateTime.year().month().day().locale(.current))
    }

    /// The formula text of this cell, with a shared formula's dependents moved to their own place.
    private func formulaForCell() -> String? {
        let kind = formulaAttributes["t"]
        let text = formulaText.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == "shared", let si = formulaAttributes["si"] {
            if !text.isEmpty {
                // kept as short as it is shown: every cell that shares it moves the whole of what is kept here
                sharedFormulas[si] = (limits.clip(text), rowIndex, column)
                return text
            }
            guard let master = sharedFormulas[si] else { return nil }
            return SheetFormulaShift.shift(master.formula, rows: rowIndex - master.row, columns: column - master.column)
        }
        return text.isEmpty ? nil : text
    }

    /// Called once the parse is over, whichever way it ended: the rows collected become the table.
    func finish() {
        // blank rows at the end are not part of the sheet — but a row of formulas with no cached value is (the Formulas view shows it)
        while rows.count > lastFormulaRow + 1, let last = rows.last, last.isEmpty { rows.removeLast() }
        table.rows = rows
        table.columnCount = min(widest, limits.maxColumns)
    }
}
