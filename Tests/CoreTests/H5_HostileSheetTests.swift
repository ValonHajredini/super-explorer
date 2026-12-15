import Foundation
import Testing

@testable import SuperExplorerCore

/// H5 — spreadsheets made to hurt the preview: tags that cost the square of their length to parse, one "character" of
/// megabytes, one formula repeated down a column, and padding rows from sheet after sheet.
@Suite("H5 · Hostile spreadsheets")
struct H5_HostileSheetTests {
    private static let ns = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"

    private func open(sheet xml: String) throws -> SheetTable {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let url = try SheetFixtures.xlsx(at: dir.appendingPathComponent("h.xlsx"), sheets: [.init(name: "S", xml: xml)])
        return try SheetWorkbook.open(url: url, format: .xlsx).table(at: 0)
    }

    /// The system's XML parser takes time with the square of a tag's attributes: a few megabytes (kilobytes, zipped) held the
    /// preview for minutes, and nothing could cancel it.
    @Test(.timeLimit(.minutes(1))) func aTagWithEndlessAttributesIsRefused() {
        for attribute in [{ (n: Int) in "a\(n)=\"1\"" }, { (n: Int) in "xmlns:a\(n)=\"u\"" }] {
            let many = (0..<200_000).map(attribute).joined(separator: " ")
            let started = Date()
            #expect(throws: SheetError.damaged) { _ = try open(sheet: "<worksheet xmlns=\"\(Self.ns)\" \(many)><sheetData/></worksheet>") }
            #expect(Date().timeIntervalSince(started) < 4)
        }
    }

    /// The same parser looks a namespace up along every declaration still open.
    @Test(.timeLimit(.minutes(1))) func endlesslyNestedDeclarationsAreRefused() {
        let deep = String(repeating: "<b xmlns:p=\"u\">", count: 100_000) + String(repeating: "</b>", count: 100_000)
        #expect(throws: SheetError.damaged) { _ = try open(sheet: "<worksheet xmlns=\"\(Self.ns)\">\(deep)<sheetData/></worksheet>") }
    }

    /// What Office writes stays readable: many declarations on the root, `=` and `>` in values, comments and CDATA full of tags.
    @Test func anOrdinaryRootWithManyDeclarationsIsRead() throws {
        let declarations = (0..<40).map { "xmlns:n\($0)=\"urn:x\($0)\"" }.joined(separator: " ")
        let noise = String(repeating: "<a x=1 ", count: 3000)
        let xml =
            "<worksheet xmlns=\"\(Self.ns)\" \(declarations)><!-- \(noise) --><sheetData>"
            + (1...2000).map { "<row r=\"\($0)\"><c r=\"A\($0)\" t=\"str\"><f>IF(1&gt;0,\"a=b>c\")</f><v><![CDATA[<\($0)>]]></v></c></row>" }
            .joined()
            + "</sheetData></worksheet>"
        let table = try open(sheet: xml)
        #expect(table.rowCount == 2000)
        #expect(table.cell(row: 0, column: 0)?.text == "<1>")
    }

    /// One character can be made of any number of combining marks; counting characters alone never cut it.
    @Test func aCellOfOneEndlessCharacterIsCut() throws {
        let cell = "a" + String(repeating: "\u{0301}", count: 1_000_000)
        let parsed = try SheetCSV.parse(text: cell + ",b", name: "t")
        let kept = try #require(parsed.table.cell(row: 0, column: 0)?.text)
        #expect(kept.utf8.count <= 20_000, "\(kept.utf8.count) bytes in one cell")
        #expect(SheetLimits.clipSheetName(cell).utf8.count <= 2_000)
    }

    /// A shared formula is moved for every cell that uses it: the first cell's length times their number.
    @Test(.timeLimit(.minutes(1))) func anEndlessSharedFormulaDoesNotHoldTheReader() throws {
        let master = String(repeating: "A1+", count: 400_000) + "1"
        let rows =
            "<row r=\"1\"><c r=\"A1\"><f t=\"shared\" si=\"0\">\(master)</f><v>1</v></c></row>"
            + (2...3000).map { "<row r=\"\($0)\"><c r=\"A\($0)\"><f t=\"shared\" si=\"0\"/><v>1</v></c></row>" }.joined()
        let started = Date()
        let table = try open(sheet: "<worksheet xmlns=\"\(Self.ns)\"><sheetData>\(rows)</sheetData></worksheet>")
        #expect(Date().timeIntervalSince(started) < 10)
        #expect(table.rowCount == 3000)
        #expect((table.formulas[SheetCellAddress(row: 2999, column: 0)]?.count ?? 0) <= 1_001)
    }

    /// Empty rows before a value cost memory too, sheet after sheet: a few kilobytes asked for a hundred million of them.
    @Test func paddingRowsCountAgainstTheDocumentsLimit() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let table =
            "<table:table table:name=\"T\"><table:table-row table:number-rows-repeated=\"1048000\"><table:table-cell/></table:table-row>"
            + "<table:table-row><table:table-cell office:value-type=\"string\"><text:p>a</text:p></table:table-cell></table:table-row></table:table>"
        let content =
            "<?xml version=\"1.0\"?><office:document-content xmlns:office=\"urn:oasis:names:tc:opendocument:xmlns:office:1.0\" "
            + "xmlns:table=\"urn:oasis:names:tc:opendocument:xmlns:table:1.0\" xmlns:text=\"urn:oasis:names:tc:opendocument:xmlns:text:1.0\">"
            + "<office:body><office:spreadsheet>\(String(repeating: table, count: 30))</office:spreadsheet></office:body></office:document-content>"
        let url = try SheetFixtures.zip(["content.xml": content], to: dir.appendingPathComponent("p.ods"))
        let workbook = try SheetWorkbook.open(url: url, format: .ods)
        let rows = try workbook.sheetNames.indices.reduce(0) { try $0 + workbook.table(at: $1).rowCount }
        #expect(rows <= 6_000_000, "\(rows) rows kept")
    }
}
