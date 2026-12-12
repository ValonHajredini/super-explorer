import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Spreadsheet preview — .xlsx read by hand")
struct SheetXLSXTests {
    private func open(_ url: URL, cancel: SheetCancel = .never) throws -> SheetWorkbook {
        try SheetWorkbook.open(url: url, format: .xlsx, locale: SheetFixtures.english, cancel: cancel)
    }

    private func texts(_ table: SheetTable) -> [[String]] { table.rows.map { $0.map(\.text) } }

    // MARK: the happy path

    @Test func twoSheetsWithSharedStringsFormulasAndDates() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let book = try open(try SheetFixtures.budget(at: dir.appendingPathComponent("budget.xlsx")))
        #expect(book.sheetNames == ["2026 Summary", "Notes"])

        let summary = try book.table(at: 0)
        #expect(texts(summary) == [
            ["Item", "Monthly", "Due"],
            ["VPS hosting", "19.50", "2023-03-15"],
            ["Domains", "4.25", "2023-03-16"],
            ["Total", "23.75"],
        ])
        #expect(summary.columnCount == 3)
        #expect(summary.rows[1].map(\.isNumeric) == [false, true, true], "numbers and dates are right-aligned")
        #expect(summary.firstRowLooksLikeHeader)

        // a formula cell shows its cached value; the formula is kept for the Formulas view; nothing is evaluated
        #expect(summary.formulas == [SheetCellAddress(row: 3, column: 1): "SUM(B2:B3)"])
        #expect(summary.text(row: 3, column: 1, showFormulas: false) == "23.75")
        #expect(summary.text(row: 3, column: 1, showFormulas: true) == "=SUM(B2:B3)")
        #expect(!summary.isNumeric(row: 3, column: 1, showFormulas: true))

        let notes = try book.table(at: 1)
        #expect(texts(notes) == [["Remember"], ["inline note", "TRUE", "#DIV/0!"]])
    }

    @Test func aFormulaWithNoCachedValueShowsNothingAndIsNotEvaluated() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let sheet = SheetFixtures.worksheet([(1, "<c r=\"A1\"><v>2</v></c><c r=\"B1\"><v>3</v></c><c r=\"C1\"><f>A1+B1</f></c>")])
        let url = try SheetFixtures.xlsx(at: dir.appendingPathComponent("f.xlsx"), sheets: [.init(name: "S", xml: sheet)])
        let table = try open(url).table(at: 0)
        #expect(texts(table) == [["2", "3"]], "C1 has no <v>: it is empty, never 5")
        #expect(table.text(row: 0, column: 2, showFormulas: true) == "=A1+B1")
    }

    @Test func sharedFormulasAreMovedToTheirOwnCell() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let sheet = SheetFixtures.worksheet([
            (2, "<c r=\"C2\"><v>5</v></c><c r=\"D2\"><f t=\"shared\" ref=\"D2:D4\" si=\"0\">C2*12</f><v>60</v></c>"),
            (3, "<c r=\"C3\"><v>6</v></c><c r=\"D3\"><f t=\"shared\" si=\"0\"/><v>72</v></c>"),
            (4, "<c r=\"C4\"><v>7</v></c><c r=\"D4\"><f t=\"shared\" si=\"0\"/><v>84</v></c>"),
        ])
        let url = try SheetFixtures.xlsx(at: dir.appendingPathComponent("s.xlsx"), sheets: [.init(name: "S", xml: sheet)])
        let table = try open(url).table(at: 0)
        #expect(table.text(row: 2, column: 3, showFormulas: true) == "=C3*12")
        #expect(table.text(row: 3, column: 3, showFormulas: true) == "=C4*12")
        #expect(table.text(row: 3, column: 3, showFormulas: false) == "84")
        #expect(table.rows.count == 4, "row 1 is empty and kept so the row numbers stay true")
        #expect(table.rows[0].isEmpty)
    }

    @Test func mergedCellsShowTheirTopLeftValueOnly() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let sheet = SheetFixtures.worksheet(
            [(1, "<c r=\"A1\" t=\"inlineStr\"><is><t>Title</t></is></c><c r=\"B1\"/><c r=\"C1\"/>"), (2, "<c r=\"A2\"><v>1</v></c>")],
            extra: "<mergeCells count=\"1\"><mergeCell ref=\"A1:C1\"/></mergeCells>")
        let url = try SheetFixtures.xlsx(at: dir.appendingPathComponent("m.xlsx"), sheets: [.init(name: "S", xml: sheet)])
        #expect(texts(try open(url).table(at: 0)) == [["Title"], ["1"]])
    }

    @Test func richTextRunsAreJoinedAndPhoneticRunsDropped() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let strings = """
            <?xml version="1.0"?><sst xmlns="\(SheetFixtures.main)"><si><r><t>Hel</t></r><r><rPr><b/></rPr><t>lo</t></r></si><si><t>東京</t><rPh sb="0" eb="2"><t>トウキョウ</t></rPh></si></sst>
            """
        let sheet = SheetFixtures.worksheet([(1, "<c r=\"A1\" t=\"s\"><v>0</v></c><c r=\"B1\" t=\"s\"><v>1</v></c>")])
        let url = try SheetFixtures.xlsx(at: dir.appendingPathComponent("r.xlsx"), sheets: [.init(name: "S", xml: sheet)], rawSharedStrings: strings)
        #expect(texts(try open(url).table(at: 0)) == [["Hello", "東京"]])
    }

    @Test func hiddenSheetsAreSkipped() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let a = SheetFixtures.worksheet([(1, "<c r=\"A1\" t=\"inlineStr\"><is><t>shown</t></is></c>")])
        let b = SheetFixtures.worksheet([(1, "<c r=\"A1\" t=\"inlineStr\"><is><t>secret</t></is></c>")])
        let url = try SheetFixtures.xlsx(
            at: dir.appendingPathComponent("h.xlsx"), sheets: [.init(name: "Visible", xml: a), .init(name: "Hidden", xml: b, hidden: true)])
        let book = try open(url)
        #expect(book.sheetNames == ["Visible"])
        #expect(texts(try book.table(at: 0)) == [["shown"]])
    }

    @Test func theNineteenHundredFourDateSystem() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        // 45000 in the 1900 system is 2023-03-15; the same moment is 43538 in the 1904 system
        let sheet = SheetFixtures.worksheet([(1, "<c r=\"A1\" s=\"1\"><v>43538</v></c>")])
        let url = try SheetFixtures.xlsx(
            at: dir.appendingPathComponent("d.xlsx"), sheets: [.init(name: "S", xml: sheet)], numFmtIDs: [0, 164],
            customFormats: [164: "yyyy\\-mm\\-dd"], date1904: true)
        #expect(texts(try open(url).table(at: 0)) == [["2023-03-15"]])
    }

    @Test func namespacePrefixedElementsAreRead() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let sheet =
            "<?xml version=\"1.0\"?><x:worksheet xmlns:x=\"\(SheetFixtures.main)\"><x:sheetData><x:row r=\"1\"><x:c r=\"A1\" t=\"inlineStr\"><x:is><x:t>prefixed</x:t></x:is></x:c></x:row></x:sheetData></x:worksheet>"
        let url = try SheetFixtures.xlsx(at: dir.appendingPathComponent("p.xlsx"), sheets: [.init(name: "S", xml: sheet)])
        #expect(texts(try open(url).table(at: 0)) == [["prefixed"]])
    }

    @Test func storedEntriesAreReadToo() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let url = try SheetFixtures.budget(at: dir.appendingPathComponent("b.xlsx"))
        // the same workbook, zipped with method 0
        let stored = dir.appendingPathComponent("stored.xlsx")
        let unpacked = dir.appendingPathComponent("unpacked")
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-q", url.path, "-d", unpacked.path]
        try unzip.run()
        unzip.waitUntilExit()
        let files = try ["[Content_Types].xml", "_rels/.rels", "xl/workbook.xml", "xl/_rels/workbook.xml.rels", "xl/worksheets/sheet1.xml", "xl/worksheets/sheet2.xml", "xl/sharedStrings.xml", "xl/styles.xml"]
            .reduce(into: [String: String]()) { $0[$1] = try String(contentsOf: unpacked.appendingPathComponent($1), encoding: .utf8) }
        try SheetFixtures.zip(files, to: stored, store: true)
        #expect(texts(try open(stored).table(at: 0))[0] == ["Item", "Monthly", "Due"])
    }

    // MARK: limits

    @Test func theCellLimitCutsTheSheetAtTheEndOfARowAndSaysSo() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let rows = (1...500).map { r in (r, "<c r=\"A\(r)\"><v>\(r)</v></c><c r=\"B\(r)\"><v>\(r * 2)</v></c>") }
        let url = try SheetFixtures.xlsx(at: dir.appendingPathComponent("big.xlsx"), sheets: [.init(name: "S", xml: SheetFixtures.worksheet(rows))])
        let zip = try SheetZipArchive(url: url)
        let layout = try SheetXLSX.layout(of: zip, limits: .xml, cancel: .never)
        let table = try SheetXLSX.table(
            named: "S", in: zip, path: layout.sheets[0].path, layout: layout, strings: [],
            formats: XLSXFormats(styles: XLSXStyles(cellFormatIDs: [], customCodes: [:]), date1904: false, locale: SheetFixtures.english),
            limits: SheetLimits(maxCells: 100), cancel: .never)
        #expect(table.rowCount == 50, "100 cells = 50 rows of 2")
        #expect(table.truncation == .rows)
        #expect(texts(table).last == ["50", "100"])
    }

    @Test func aSheetPartOverTheByteLimitShowsItsFirstRows() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let rows = (1...2000).map { r in (r, "<c r=\"A\(r)\" t=\"inlineStr\"><is><t>row number \(r)</t></is></c>") }
        let url = try SheetFixtures.xlsx(at: dir.appendingPathComponent("long.xlsx"), sheets: [.init(name: "S", xml: SheetFixtures.worksheet(rows))])
        let zip = try SheetZipArchive(url: url)
        let layout = try SheetXLSX.layout(of: zip, limits: .xml, cancel: .never)
        var limits = SheetLimits.xml
        limits.maxSheetBytes = 20_000  // the part is ~140 KB
        let table = try SheetXLSX.table(
            named: "S", in: zip, path: layout.sheets[0].path, layout: layout, strings: [],
            formats: XLSXFormats(styles: XLSXStyles(cellFormatIDs: [], customCodes: [:]), date1904: false), limits: limits, cancel: .never)
        #expect(table.truncation.contains(.rows))
        #expect(table.rowCount > 100 && table.rowCount < 2000)
        #expect(table.rows[0][0].text == "row number 1")
        #expect(table.rows.last?.first?.text.hasPrefix("row number ") == true, "the row the cut fell in is not shown half-read")
    }

    @Test func aHundredThousandRowSheetOpensWithinABudget() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let rows = (1...60_000).map { r in (r, "<c r=\"A\(r)\"><v>\(r)</v></c><c r=\"B\(r)\" t=\"inlineStr\"><is><t>name \(r)</t></is></c>") }
        let url = try SheetFixtures.xlsx(at: dir.appendingPathComponent("rows.xlsx"), sheets: [.init(name: "S", xml: SheetFixtures.worksheet(rows))])
        let start = ContinuousClock.now
        let table = try open(url).table(at: 0)
        let elapsed = ContinuousClock.now - start
        #expect(table.rowCount == 60_000 || table.truncation.contains(.rows))
        #expect(table.rowCount >= 100_000 / 2 - 1, "200,000 cells of 2 columns = 100,000 rows; this file has 120,000 cells")
        #expect(elapsed < .seconds(10), "took \(elapsed)")
    }

    // MARK: broken and hostile files

    @Test func notAZipIsDamaged() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let url = dir.appendingPathComponent("fake.xlsx")
        try Data("this is not a zip file at all, just text".utf8).write(to: url)
        #expect(throws: SheetError.damaged) { _ = try open(url) }
    }

    @Test func anEmptyFileAndAMissingFileAreNotCrashes() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let empty = dir.appendingPathComponent("empty.xlsx")
        try Data().write(to: empty)
        #expect(throws: SheetError.damaged) { _ = try open(empty) }
        #expect(throws: SheetError.unreadable) { _ = try open(dir.appendingPathComponent("nothing.xlsx")) }
    }

    @Test func aZipThatIsNotAWorkbookIsDamaged() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let url = try SheetFixtures.zip(["readme.txt": "hello"], to: dir.appendingPathComponent("plain.xlsx"))
        #expect(throws: SheetError.damaged) { _ = try open(url) }
    }

    @Test func aTruncatedZipIsDamaged() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let good = try SheetFixtures.budget(at: dir.appendingPathComponent("good.xlsx"))
        let data = try Data(contentsOf: good)
        let cut = dir.appendingPathComponent("cut.xlsx")
        try data.prefix(data.count / 2).write(to: cut)  // the central directory is at the end: gone
        #expect(throws: SheetError.damaged) { _ = try open(cut) }
    }

    @Test func malformedSheetXMLIsDamagedNotACrash() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let url = try SheetFixtures.xlsx(
            at: dir.appendingPathComponent("broken.xlsx"),
            sheets: [.init(name: "S", xml: "<worksheet xmlns=\"\(SheetFixtures.main)\"><sheetData><row r=\"1\"><c r=\"A1\"><v>1</v></row></sheetData>")])
        let book = try open(url)
        #expect(throws: SheetError.damaged) { _ = try book.table(at: 0) }
    }

    @Test func aMissingSheetPartIsDamaged() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let url = try SheetFixtures.xlsx(at: dir.appendingPathComponent("gone.xlsx"), sheets: [.init(name: "S", xml: "<worksheet/>")])
        // remove the sheet from the archive
        let remove = Process()
        remove.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        remove.arguments = ["-q", "-d", url.path, "xl/worksheets/sheet1.xml"]
        try remove.run()
        remove.waitUntilExit()
        let book = try open(url)
        #expect(throws: SheetError.damaged) { _ = try book.table(at: 0) }
    }

    @Test func anOldEncryptedContainerIsReportedAsPasswordProtected() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let url = dir.appendingPathComponent("secret.xlsx")
        try (Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) + Data(repeating: 0, count: 600)).write(to: url)
        #expect(throws: SheetError.passwordProtected) { _ = try open(url) }
    }

    @Test func externalEntitiesAreNeverResolved() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        // a file the entity would read if it were resolved
        let secret = dir.appendingPathComponent("secret.txt")
        try "TOP-SECRET-CONTENT".write(to: secret, atomically: true, encoding: .utf8)
        let strings = """
            <?xml version="1.0"?><!DOCTYPE sst [<!ENTITY xxe SYSTEM "file://\(secret.path)">]><sst xmlns="\(SheetFixtures.main)"><si><t>&xxe;</t></si></sst>
            """
        let sheet = SheetFixtures.worksheet([(1, "<c r=\"A1\" t=\"s\"><v>0</v></c>")])
        let url = try SheetFixtures.xlsx(at: dir.appendingPathComponent("xxe.xlsx"), sheets: [.init(name: "S", xml: sheet)], rawSharedStrings: strings)
        let book = try open(url)
        // the hostile part is refused outright: a workbook never declares an entity
        #expect(throws: SheetError.damaged) { _ = try book.table(at: 0) }
        // and with the refusal taken away the parser itself still never reads the file the entity names
        let parser = XMLParser(data: Data(strings.utf8))
        parser.shouldResolveExternalEntities = false
        let collector = TextCollector()
        parser.delegate = collector
        _ = parser.parse()
        #expect(!collector.text.contains("TOP-SECRET"))
    }

    private final class TextCollector: NSObject, XMLParserDelegate {
        var text = ""
        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    }

    @Test func aDoctypeAnywhereInAWorkbookRefusesIt() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let sheet = SheetFixtures.worksheet([(1, "<c r=\"A1\"><v>1</v></c>")])
        // an external DTD, a parameter entity, an entity nobody uses: none of them belongs in a workbook
        let doctypes = [
            "<!DOCTYPE styleSheet SYSTEM \"file:///etc/passwd\">",
            "<!DOCTYPE styleSheet [<!ENTITY % p SYSTEM \"http://127.0.0.1:9/x.dtd\"> %p;]>",
            "<!DOCTYPE styleSheet [<!ENTITY unused \"x\">]>",
        ]
        for (index, doctype) in doctypes.enumerated() {
            let styles = "<?xml version=\"1.0\"?>\(doctype)<styleSheet xmlns=\"\(SheetFixtures.main)\"><cellXfs count=\"1\"><xf numFmtId=\"0\"/></cellXfs></styleSheet>"
            let url = try SheetFixtures.xlsx(
                at: dir.appendingPathComponent("styles\(index).xlsx"), sheets: [.init(name: "S", xml: sheet)], extraFiles: ["xl/styles.xml": styles])
            #expect(throws: SheetError.damaged, "a hostile styles part refuses the workbook: \(doctype)") { _ = try open(url).table(at: 0) }
            let workbook = "<?xml version=\"1.0\"?>\(doctype.replacingOccurrences(of: "styleSheet", with: "workbook"))<workbook xmlns=\"\(SheetFixtures.main)\"><sheets><sheet name=\"S\" sheetId=\"1\"/></sheets></workbook>"
            let second = try SheetFixtures.xlsx(
                at: dir.appendingPathComponent("workbook\(index).xlsx"), sheets: [.init(name: "S", xml: sheet)], extraFiles: ["xl/workbook.xml": workbook])
            #expect(throws: SheetError.damaged, "a hostile workbook part: \(doctype)") { _ = try open(second) }
        }
        // a styles part that is merely broken costs only the number formats
        let url = try SheetFixtures.xlsx(
            at: dir.appendingPathComponent("brokenstyles.xlsx"), sheets: [.init(name: "S", xml: sheet)], extraFiles: ["xl/styles.xml": "<styleSheet><cellXfs>"])
        #expect(try texts(open(url).table(at: 0)) == [["1"]])
    }

    @Test func theDoctypeCheckReadsThePrologOnly() {
        func declares(_ text: String, encoding: String.Encoding = .utf8) -> Bool { SheetXML.declaresDoctype(text.data(using: encoding)!) }
        #expect(declares("<!DOCTYPE a [<!ENTITY x \"y\">]><a/>"))
        #expect(declares("<?xml version=\"1.0\"?>\n  <!-- a comment with <!DOCTYPE in it -->\r\n<?pi x?>\t<!DOCTYPE a><a/>"))
        #expect(declares("\u{FEFF}<?xml version=\"1.0\"?><!DOCTYPE a><a/>"), "after a UTF-8 byte-order mark")
        // a megabyte of comment in front of it hides nothing
        #expect(declares("<?xml version=\"1.0\"?><!--" + String(repeating: "x", count: 1_000_000) + "--><!DOCTYPE a><a/>"))
        // UTF-16, with a byte-order mark (what String adds) and without one, in both byte orders
        #expect(declares("<?xml version=\"1.0\" encoding=\"UTF-16\"?><!DOCTYPE a><a/>", encoding: .utf16))
        #expect(declares("<?xml version=\"1.0\"?><!DOCTYPE a><a/>", encoding: .utf16LittleEndian))
        #expect(declares("<?xml version=\"1.0\"?><!DOCTYPE a><a/>", encoding: .utf16BigEndian))

        #expect(!declares("<?xml version=\"1.0\"?><a><!-- <!DOCTYPE a> --><b><![CDATA[<!DOCTYPE a>]]></b></a>"), "text in the body is not a declaration")
        #expect(!declares("<?xml version=\"1.0\"?><!-- <!DOCTYPE a> --><a/>"), "nor is a comment in the prolog")
        #expect(!declares("<a/>") && !declares("") && !declares("   ") && !declares("<?xml never closed") && !declares("<!-- never closed"))
        #expect(!declares("<?xml version=\"1.0\"?><a/>", encoding: .utf16))
        #expect(!declares("plain text, not XML at all"))
    }

    @Test func aFormulaWithoutAValueStillHasItsColumn() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let sheet = SheetFixtures.worksheet([(1, "<c r=\"A1\"><v>2</v></c><c r=\"D1\"><f>A1*2</f></c>")])
        let table = try open(try SheetFixtures.xlsx(at: dir.appendingPathComponent("f.xlsx"), sheets: [.init(name: "S", xml: sheet)])).table(at: 0)
        #expect(table.columnCount == 4, "column D is drawn, so the Formulas view can show =A1*2 in it")
        #expect(texts(table) == [["2"]])
    }

    @Test func entityDeclarationsInTheSheetAreRefusedToo() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let bomb = """
            <?xml version="1.0"?><!DOCTYPE worksheet [<!ENTITY a "aaaaaaaaaa"><!ENTITY b "&a;&a;&a;&a;&a;&a;&a;&a;&a;&a;"><!ENTITY c "&b;&b;&b;&b;&b;&b;&b;&b;&b;&b;">]><worksheet xmlns="\(SheetFixtures.main)"><sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>&c;</t></is></c></row></sheetData></worksheet>
            """
        let url = try SheetFixtures.xlsx(at: dir.appendingPathComponent("laughs.xlsx"), sheets: [.init(name: "S", xml: bomb)])
        let book = try open(url)
        #expect(throws: SheetError.damaged) { _ = try book.table(at: 0) }
    }

    @Test func cancellingAWorkbookReadStops() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let rows = (1...20_000).map { r in (r, "<c r=\"A\(r)\"><v>\(r)</v></c>") }
        let url = try SheetFixtures.xlsx(at: dir.appendingPathComponent("c.xlsx"), sheets: [.init(name: "S", xml: SheetFixtures.worksheet(rows))])
        let book = try open(url)
        #expect(throws: SheetError.cancelled) { _ = try book.table(at: 0, cancel: SheetCancel { true }) }
    }

    // MARK: .xls

    @Test func theOldBinaryFormatIsRecognisedButNotRead() throws {
        #expect(SheetFormat.format(forExtension: "XLS") == .xls)
        #expect(SheetFormat.xls.isReadable == false)
        #expect(throws: SheetError.unsupported) { _ = try SheetWorkbook.open(url: URL(fileURLWithPath: "/private/tmp/none.xls"), format: .xls) }
    }
}

