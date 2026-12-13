import Darwin
import Foundation
import Testing

@testable import SuperExplorerCore

/// What the review of P5 found: files that are small and cost a lot, files that hide what they are, and paths that are not files.
@Suite("Spreadsheet preview — hostile and odd files")
struct SheetHostileTests {
    // MARK: the cell limit counts what is kept

    private static func ods(_ tables: [(name: String, rows: String)], at url: URL) throws -> URL {
        let body = tables.map { "<table:table table:name=\"\($0.name)\">\($0.rows)</table:table>" }.joined()
        let content =
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?><office:document-content xmlns:office=\"urn:oasis:names:tc:opendocument:xmlns:office:1.0\" xmlns:table=\"urn:oasis:names:tc:opendocument:xmlns:table:1.0\" xmlns:text=\"urn:oasis:names:tc:opendocument:xmlns:text:1.0\"><office:body><office:spreadsheet>\(body)</office:spreadsheet></office:body></office:document-content>"
        return try SheetFixtures.zip(["content.xml": content], to: url)
    }

    private static func odsRow(_ cells: String, repeated: Int = 1) -> String {
        "<table:table-row table:number-rows-repeated=\"\(repeated)\">\(cells)</table:table-row>"
    }

    private static let odsText = "<table:table-cell office:value-type=\"string\"><text:p>a</text:p></table:table-cell>"
    private static let odsFormula = "<table:table-cell table:formula=\"of:=1\"/>"

    @Test func formulasWithNoValueCountAgainstTheCellLimit() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        // a kilobyte of .ods that asked for 400,000 formulas
        let cells = String(repeating: Self.odsFormula, count: 200)
        let ods = try Self.ods([("T", Self.odsRow(cells, repeated: 1000) + Self.odsRow(cells, repeated: 1000))], at: dir.appendingPathComponent("f.ods"))
        let fromODS = try SheetWorkbook.open(url: ods, format: .ods).table(at: 0)
        #expect(fromODS.truncation.contains(.rows))
        #expect(fromODS.formulas.count == 200_000)

