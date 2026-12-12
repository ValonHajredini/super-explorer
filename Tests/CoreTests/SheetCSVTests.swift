import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Spreadsheet preview — CSV / TSV (RFC 4180, delimiter, encoding)")
struct SheetCSVTests {
    private func texts(_ table: SheetTable) -> [[String]] { table.rows.map { $0.map(\.text) } }

    private func parse(_ text: String, delimiter: Character? = nil, limits: SheetLimits = .text) throws -> SheetCSV.Parsed {
        try SheetCSV.parse(text: text, name: "t", delimiter: delimiter, limits: limits)
    }

    // MARK: RFC 4180

    @Test func plainRows() throws {
        let p = try parse("a,b,c\n1,2,3\n")
        #expect(texts(p.table) == [["a", "b", "c"], ["1", "2", "3"]])
        #expect(p.table.columnCount == 3)
        #expect(p.delimiter == ",")
    }

    @Test func quotedFieldsHoldDelimitersQuotesAndNewlines() throws {
        let p = try parse("name,note\n\"Smith, Jo\",\"says \"\"hi\"\"\"\n\"two\nlines\",plain\r\n")
        #expect(texts(p.table) == [["name", "note"], ["Smith, Jo", "says \"hi\""], ["two\nlines", "plain"]])
    }

    @Test func everyKindOfLineBreak() throws {
        #expect(texts(try parse("a,b\r\nc,d\r\n").table) == [["a", "b"], ["c", "d"]])
        #expect(texts(try parse("a,b\nc,d").table) == [["a", "b"], ["c", "d"]], "no newline at the end")
        #expect(texts(try parse("a,b\rc,d\r").table) == [["a", "b"], ["c", "d"]], "old Mac line breaks")
    }

    @Test func aTrailingNewlineIsNotARecordButABlankLineInTheMiddleIs() throws {
        #expect(try parse("a\nb\n").table.rowCount == 2)
        #expect(texts(try parse("a\n\nb\n").table) == [["a"], [], ["b"]])
    }

    @Test func raggedRowsAndTrailingEmptyFields() throws {
        let p = try parse("a,b,c\n1\n1,2,3,4\nx,,\n")
        #expect(texts(p.table) == [["a", "b", "c"], ["1"], ["1", "2", "3", "4"], ["x"]])
        #expect(p.table.columnCount == 4)
    }

    @Test func emptyFieldsInTheMiddleStay() throws {
        #expect(texts(try parse("a,,c\n,,\n,b,\n").table) == [["a", "", "c"], [], ["", "b"]])
    }

    @Test func anUnterminatedQuoteTakesTheRestAsOneField() throws {
        let p = try parse("a,\"never closed\nstill the same field")
        #expect(texts(p.table) == [["a", "never closed\nstill the same field"]])
    }

    @Test func textAfterAClosingQuoteIsKept() throws {
        #expect(texts(try parse("\"ab\"cd,e\n").table) == [["abcd", "e"]])
    }

    @Test func emptyAndWhitespaceOnlyFiles() throws {
        #expect(try parse("").table.isEmpty)
        #expect(try parse("\n\n").table.isEmpty, "no filled row")
    }

    // MARK: the delimiter

    @Test func detectsSemicolonsTabsAndPipes() throws {
        #expect(try parse("a;b;c\n1;2;3\n").delimiter == ";")
        #expect(try parse("a\tb\tc\n1\t2\t3\n").delimiter == "\t")
        #expect(try parse("a|b|c\n1|2|3\n").delimiter == "|")
    }

    @Test func aEuropeanExportWithDecimalCommasIsSemicolonSeparated() throws {
        let p = try parse("name;price;qty\nApfel;1,50;3\nBirne;2,25;10\n")
        #expect(p.delimiter == ";")
        #expect(texts(p.table)[1] == ["Apfel", "1,50", "3"])
    }

    @Test func aDelimiterInsideQuotesDoesNotCountForDetection() throws {
        let p = try parse("\"a;b;c;d\",x\n\"e;f;g;h\",y\n")
        #expect(p.delimiter == ",")
        #expect(texts(p.table) == [["a;b;c;d", "x"], ["e;f;g;h", "y"]])
    }