@Suite("Spreadsheet preview — the ZIP reader")
struct SheetZipTests {
    @Test func readsDeflatedAndStoredEntries() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let text = String(repeating: "spreadsheet ", count: 5000)
        for store in [false, true] {
            let url = try SheetFixtures.zip(["a/b.xml": text, "c.txt": "tiny"], to: dir.appendingPathComponent("z\(store).zip"), store: store)
            let zip = try SheetZipArchive(url: url)
            #expect(zip.contains("a/b.xml") && zip.contains("/c.txt") && zip.contains("A/B.XML"))
            let part = try zip.part(named: "a/b.xml", maxBytes: 1 << 20, allowPartial: false, cancel: .never)
            #expect(part.complete && String(decoding: part.data, as: UTF8.self) == text)
            #expect(String(decoding: try zip.part(named: "c.txt", maxBytes: 100, allowPartial: false, cancel: .never).data, as: UTF8.self) == "tiny")
        }
    }

    @Test func aPartWhoseDeclaredSizeIsOverTheLimitIsRefusedBeforeInflating() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        // 20 MB of zeros deflates to ~20 KB: the classic bomb shape
        let url = try SheetFixtures.zip(["bomb.xml": String(repeating: "0", count: 20_000_000)], to: dir.appendingPathComponent("bomb.zip"))
        #expect(try Data(contentsOf: url).count < 100_000)
        let zip = try SheetZipArchive(url: url)
        #expect(throws: SheetError.tooLarge) { _ = try zip.part(named: "bomb.xml", maxBytes: 1_000_000, allowPartial: false, cancel: .never) }
        // a sheet (allowPartial) is cut at the limit instead: 1 MB comes out, never 20
        let cut = try zip.part(named: "bomb.xml", maxBytes: 1_000_000, allowPartial: true, cancel: .never)
        #expect(cut.data.count == 1_000_000 && !cut.complete)
    }

    @Test func aPartThatLiesAboutItsSizeStillStopsAtTheLimit() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let url = try SheetFixtures.zip(["bomb.xml": String(repeating: "0", count: 20_000_000)], to: dir.appendingPathComponent("liar.zip"))
        var bytes = [UInt8](try Data(contentsOf: url))
        // the central directory header says 10 bytes
        let signature: [UInt8] = [0x50, 0x4B, 0x01, 0x02]
        let header = try #require((0..<bytes.count - 4).first { Array(bytes[$0..<$0 + 4]) == signature })
        for i in 0..<4 { bytes[header + 24 + i] = i == 0 ? 10 : 0 }
        let patched = dir.appendingPathComponent("liar2.zip")
        try Data(bytes).write(to: patched)
        let zip = try SheetZipArchive(url: patched)
        #expect(zip.entry(named: "bomb.xml")?.uncompressedSize == 10)
        #expect(throws: SheetError.tooLarge) { _ = try zip.part(named: "bomb.xml", maxBytes: 1_000_000, allowPartial: false, cancel: .never) }
    }

    @Test func aWorkbookWithAnOversizedSmallPartIsRefused() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let url = try SheetFixtures.zip(
            ["[Content_Types].xml": "<Types/>", "xl/workbook.xml": "<workbook>" + String(repeating: " ", count: 2_000_000) + "</workbook>"],
            to: dir.appendingPathComponent("fat.xlsx"))
        let zip = try SheetZipArchive(url: url)
        var limits = SheetLimits.xml
        limits.maxPartBytes = 100_000
        #expect(throws: SheetError.tooLarge) { _ = try SheetXLSX.layout(of: zip, limits: limits, cancel: .never) }
    }

    @Test func aCancelledInflateStops() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let url = try SheetFixtures.zip(["a.xml": String(repeating: "abc", count: 2_000_000)], to: dir.appendingPathComponent("c.zip"))
        let zip = try SheetZipArchive(url: url)
        #expect(throws: SheetError.cancelled) { _ = try zip.part(named: "a.xml", maxBytes: 100_000_000, allowPartial: false, cancel: SheetCancel { true }) }
    }
}