        let formulas = String(repeating: "<c><f>1</f></c>", count: 200)
        let xlsx = try SheetFixtures.xlsx(
            at: dir.appendingPathComponent("f.xlsx"),
            sheets: [.init(name: "S", xml: SheetFixtures.worksheet((1...1100).map { ($0, formulas) }))])
        let fromXLSX = try SheetWorkbook.open(url: xlsx, format: .xlsx).table(at: 0)
        #expect(fromXLSX.truncation.contains(.rows))
        #expect(fromXLSX.formulas.count == 200_000)
        #expect(fromXLSX.rowCount == 1000)
    }

    @Test func theEmptyCellsBeforeAFarValueCountAgainstTheCellLimit() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        // one value in column GR of each row is 200 cells of memory
        let url = try SheetFixtures.xlsx(
            at: dir.appendingPathComponent("sparse.xlsx"),
            sheets: [.init(name: "S", xml: SheetFixtures.worksheet((1...1100).map { ($0, "<c r=\"GR\($0)\"><v>1</v></c>") }))])
        let table = try SheetWorkbook.open(url: url, format: .xlsx).table(at: 0)
        #expect(table.truncation.contains(.rows))
        #expect(table.rowCount == 1000)
        #expect(table.columnCount == 200)
    }

    @Test func rowsOfFormulasAtTheEndOfASheetStay() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let xlsx = try SheetFixtures.xlsx(
            at: dir.appendingPathComponent("tail.xlsx"),
            sheets: [
                .init(
                    name: "S",
                    xml: SheetFixtures.worksheet([
                        (1, "<c r=\"A1\"><v>1</v></c>"), (2, "<c r=\"A2\"><f>A1</f></c>"), (3, "<c r=\"A3\"><f>A2</f></c>"),
                        (4, "<c r=\"A4\"/>"),
                    ]))
            ])
        let ods = try Self.ods(
            [("T", Self.odsRow(Self.odsText) + Self.odsRow(Self.odsFormula, repeated: 2) + Self.odsRow("<table:table-cell/>", repeated: 5))],
            at: dir.appendingPathComponent("tail.ods"))
        for (url, format) in [(xlsx, SheetFormat.xlsx), (ods, .ods)] {
            let table = try SheetWorkbook.open(url: url, format: format).table(at: 0)
            #expect(table.rowCount == 3, "\(format): the formula rows are rows, the blank one after them is not")
            #expect(table.formulas.count == 2, "\(format)")
        }
    }

    @Test func oneDocumentHasOneBudgetForAllItsTables() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let rows = Self.odsRow(String(repeating: Self.odsText, count: 3), repeated: 2)  // 6 cells
        let url = try Self.ods([("One", rows), ("Two", rows), ("Three", rows)], at: dir.appendingPathComponent("budget.ods"))
        var limits = SheetLimits.xml
        limits.maxWorkbookCells = 9
        let tables = try SheetODS.tables(in: try SheetZipArchive(url: url), limits: limits, cancel: .never)
        #expect(tables.map(\.name) == ["One", "Two", "Three"])
        #expect(tables.map(\.rowCount) == [2, 1, 0])
        #expect(tables.map { $0.truncation.contains(.rows) } == [false, true, true])
        #expect(SheetText.status(for: tables[2]) == "Too large to preview")
    }

    // MARK: number formats

    @Test(.timeLimit(.minutes(1))) func aVeryLongFormatCodeNeitherHangsNorIsKept() throws {
        // (this one looked at the whole code again for every "e": hours, and nothing could cancel it)
        _ = SheetNumberFormat(code: "0" + String(repeating: "e", count: 200_000))

        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let long = "0.00" + String(repeating: " ", count: 2000)
        let url = try SheetFixtures.xlsx(
            at: dir.appendingPathComponent("long.xlsx"),
            sheets: [.init(name: "S", xml: SheetFixtures.worksheet([(1, "<c r=\"A1\" s=\"1\"><v>1.5</v></c>")]))], numFmtIDs: [0, 164],
            customFormats: [164: long])
        #expect(try SheetWorkbook.open(url: url, format: .xlsx, locale: SheetFixtures.english).table(at: 0).rows[0][0].text == "1.5")
    }

    @Test func aWorkbookKeepsAThousandFormatCodesAtMost() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let codes = Dictionary(uniqueKeysWithValues: (200..<1300).map { ($0, "0.000") })
        let url = try SheetFixtures.xlsx(
            at: dir.appendingPathComponent("many.xlsx"), sheets: [.init(name: "S", xml: SheetFixtures.worksheet([]))], customFormats: codes)
        let zip = try SheetZipArchive(url: url)
        let layout = try SheetXLSX.layout(of: zip, limits: .xml, cancel: .never)
        #expect(try SheetXLSX.styles(in: zip, layout: layout, limits: .xml, cancel: .never).customCodes.count == 1000)
    }

    @Test func stylesThatShareACodeReadItOnce() {
        let formats = XLSXFormats(styles: XLSXStyles(cellFormatIDs: [Int](repeating: 164, count: 500), customCodes: [164: "0.00"]), date1904: false)
        for style in 0..<500 { #expect(formats.format(forStyle: style)?.code == "0.00") }
        #expect(formats.cache.count == 1)
        #expect(formats.format(forStyle: 9999) == nil)
    }

    // MARK: a prolog the check cannot read is never parsed

    @Test func aPartThatDeclaresAnotherEncodingIsRefused() throws {
        // UTF-7 spells the DOCTYPE "+ADw-!DOCTYPE": no reader of bytes sees it, XMLParser does
        let utf7 =
            "<?xml version=\"1.0\" encoding=\"UTF-7\"?><!-- +AC0ALQA+-<!DOCTYPE r [<!ENTITY x SYSTEM \"file:///etc/hosts\">]>+ADwAIQAtAC0- --><worksheet><sheetData/></worksheet>"
        #expect(SheetXML.prolog(of: Data(utf7.utf8)) == .foreignEncoding)
        for name in ["IBM037", "ISO-8859-1", "UTF-32"] {
            #expect(SheetXML.prolog(of: Data("<?xml version='1.0' encoding='\(name)'?><a/>".utf8)) == .foreignEncoding, "\(name)")
        }
        let plain = "<?xml version=\"1.0\"?><a/>"
        for encoding in [String.Encoding.utf32LittleEndian, .utf32BigEndian, .utf32] {
            #expect(SheetXML.prolog(of: plain.data(using: encoding)!) == .unreadable)
        }
        #expect(SheetXML.prolog(of: Data("<?xml version=\"1.0\" encoding=\"utf-8\" standalone=\"yes\"?>\r\n<a/>".utf8)) == .element)
        #expect(SheetXML.prolog(of: "<?xml version=\"1.0\" encoding=\"UTF-16\"?><a/>".data(using: .utf16)!) == .element)
        #expect(SheetXML.prolog(of: Data()) == .unreadable)

        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let url = try SheetFixtures.xlsx(at: dir.appendingPathComponent("seven.xlsx"), sheets: [.init(name: "S", xml: utf7)])
        #expect(throws: SheetError.damaged) { try SheetWorkbook.open(url: url, format: .xlsx).table(at: 0) }
        // the styles part is allowed to be damaged, not to hide what it is
        let styles = try SheetFixtures.xlsx(
            at: dir.appendingPathComponent("styles.xlsx"), sheets: [.init(name: "S", xml: SheetFixtures.worksheet([]))],
            extraFiles: ["xl/styles.xml": "<?xml version=\"1.0\" encoding=\"UTF-7\"?><styleSheet/>"])
        #expect(throws: SheetError.damaged) { try SheetWorkbook.open(url: styles, format: .xlsx).table(at: 0) }
    }

    // MARK: names, paths, streams

    @Test func aSheetNameOfMegabytesIsCut() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let name = String(repeating: "n", count: 100_000)
        let xlsx = try SheetFixtures.xlsx(at: dir.appendingPathComponent("n.xlsx"), sheets: [.init(name: name, xml: SheetFixtures.worksheet([]))])
        let ods = try Self.ods([(name, Self.odsRow(Self.odsText))], at: dir.appendingPathComponent("n.ods"))
        #expect(try SheetWorkbook.open(url: xlsx, format: .xlsx).sheetNames.map(\.count) == [101])
        #expect(try SheetWorkbook.open(url: ods, format: .ods).sheetNames.map(\.count) == [101])
    }

    @Test(.timeLimit(.minutes(1))) func aPipeOrADeviceIsNotOpened() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let pipe = dir.appendingPathComponent("pipe.csv").path
        #expect(mkfifo(pipe, 0o600) == 0)
        // were the pipe opened for reading it would wait for a writer for good: one comes after a while, so that shows as a failure
        let rescue = Thread {
            Thread.sleep(forTimeInterval: 5)
            let fd = Darwin.open(pipe, O_WRONLY | O_NONBLOCK)
            if fd >= 0 { close(fd) }
        }
        rescue.start()
        #expect(throws: SheetError.unreadable) { try SheetWorkbook.open(url: URL(fileURLWithPath: pipe), format: .csv) }
        let device = dir.appendingPathComponent("zero.csv")
        try FileManager.default.createSymbolicLink(at: device, withDestinationURL: URL(fileURLWithPath: "/dev/zero"))
        #expect(throws: SheetError.unreadable) { try SheetWorkbook.open(url: device, format: .csv) }
    }

    @Test(.timeLimit(.minutes(1))) func aDeflateStreamThatNeverEndsIsDamaged() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        // one empty stored block that is not the last one: all the input is read, nothing comes out, the stream is not over
        let stream: [UInt8] = [0x00, 0x00, 0x00, 0xFF, 0xFF]
        func le(_ value: Int, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
        let name = Array("content.xml".utf8)
        let sizes = le(stream.count, 4) + le(100, 4) + le(name.count, 2)
        let local: [UInt8] = le(0x0403_4B50, 4) + le(20, 2) + le(0, 2) + le(8, 2) + le(0, 8) + sizes + le(0, 2) + name + stream
        var central: [UInt8] = le(0x0201_4B50, 4) + le(20, 2) + le(20, 2) + le(0, 2) + le(8, 2) + le(0, 8) + sizes
        central += le(0, 2) + le(0, 2) + le(0, 2) + le(0, 2) + le(0, 4) + le(0, 4) + name
        let end: [UInt8] = le(0x0605_4B50, 4) + le(0, 4) + le(1, 2) + le(1, 2) + le(central.count, 4) + le(local.count, 4) + le(0, 2)
        let url = dir.appendingPathComponent("endless.ods")
        try Data(local + central + end).write(to: url)
        let zip = try SheetZipArchive(url: url)
        #expect(throws: SheetError.damaged) { try zip.part(named: "content.xml", maxBytes: 1024, allowPartial: true, cancel: .never) }
    }

    // MARK: the Windows-1252 decoder

    @Test func windows1252IsReadAsTheSystemReadsIt() throws {
        // every byte from 0x80 up, after a letter so it is not mistaken for UTF-8 or UTF-16
        let undefined: Set<UInt8> = [0x81, 0x8D, 0x8F, 0x90, 0x9D]
        for byte in UInt8(0x80)...0xFF {
            let decoded = SheetTextDecoding.decode(Data([0x61, byte, 0x62]))
            #expect(decoded.encoding == .windows1252)
            let expected =
                undefined.contains(byte)
                ? "a" + String(UnicodeScalar(byte)) + "b" : try #require(String(data: Data([0x61, byte, 0x62]), encoding: .windowsCP1252))
            #expect(decoded.text.unicodeScalars.elementsEqual(expected.unicodeScalars), "byte \(byte)")
        }
    }
}