    @Test func aSingleColumnFileIsAComma() throws {
        let p = try parse("one\ntwo\nthree\n")
        #expect(p.table.columnCount == 1)
        #expect(texts(p.table) == [["one"], ["two"], ["three"]])
    }

    @Test func aTSVExtensionPinsTheTab() throws {
        #expect(texts(try parse("a,b\tc\n", delimiter: "\t").table) == [["a,b", "c"]])
    }

    @Test func excelsSepLineNamesTheDelimiterAndIsNotData() throws {
        let p = try parse("sep=;\na;b\n1;2\n")
        #expect(p.delimiter == ";")
        #expect(texts(p.table) == [["a", "b"], ["1", "2"]])
        #expect(try parse("sep=,\r\nx,y\r\n").delimiter == ",")
    }

    // MARK: cells

    @Test func numbersAreRightAligned() throws {
        let row = try parse("a,1,-2.5,\"1,5\",12%,1e5,1..2,N/A,,x1\n").table.rows[0]
        // "1,5" is quoted so it is one field: a decimal comma
        #expect(row.map(\.isNumeric) == [false, true, true, true, true, true, false, false, false, false])
    }

    @Test func aLongCellIsCut() throws {
        var limits = SheetLimits.text
        limits.maxCellCharacters = 10
        let p = try parse(String(repeating: "x", count: 50) + ",y\n", limits: limits)
        #expect(p.table.rows[0][0].text == String(repeating: "x", count: 10) + "…")
    }

    // MARK: limits

    @Test func theCellLimitEndsTheTableAndSaysSo() throws {
        let text = (0..<1000).map { "\($0),b,c" }.joined(separator: "\n") + "\n"
        let p = try parse(text, limits: SheetLimits(maxCells: 300))
        #expect(p.table.rowCount == 100)
        #expect(p.table.truncation == .rows)
    }

    @Test func aFileThatEndsExactlyAtTheLimitIsNotTruncated() throws {
        let text = (0..<100).map { "\($0),b,c" }.joined(separator: "\n") + "\n"
        #expect(try parse(text, limits: SheetLimits(maxCells: 300)).table.truncation.isEmpty)
    }

    @Test func extraColumnsAreDroppedAndSaid() throws {
        var limits = SheetLimits.text
        limits.maxColumns = 3
        let p = try parse("a,b,c,d,e\n1,2,3,4,5\n", limits: limits)
        #expect(texts(p.table) == [["a", "b", "c"], ["1", "2", "3"]])
        #expect(p.table.columnCount == 3)
        #expect(p.table.truncation == .columns)
    }

    @Test func aCutInputDropsItsLastRecordAndSaysSo() throws {
        let p = try SheetCSV.parse(text: "a,b\n1,2\n3,\"cut mid-fi", name: "t", inputTruncated: true)
        #expect(texts(p.table) == [["a", "b"], ["1", "2"]])
        #expect(p.table.truncation == .rows)
    }