@Suite("Spreadsheet preview — number formats and dates")
struct SheetNumberFormatTests {
    private let f = SheetValueFormatter(date1904: false, locale: SheetFixtures.english)

    private func show(_ value: Double, _ code: String?) -> String { f.string(for: value, format: code.map { SheetNumberFormat(code: $0) }) }

    @Test func general() {
        #expect(show(42, nil) == "42")
        #expect(show(0.5, nil) == "0.5")
        #expect(show(-1234.5678, "General") == "-1234.5678")
        #expect(show(1.0 / 3.0, nil) == "0.3333333333")
        #expect(show(1.5e15, nil) == "1.5E+15")
        #expect(show(0.00001, nil) == "1E-05")
    }

    @Test func basicNumberFormats() {
        #expect(show(1234.5, "0") == "1235")
        #expect(show(1234.5, "0.00") == "1234.50")
        #expect(show(1234567.891, "#,##0.00") == "1,234,567.89")
        #expect(show(0.256, "0%") == "26%")
        #expect(show(0.2567, "0.0%") == "25.7%")
        #expect(show(1234, "#,##0") == "1,234")
        #expect(show(12345.678, "0.00E+00") == "1.23E+04")
        #expect(show(0.5, "#,##0.00") == "0.50")
        #expect(show(2.5, "0") == "3", "Excel rounds half away from zero")
    }

    @Test func currencyAndLiteralText() {
        #expect(show(1234.5, "\"€\"#,##0.00") == "€1,234.50")
        #expect(show(1234.5, "[$€-407] #,##0.00") == "€ 1,234.50")
        #expect(show(5, "0 \"items\"") == "5 items")
        #expect(show(1234.5, "#,##0.00\\ \"EUR\"") == "1,234.50 EUR")
    }

    @Test func negativeAndZeroSections() {
        #expect(show(-1234.5, "#,##0.00;(#,##0.00)") == "(1,234.50)")
        #expect(show(-1234.5, "#,##0.00;[Red]-#,##0.00") == "-1,234.50")
        #expect(show(0, "0.00;-0.00;\"zero\"") == "zero")
        #expect(show(-3, "0") == "-3")
    }

    @Test func aTrailingCommaDividesByAThousand() {
        #expect(show(1_234_000, "#,##0,") == "1,234")
        #expect(show(5_500_000, "0.0,,\"M\"") == "5.5M")
    }

    @Test func datesInTheOneNineHundredSystem() {
        #expect(show(45000, "yyyy-mm-dd") == "2023-03-15")
        #expect(show(45000.5, "yyyy-mm-dd hh:mm") == "2023-03-15 12:00")
        #expect(show(45000, "d mmm yyyy") == "15 Mar 2023")
        #expect(show(45000, "dddd, mmmm d, yyyy") == "Wednesday, March 15, 2023")
        #expect(show(45000, "dd/mm/yy") == "15/03/23")
        #expect(show(1, "yyyy-mm-dd") == "1900-01-01")
        #expect(show(59, "yyyy-mm-dd") == "1900-02-28")
        #expect(show(61, "yyyy-mm-dd") == "1900-03-01", "Excel's phantom 29 February 1900 is skipped")
        #expect(show(44927, "yyyy-mm-dd") == "2023-01-01")
    }