    @Test func cancellingStopsTheParse() throws {
        let text = (0..<20_000).map { "\($0),b" }.joined(separator: "\n")
        #expect(throws: SheetError.cancelled) {
            _ = try SheetCSV.parse(text: text, name: "t", cancel: SheetCancel { true })
        }
    }

    // MARK: header

    @Test func theFirstRowIsAHeaderWhenItIsAllText() throws {
        #expect(try parse("name,qty\nApfel,3\n").table.firstRowLooksLikeHeader)
        #expect(!(try parse("1,2\n3,4\n").table.firstRowLooksLikeHeader))
        #expect(!(try parse("name,3\nApfel,3\n").table.firstRowLooksLikeHeader), "a number in the first row: data")
        #expect(!(try parse("").table.firstRowLooksLikeHeader))
    }

    // MARK: performance

    @Test func columnsFitTheirTextWithinBoundsAndAMultiLineCellIsDrawnOnOneLine() throws {
        #expect(SheetLayout.singleLine("two\nlines") == "two lines" && SheetLayout.singleLine("a\r\nb\n\nc\n") == "a b c")
        #expect(SheetLayout.singleLine("no break") == nil)
        let p = try parse("id,note,long\n1,\"two\nlines\",\(String(repeating: "x", count: 300))\n")
        let widths = SheetLayout.columnWidths(for: p.table)
        let metrics = SheetLayout.Metrics()
        #expect(widths.count == 3)
        #expect(widths[0] == metrics.minimum, "a short column keeps the minimum")
        #expect(widths[1] == 9 * metrics.characterWidth + metrics.padding, "both lines of the cell count: it is drawn as “two lines”")
        #expect(widths[2] == metrics.maximum, "one long cell never takes the pane")
        #expect(SheetLayout.displayLength("日本") == 4 && SheetLayout.displayLength("e\u{301}") == 1)
        #expect(SheetLayout.gutterWidth(rowCount: 100_001) > SheetLayout.gutterWidth(rowCount: 99))
    }

    @Test func aHundredThousandRowsParseWithinABudget() throws {
        var text = "id,name,amount,note\n"
        text.reserveCapacity(100_000 * 40)
        for i in 0..<100_000 { text += "\(i),name \(i),\(i % 977).5,\"row \(i), with comma\"\n" }
        let start = ContinuousClock.now
        let p = try parse(text)
        let elapsed = ContinuousClock.now - start
        #expect(p.table.rowCount == 100_001)
        #expect(p.table.truncation.isEmpty)
        #expect(texts(p.table)[100_000] == ["99999", "name 99999", "\(99999 % 977).5", "row 99999, with comma"])
        #expect(elapsed < .seconds(5), "took \(elapsed)")
    }
}

@Suite("Spreadsheet preview — reading text files (encodings)")
struct SheetTextDecodingTests {
    private func decode(_ bytes: [UInt8], truncated: Bool = false) -> SheetTextDecoding.Decoded {
        SheetTextDecoding.decode(Data(bytes), truncated: truncated)
    }

    @Test func utf8WithAndWithoutABOM() {
        let plain = decode(Array("Café,Äpfel\n".utf8))
        #expect(plain.text == "Café,Äpfel\n")
        #expect(plain.encoding == .utf8 && !plain.hadBOM)
        let bom = decode([0xEF, 0xBB, 0xBF] + Array("a,b\n".utf8))
        #expect(bom.text == "a,b\n", "the BOM is not part of the first cell")
        #expect(bom.encoding == .utf8 && bom.hadBOM)
    }

    @Test func utf16WithABOMInBothByteOrders() {
        let le = decode([0xFF, 0xFE] + Array("a,é\n".utf16).flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        #expect(le.text == "a,é\n" && le.encoding == .utf16LittleEndian)
        let be = decode([0xFE, 0xFF] + Array("a,é\n".utf16).flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
        #expect(be.text == "a,é\n" && be.encoding == .utf16BigEndian)
    }

    @Test func utf16WithoutABOMIsRecognisedByItsZeroBytes() {
        let bytes = Array("name,qty\nApfel,3\n".utf16).flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
        let decoded = decode(bytes)
        #expect(decoded.text == "name,qty\nApfel,3\n")
        #expect(decoded.encoding == .utf16LittleEndian && !decoded.hadBOM)
    }

    @Test func aLegacyExportFallsBackToWindows1252() {
        // "Café;3" with é as a single byte 0xE9 and "€" as 0x80 (Windows-1252)
        let decoded = decode([0x43, 0x61, 0x66, 0xE9, 0x3B, 0x80, 0x0A])
        #expect(decoded.text == "Café;€\n")
        #expect(decoded.encoding == .windows1252)
    }

    @Test func aCutInTheMiddleOfACharacterIsStillUTF8() {
        var bytes = Array("Äpfel".utf8)  // Ä = C3 84
        bytes.append(contentsOf: Array("é".utf8).prefix(1))  // the first byte of a two-byte character, cut
        let decoded = decode(bytes, truncated: true)
        #expect(decoded.encoding == .utf8)
        #expect(decoded.text == "Äpfel")
        // not cut: the same bytes are not valid UTF-8, so they fall back
        #expect(decode(bytes, truncated: false).encoding != .utf8)
    }

    @Test func emptyDataIsEmptyText() {
        #expect(decode([]).text == "")
    }
}