    @Test func monthVersusMinute() {
        #expect(show(45000.75, "h:mm") == "18:00")
        #expect(show(45000.0 + 14.0 / 24 + 5.0 / 1440, "hh:mm:ss") == "14:05:00")
        #expect(show(45000.0 + 14.0 / 24 + 5.0 / 1440, "yyyy-mm-dd hh:mm") == "2023-03-15 14:05")
        #expect(show(45000.0 + 14.0 / 24 + 5.0 / 1440, "mm/dd") == "03/15")
    }

    @Test func twelveHourClock() {
        #expect(show(0.5, "h:mm AM/PM") == "12:00 PM")
        #expect(show(0.75, "h:mm:ss AM/PM") == "6:00:00 PM")
    }

    @Test func absurdSerialsShowTheNumberInsteadOfTrapping() {
        // a cached value can be anything the file says: a date or a duration of 1e300 days must not overflow an Int
        for code in ["yyyy-mm-dd", "[h]:mm:ss", "[m]:ss", "h:mm AM/PM"] {
            let format = SheetNumberFormat(code: code)
            for value in [1e300, -1e300, 2_958_466, -1, Double.greatestFiniteMagnitude] {
                #expect(!f.string(for: value, format: format).isEmpty, "\(code) of \(value)")
            }
            #expect(f.string(for: .infinity, format: format) == "#NUM!" && f.string(for: .nan, format: format) == "#NUM!")
        }
        #expect(f.string(for: 1e300, format: SheetNumberFormat(code: "#,##0.00")).hasPrefix("1,000,000"))
        #expect(f.string(for: 2_958_465, format: SheetNumberFormat(code: "yyyy-mm-dd")) == "9999-12-31")
    }

    @Test func elapsedTime() {
        #expect(show(1.5, "[h]:mm:ss") == "36:00:00")
        #expect(show(0.5 / 24, "[m]:ss") == "30:00")
        #expect(show(2.0 / 24, "[hh]:mm") == "02:00")
    }

    @Test func theOneNineHundredFourSystem() {
        let book = SheetValueFormatter(date1904: true, locale: SheetFixtures.english)
        #expect(book.string(for: 0, format: SheetNumberFormat(code: "yyyy-mm-dd")) == "1904-01-01")
        #expect(book.string(for: 43538, format: SheetNumberFormat(code: "yyyy-mm-dd")) == "2023-03-15")
    }

    @Test func builtInIds() {
        #expect(f.string(for: 45000, format: SheetNumberFormat.builtin(id: 14)) == "3/15/2023")
        #expect(f.string(for: 1234.5, format: SheetNumberFormat.builtin(id: 4)) == "1,234.50")
        #expect(f.string(for: 0.25, format: SheetNumberFormat.builtin(id: 9)) == "25%")
        #expect(f.string(for: 0.25, format: SheetNumberFormat.builtin(id: 10)) == "25.00%")
        #expect(f.string(for: 45000, format: SheetNumberFormat.builtin(id: 15)) == "15-Mar-23")
        #expect(SheetNumberFormat.builtin(id: 0) == nil)
        #expect(SheetNumberFormat.builtin(id: 14)?.isDate == true)
        #expect(SheetNumberFormat.builtin(id: 2)?.isDate == false)
    }

    @Test func textAndOddFormatsFallBackToTheValue() {
        #expect(show(12.5, "@") == "12.5")
        #expect(show(0.5, "# ?/?") == "0.5", "fractions show their decimal value")
        #expect(show(.nan, "0") == "#NUM!")
    }

    @Test func theUsersLocaleDecidesTheSeparators() {
        let german = SheetValueFormatter(date1904: false, locale: Locale(identifier: "de_DE"))
        #expect(german.string(for: 1234567.891, format: SheetNumberFormat(code: "#,##0.00")) == "1.234.567,89")
        #expect(german.string(for: 0.5, format: nil) == "0,5")
    }
}

@Suite("Spreadsheet preview — shared formulas, columns, words")
struct SheetFormulaAndModelTests {
    @Test func relativeReferencesMoveAbsoluteOnesStay() {
        #expect(SheetFormulaShift.shift("C2*12", rows: 1, columns: 0) == "C3*12")
        #expect(SheetFormulaShift.shift("SUM(A1:B2)", rows: 2, columns: 1) == "SUM(B3:C4)")
        #expect(SheetFormulaShift.shift("$A$1+B$2+$C3", rows: 1, columns: 1) == "$A$1+C$2+$C4")
        #expect(SheetFormulaShift.shift("A1", rows: 0, columns: 0) == "A1")
    }

    @Test func textSheetNamesAndFunctionsAreLeftAlone() {
        #expect(SheetFormulaShift.shift("IF(A1=\"B2\",LOG10(A1),0)", rows: 1, columns: 0) == "IF(A2=\"B2\",LOG10(A2),0)")
        #expect(SheetFormulaShift.shift("'Sheet A1'!B1+Data!B1", rows: 1, columns: 0) == "'Sheet A1'!B2+Data!B2")
        #expect(SheetFormulaShift.shift("A1&\"it\"\"s A1\"", rows: 1, columns: 0) == "A2&\"it\"\"s A1\"")
    }

    @Test func columnLettersRoundTrip() {
        #expect(SheetColumns.letters(0) == "A" && SheetColumns.letters(25) == "Z" && SheetColumns.letters(26) == "AA")
        #expect(SheetColumns.letters(701) == "ZZ" && SheetColumns.letters(702) == "AAA")
        #expect(SheetColumns.address(of: "B7") == SheetCellAddress(row: 6, column: 1))
        #expect(SheetColumns.address(of: "AA1") == SheetCellAddress(row: 0, column: 26))
        #expect(SheetColumns.address(of: "$C$3") == SheetCellAddress(row: 2, column: 2))
        #expect(SheetColumns.address(of: "7B") == nil && SheetColumns.address(of: "") == nil && SheetColumns.address(of: "A0") == nil)
        for index in [0, 1, 25, 26, 27, 701, 702, 16_383] {
            #expect(SheetColumns.address(of: SheetColumns.letters(index) + "1")?.column == index)
        }
    }

    @Test func statusWords() {
        #expect(SheetText.dimensions(rows: 7, columns: 4) == "7 rows × 4 columns")
        #expect(SheetText.dimensions(rows: 1, columns: 1) == "1 row × 1 column")
        #expect(SheetText.dimensions(rows: 100_000, columns: 3).hasPrefix("100"))
        let cut = SheetTable(name: "S", rows: [[.empty]], columnCount: 1, truncation: .rows)
        #expect(SheetText.status(for: cut).hasPrefix("Showing the first"))
        #expect(SheetText.status(for: SheetTable(name: "S")) == "Empty sheet")
        #expect(SheetText.status(for: SheetTable(name: "S", rows: [[SheetCell(text: "a")]], columnCount: 1)) == "1 row × 1 column")
    }

    @Test func formatsAreFoundByExtension() {
        #expect(SheetFormat.format(forExtension: "csv") == .csv)
        #expect(SheetFormat.format(forExtension: "TSV") == .tsv)
        #expect(SheetFormat.format(forExtension: "xlsm") == .xlsx)
        #expect(SheetFormat.format(forExtension: "ods") == .ods)
        #expect(SheetFormat.format(forExtension: "numbers") == nil)
        #expect(SheetFormat.format(forExtension: "txt") == nil)
    }

    @Test func everyErrorHasPlainWords() {
        for error in [SheetError.cancelled, .unreadable, .damaged, .passwordProtected, .tooLarge, .unsupported] {
            #expect(!SheetText.message(for: error).isEmpty)
        }
        #expect(SheetText.message(for: .unsupported) == "Preview not available for this format.")
    }
}

@Suite("Spreadsheet preview — .ods")
struct SheetODSTests {
    private func content(_ body: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?><office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0"><office:body><office:spreadsheet>\(body)</office:spreadsheet></office:body></office:document-content>
        """
    }

    @Test func readsTablesDisplayTextRepeatsAndFormulas() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let body = """
            <table:table table:name="Budget">
            <table:table-row><table:table-cell office:value-type="string"><text:p>Item</text:p></table:table-cell><table:table-cell office:value-type="string"><text:p>Cost</text:p></table:table-cell></table:table-row>
            <table:table-row><table:table-cell office:value-type="string"><text:p>Rent</text:p></table:table-cell><table:table-cell office:value-type="float" office:value="1250.5"><text:p>1,250.50</text:p></table:table-cell></table:table-row>
            <table:table-row table:number-rows-repeated="3"><table:table-cell office:value-type="string" table:number-columns-repeated="2"><text:p>same</text:p></table:table-cell></table:table-row>
            <table:table-row><table:table-cell office:value-type="float" office:value="3" table:formula="of:=SUM([.B2:.B3])"><text:p>3</text:p></table:table-cell><table:table-cell table:number-columns-repeated="16000"/></table:table-row>
            <table:table-row table:number-rows-repeated="1048000"><table:table-cell table:number-columns-repeated="16384"/></table:table-row>
            </table:table>
            <table:table table:name="Second"><table:table-row><table:table-cell office:value-type="boolean" office:boolean-value="true"><text:p>TRUE</text:p></table:table-cell><table:table-cell office:value-type="string"><text:p>a<text:s text:c="2"/>b</text:p><text:p>second line</text:p></table:table-cell></table:table-row></table:table>
            """
        let url = try SheetFixtures.zip(["content.xml": content(body), "mimetype": "application/vnd.oasis.opendocument.spreadsheet"], to: dir.appendingPathComponent("b.ods"))
        let book = try SheetWorkbook.open(url: url, format: .ods)
        #expect(book.sheetNames == ["Budget", "Second"])
        let budget = try book.table(at: 0)
        #expect(budget.rows.map { $0.map(\.text) } == [["Item", "Cost"], ["Rent", "1,250.50"], ["same", "same"], ["same", "same"], ["same", "same"], ["3"]])
        #expect(budget.rows[1].map(\.isNumeric) == [false, true])
        #expect(budget.text(row: 5, column: 0, showFormulas: true) == "=SUM(B2:B3)")
        #expect(budget.columnCount == 2)
        let second = try book.table(at: 1)
        #expect(second.rows.map { $0.map(\.text) } == [["TRUE", "a  b\nsecond line"]])
    }

    @Test func absurdRepeatCountsNeitherTrapNorFillMemory() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let huge = "9223372036854775807"
        let cell = "<table:table-cell office:value-type=\"string\"><text:p>x</text:p></table:table-cell>"
        let body = """
            <table:table table:name="T">
            <table:table-row><table:table-cell table:number-columns-repeated="\(huge)"/><table:table-cell table:number-columns-repeated="\(huge)"/>\(cell)</table:table-row>
            <table:table-row table:number-rows-repeated="-5">\(cell)<table:table-cell office:value-type="string" table:number-columns-repeated="\(huge)"><text:p>y</text:p></table:table-cell></table:table-row>
            <table:table-row table:number-rows-repeated="\(huge)">\(cell)</table:table-row>
            <table:table-row table:number-rows-repeated="\(huge)"><table:table-cell/></table:table-row>
            <table:table-row table:number-rows-repeated="\(huge)"><table:table-cell/></table:table-row>
            <table:table-row>\(cell)</table:table-row>
            </table:table>
            """
        let url = try SheetFixtures.zip(["content.xml": content(body)], to: dir.appendingPathComponent("r.ods"))
        let table = try SheetWorkbook.open(url: url, format: .ods).table(at: 0)
        // row 1 is blank (its x is past the last column), row 2 is x + 199 ys, then the same x row a bounded 1,000 times; the
        // millions of blank rows after that end the table
        #expect(table.rowCount == 1002 && table.columnCount == SheetLimits.xml.maxColumns)
        #expect(table.truncation == [.rows, .columns], "what was left out is said")
        #expect(table.rows[0].isEmpty && table.rows[1].count == 200 && table.rows[1][0].text == "x" && table.rows[1][199].text == "y")
        #expect(table.rows[2].map(\.text) == ["x"] && table.rows[1001].map(\.text) == ["x"])
    }

    @Test func aDocumentSavedWithAPasswordSaysSo() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let manifest = """
            <?xml version="1.0"?><manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0"><manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"><manifest:encryption-data manifest:checksum-type="SHA256"/></manifest:file-entry></manifest:manifest>
            """
        let url = try SheetFixtures.zip(["content.xml": "\u{1}\u{2}not xml any more", "META-INF/manifest.xml": manifest], to: dir.appendingPathComponent("locked.ods"))
        #expect(throws: SheetError.passwordProtected) { _ = try SheetWorkbook.open(url: url, format: .ods) }
    }

    @Test func aBrokenOrEntityLadenContentXMLIsDamaged() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let broken = try SheetFixtures.zip(["content.xml": "<office:document-content><table:table"], to: dir.appendingPathComponent("x.ods"))
        #expect(throws: SheetError.damaged) { _ = try SheetWorkbook.open(url: broken, format: .ods) }
        let xxe = "<?xml version=\"1.0\"?><!DOCTYPE d [<!ENTITY e SYSTEM \"file:///etc/passwd\">]><d>&e;</d>"
        let hostile = try SheetFixtures.zip(["content.xml": xxe], to: dir.appendingPathComponent("y.ods"))
        #expect(throws: SheetError.damaged) { _ = try SheetWorkbook.open(url: hostile, format: .ods) }
        let nothing = try SheetFixtures.zip(["other.txt": "x"], to: dir.appendingPathComponent("z.ods"))
        #expect(throws: SheetError.damaged) { _ = try SheetWorkbook.open(url: nothing, format: .ods) }
    }
}

@Suite("Spreadsheet preview — opening text files")
struct SheetWorkbookTextTests {
    @Test func aCSVOpensAsOneSheetNamedAfterTheFile() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let url = dir.appendingPathComponent("data.csv")
        try "name,note\n\"Café, Ä\",\"two\nlines\"\n".write(to: url, atomically: true, encoding: .utf8)
        let book = try SheetWorkbook.open(url: url, format: .csv)
        #expect(book.sheetNames == ["data"] && book.delimiter == "," && book.encoding == .utf8)
        #expect(try book.table(at: 0).rows.map { $0.map(\.text) } == [["name", "note"], ["Café, Ä", "two\nlines"]])
    }

    @Test func aTSVUsesTabsAndAFileBiggerThanTheLimitIsCutNotReadWhole() throws {
        let dir = try SheetFixtures.folder()
        defer { SheetFixtures.remove(dir) }
        let tsv = dir.appendingPathComponent("a.tsv")
        try "a,b\tc\n1\t2\n".write(to: tsv, atomically: true, encoding: .utf8)
        #expect(try SheetWorkbook.open(url: tsv, format: .tsv).table(at: 0).rows.map { $0.map(\.text) } == [["a,b", "c"], ["1", "2"]])
        // 60 MB of rows: the first 50 MB are read, the table says it stops
        let huge = dir.appendingPathComponent("huge.csv")
        let line = "0123456789,abcdefghij,0123456789,abcdefghij\n"
        let block = String(repeating: line, count: 20_000)
        FileManager.default.createFile(atPath: huge.path, contents: nil)
        let handle = try FileHandle(forWritingTo: huge)
        for _ in 0..<70 { try handle.write(contentsOf: Data(block.utf8)) }  // 61.6 MB
        try handle.close()
        let start = ContinuousClock.now
        let table = try SheetWorkbook.open(url: huge, format: .csv).table(at: 0)
        #expect(table.truncation.contains(.rows))
        #expect(table.rowCount > 0 && table.rowCount <= 250_000)
        #expect(ContinuousClock.now - start < .seconds(15))
    }
}
