import E2EKit
import Foundation
import Testing

/// P5 — Preview spreadsheets: CSV / TSV, .xlsx and .ods in the preview pane as a read-only grid with sheet tabs and the formulas'
/// cached values; the old .xls says so; a broken file, a hostile one and a huge one end in plain words, never a hang. Every test
/// launches the real `dist/Super Explorer.app` on fixtures and reads what the renderer says through the test driver
/// (`features.preview.rendererState`) next to what the screen shows. The workbooks are built here from XML strings and zipped
/// with `/usr/bin/zip`.
@Suite("P5 · Preview spreadsheets")
struct P5_PreviewSheetsTests {
    // MARK: fixtures

    static let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    static let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    /// The bytes of a ZIP made of `files` (path → text).
    static func zip(_ files: [String: String]) throws -> Data {
        let stage = URL(fileURLWithPath: "/private/tmp/se-p5-stage-\(UUID().uuidString.lowercased().prefix(8))")
        defer { try? FileManager.default.removeItem(at: stage) }
        for (path, text) in files {
            let file = stage.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        let archive = stage.appendingPathComponent("out.zip.tmp")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = stage
        process.arguments = ["-X", "-q", "-D", "-r", archive.path, ".", "-x", "out.zip.tmp"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return try Data(contentsOf: archive)
    }

    static func sheetXML(_ rows: [(Int, String)]) -> String {
        let body = rows.map { "<row r=\"\($0.0)\">\($0.1)</row>" }.joined()
        return "<?xml version=\"1.0\"?><worksheet xmlns=\"\(main)\"><sheetData>\(body)</sheetData></worksheet>"
    }

    /// A workbook: sheets (name, xml), shared strings, `cellXfs` number format ids and custom codes.
    static func workbook(
        sheets: [(name: String, xml: String)], strings: [String] = [], numFmtIDs: [Int] = [0], custom: [Int: String] = [:], sharedStringsXML: String? = nil
    ) throws -> Data {
        var files: [String: String] = [:]
        files["[Content_Types].xml"] =
            "<?xml version=\"1.0\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"xml\" ContentType=\"application/xml\"/></Types>"
        files["_rels/.rels"] =
            "<?xml version=\"1.0\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"\(rel)/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>"
        let tags = sheets.enumerated().map { "<sheet name=\"\($1.name)\" sheetId=\"\($0 + 1)\" r:id=\"rId\($0 + 1)\"/>" }.joined()
        files["xl/workbook.xml"] = "<?xml version=\"1.0\"?><workbook xmlns=\"\(main)\" xmlns:r=\"\(rel)\"><sheets>\(tags)</sheets></workbook>"
        var relTags = sheets.indices.map { "<Relationship Id=\"rId\($0 + 1)\" Type=\"\(rel)/worksheet\" Target=\"worksheets/sheet\($0 + 1).xml\"/>" }
        relTags.append("<Relationship Id=\"rIdS\" Type=\"\(rel)/sharedStrings\" Target=\"sharedStrings.xml\"/>")
        relTags.append("<Relationship Id=\"rIdT\" Type=\"\(rel)/styles\" Target=\"styles.xml\"/>")
        files["xl/_rels/workbook.xml.rels"] =
            "<?xml version=\"1.0\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(relTags.joined())</Relationships>"
        for (index, sheet) in sheets.enumerated() { files["xl/worksheets/sheet\(index + 1).xml"] = sheet.xml }
        let items = strings.map { "<si><t xml:space=\"preserve\">\($0)</t></si>" }.joined()
        files["xl/sharedStrings.xml"] = sharedStringsXML ?? "<?xml version=\"1.0\"?><sst xmlns=\"\(main)\">\(items)</sst>"
        let fmts = custom.sorted { $0.key < $1.key }.map { "<numFmt numFmtId=\"\($0.key)\" formatCode=\"\($0.value)\"/>" }.joined()
        let xfs = numFmtIDs.map { "<xf numFmtId=\"\($0)\"/>" }.joined()
        files["xl/styles.xml"] =
            "<?xml version=\"1.0\"?><styleSheet xmlns=\"\(main)\"><numFmts count=\"\(custom.count)\">\(fmts)</numFmts><cellXfs count=\"\(numFmtIDs.count)\">\(xfs)</cellXfs></styleSheet>"
        return try zip(files)
    }

    /// The design's budget workbook: "2026 Summary" (text, whole numbers, a date, `=SUM` with its cached value) and "Notes".
    static func budget() throws -> Data {
        let summary = sheetXML([
            (1, "<c r=\"A1\" t=\"s\"><v>0</v></c><c r=\"B1\" t=\"s\"><v>1</v></c><c r=\"C1\" t=\"s\"><v>2</v></c><c r=\"D1\" t=\"s\"><v>3</v></c>"),
            (2, "<c r=\"A2\" t=\"s\"><v>4</v></c><c r=\"B2\" t=\"s\"><v>5</v></c><c r=\"C2\"><v>20</v></c><c r=\"D2\" s=\"1\"><v>45000</v></c>"),
            (3, "<c r=\"A3\" t=\"s\"><v>6</v></c><c r=\"B3\" t=\"s\"><v>5</v></c><c r=\"C3\"><v>9</v></c><c r=\"D3\" s=\"1\"><v>45001</v></c>"),
            (4, "<c r=\"A4\" t=\"s\"><v>7</v></c><c r=\"B4\" t=\"s\"><v>8</v></c><c r=\"C4\"><v>40</v></c><c r=\"D4\" s=\"1\"><v>45017</v></c>"),
            (5, "<c r=\"A5\" t=\"s\"><v>9</v></c><c r=\"C5\"><f>SUM(C2:C4)</f><v>69</v></c>"),
        ])
        let notes = sheetXML([
            (1, "<c r=\"A1\" t=\"s\"><v>10</v></c><c r=\"B1\" t=\"s\"><v>11</v></c>"),
            (2, "<c r=\"A2\" s=\"1\"><v>45000</v></c><c r=\"B2\" t=\"s\"><v>12</v></c>"),
            (3, "<c r=\"A3\" s=\"1\"><v>45006</v></c><c r=\"B3\" t=\"s\"><v>13</v></c>"),
        ])
        return try workbook(
            sheets: [("2026 Summary", summary), ("Notes", notes)],
            strings: [
                "Item", "Category", "Monthly", "Due", "VPS hosting", "Infra", "Email sending", "AI tools", "Tools", "Total", "Date", "Note",
                "Move hosting to the new VPS", "Renew domains before January",
            ],
            numFmtIDs: [0, 164], custom: [164: "yyyy\\-mm\\-dd"])
    }

    static let csv = "Name,Qty,Note\nCafé,3,\"a, b\"\nÄpfel,10,\"say \"\"hi\"\"\"\nBirne,7,\"two\nlines\"\n"

    static func ods() throws -> Data {
        let content = """
            <?xml version="1.0" encoding="UTF-8"?><office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0"><office:body><office:spreadsheet>
            <table:table table:name="Budget"><table:table-row><table:table-cell office:value-type="string"><text:p>Item</text:p></table:table-cell><table:table-cell office:value-type="string"><text:p>Cost</text:p></table:table-cell></table:table-row>
            <table:table-row><table:table-cell office:value-type="string"><text:p>Rent</text:p></table:table-cell><table:table-cell office:value-type="float" office:value="1250"><text:p>1250</text:p></table:table-cell></table:table-row>
            <table:table-row><table:table-cell office:value-type="string"><text:p>Total</text:p></table:table-cell><table:table-cell office:value-type="float" office:value="1250" table:formula="of:=SUM([.B2:.B2])"><text:p>1250</text:p></table:table-cell></table:table-row></table:table>
            <table:table table:name="Second"><table:table-row><table:table-cell office:value-type="string"><text:p>only here</text:p></table:table-cell></table:table-row></table:table>
            </office:spreadsheet></office:body></office:document-content>
            """
        return try zip(["content.xml": content, "mimetype": "application/vnd.oasis.opendocument.spreadsheet"])
    }

    static func tree() throws -> [String: Fixture.Node] {
        [
            "budget.xlsx": .data(try budget()), "data.csv": .file(csv), "semi.csv": .file("a;b\n1,5;2\n"), "rates.tsv": .file("city\tprice\nPrishtina\t12\n"),
            "plan.ods": .data(try ods()), "old.xls": .data(Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1] + [UInt8](repeating: 0, count: 600))),
            "broken.xlsx": "this is not a zip file", "notes.txt": "plain",
        ]
    }

    // MARK: reading the pane

    struct Sheet {
        let json: JSONValue
        var state: String { json["state"].string ?? "" }
        var sheets: [String] { json["sheets"].strings }
        var activeSheetName: String { json["activeSheetName"].string ?? "" }
        var rows: Int { json["rows"].int ?? -1 }
        var columns: Int { json["columns"].int ?? -1 }
        var status: String { json["status"].string ?? "" }
        var firstRows: [[String]] { json["firstRows"].array.map(\.strings) }
        var lastRow: [String] { json["lastRow"].strings }
        var truncated: Bool { json["truncated"].bool ?? false }
        var mountedRows: Int { json["mountedRows"].int ?? -1 }
        var letters: [String] { json["columnLetters"].strings }
        var showFormulas: Bool { json["showFormulas"].bool ?? false }
        var formulasAvailable: Bool { json["formulasAvailable"].bool ?? false }
        var headerRow: Bool { json["headerRow"].bool ?? false }
    }

    static func sheet(_ state: AppState) -> Sheet { Sheet(json: state.feature("preview")["rendererState"]) }
    static func preview(_ state: AppState) -> P1_PreviewPaneTests.Preview { P1_PreviewPaneTests.preview(state) }
    static func entry(_ fx: Fixture, _ name: String) -> String { "entry:\(fx.path(name))" }

    /// Select `name` and wait until the sheet renderer says it is `state`.
    @discardableResult
    static func select(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String, state: String = "loaded", timeout: TimeInterval = 10) async throws -> Sheet {
        try await app.click(identifier: entry(fx, name))
        try await app.waitUntil(timeout: timeout, "\(name) is \(state)") { preview($0).title == name && sheet($0).state == state }
        return sheet(try await app.state())
    }

    // MARK: CSV and TSV

    @Test("a CSV with quotes, commas and newlines in its cells is a table with letters and row numbers; the first row is the header")
    func csvTable() async throws {
        let fx = try Fixture.make(try Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let s = try await Self.select(app, fx, "data.csv")
            #expect(Self.preview(try await app.state()).renderer == "preview.sheet")
            #expect(s.rows == 4 && s.columns == 3)
            #expect(s.firstRows == [["Name", "Qty", "Note"], ["Café", "3", "a, b"], ["Äpfel", "10", "say \"hi\""], ["Birne", "7", "two\nlines"]])
            #expect(s.letters == ["A", "B", "C"], "column letters are the table's header")
            #expect(s.headerRow, "the first row is all text: the header")
            #expect(s.status == "4 rows × 3 columns")
            #expect(s.sheets == ["data"])
            #expect(s.json["tabsShown"].bool == false, "a CSV has one sheet: no tabs")
            #expect(s.json["visibleRowNumbers"].array.compactMap(\.int) == [1, 2, 3, 4])
            // the information rows the file gave once read
            let rows = Self.preview(try await app.state()).rows
            #expect(rows["Delimiter"] == "Comma" && rows["Encoding"] == "UTF-8")
            #expect(rows["Sheets"] == nil)
            // and what is on screen
            let els = try await app.elements()
            #expect(els.text(identifier: "preview.sheet.status") == "4 rows × 3 columns")
            #expect(els.with(identifier: "preview.sheet.cell:B2")?.text == "3")
            #expect(els.with(identifier: "preview.sheet.cell:C4")?.text == "two lines", "a cell with a line break is drawn on one line, all of it")
            #expect(els.text(identifier: "preview.sheet.note")?.hasPrefix("Read-only preview") == true)
        }
    }

    @Test("a semicolon CSV is detected, a TSV splits on tabs, numbers are right-aligned")
    func delimiters() async throws {
        let fx = try Fixture.make(try Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            var s = try await Self.select(app, fx, "semi.csv")
            #expect(s.firstRows == [["a", "b"], ["1,5", "2"]])
            #expect(Self.preview(try await app.state()).rows["Delimiter"] == "Semicolon")
            #expect(s.json["numericFirstDataRow"].array.compactMap(\.bool) == [true, true])
            s = try await Self.select(app, fx, "rates.tsv")
            #expect(s.firstRows == [["city", "price"], ["Prishtina", "12"]])
            #expect(Self.preview(try await app.state()).rows["Delimiter"] == "Tab")
        }
    }

    @Test("a legacy Latin-1 CSV and a UTF-16 CSV show their accents")
    func encodings() async throws {
        var utf16 = Data([0xFF, 0xFE])
        for unit in "name,city\nZoë,Prishtinë\n".utf16 { utf16.append(contentsOf: [UInt8(unit & 0xFF), UInt8(unit >> 8)]) }
        let fx = try Fixture.make([
            "latin1.csv": .data(Data([0x6E, 0x61, 0x6D, 0x65, 0x3B, 0x63, 0x69, 0x74, 0x79, 0x0A, 0x4A, 0x6F, 0xE9, 0x3B, 0x4D, 0xFC, 0x6E, 0x63, 0x68, 0x65, 0x6E, 0x0A])),
            "wide.csv": .data(utf16), "bom.csv": .data(Data([0xEF, 0xBB, 0xBF]) + Data("id,name\n1,Ünal\n".utf8)),
        ])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            var s = try await Self.select(app, fx, "latin1.csv")
            #expect(s.firstRows == [["name", "city"], ["Joé", "München"]])
            #expect(Self.preview(try await app.state()).rows["Encoding"] == "Windows-1252")
            s = try await Self.select(app, fx, "wide.csv")
            #expect(s.firstRows == [["name", "city"], ["Zoë", "Prishtinë"]])
            #expect(Self.preview(try await app.state()).rows["Encoding"] == "UTF-16 LE")
            s = try await Self.select(app, fx, "bom.csv")
            #expect(s.firstRows == [["id", "name"], ["1", "Ünal"]], "the BOM is not part of the first cell")
        }
    }

    // MARK: xlsx

    @Test("an xlsx shows its first sheet, a cached formula value and a date as a date; the sheet tabs switch sheets")
    func xlsx() async throws {
        let fx = try Fixture.make(try Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            var s = try await Self.select(app, fx, "budget.xlsx")
            #expect(Self.preview(try await app.state()).renderer == "preview.sheet")
            #expect(s.sheets == ["2026 Summary", "Notes"] && s.activeSheetName == "2026 Summary")
            #expect(s.json["tabsShown"].bool == true)
            #expect(s.firstRows == [
                ["Item", "Category", "Monthly", "Due"],
                ["VPS hosting", "Infra", "20", "2023-03-15"],
                ["Email sending", "Infra", "9", "2023-03-16"],
                ["AI tools", "Tools", "40", "2023-04-01"],
                ["Total", "", "69", ""],
            ], "the Total is the formula's cached value (69), dates are dates")
            #expect(s.rows == 5 && s.columns == 4 && s.status == "5 rows × 4 columns")
            #expect(s.headerRow)
            #expect(Self.preview(try await app.state()).rows["Sheets"] == "2")

            // the second tab
            try await app.click(label: "Notes", role: "AXRadioButton")
            try await app.waitUntil("Notes is shown") { Self.sheet($0).activeSheetName == "Notes" && Self.sheet($0).state == "loaded" && Self.sheet($0).rows == 3 }
            s = Self.sheet(try await app.state())
            #expect(s.firstRows == [["Date", "Note"], ["2023-03-15", "Move hosting to the new VPS"], ["2023-03-21", "Renew domains before January"]])
            #expect(s.status == "3 rows × 2 columns")

            try await app.click(label: "2026 Summary", role: "AXRadioButton")
            try await app.waitUntil("Summary again") { Self.sheet($0).activeSheetName == "2026 Summary" && Self.sheet($0).rows == 5 }
        }
    }

    @Test("the Formulas switch shows =SUM(...) for the cell and goes back to values")
    func formulas() async throws {
        let fx = try Fixture.make(try Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            var s = try await Self.select(app, fx, "budget.xlsx")
            #expect(s.formulasAvailable && !s.showFormulas)
            try await app.click(label: "Formulas", role: "AXRadioButton")
            try await app.waitUntil("formulas shown") { Self.sheet($0).showFormulas }
            s = Self.sheet(try await app.state())
            #expect(s.firstRows[4] == ["Total", "", "=SUM(C2:C4)", ""])
            #expect(s.firstRows[1] == ["VPS hosting", "Infra", "20", "2023-03-15"], "cells without a formula keep their value")
            try await app.click(label: "Values", role: "AXRadioButton")
            try await app.waitUntil("values again") { !Self.sheet($0).showFormulas && Self.sheet($0).firstRows.count == 5 && Self.sheet($0).firstRows[4][2] == "69" }
            // a sheet with no formula has no switch
            try await app.click(label: "Notes", role: "AXRadioButton")
            try await app.waitUntil("Notes") { Self.sheet($0).activeSheetName == "Notes" && Self.sheet($0).rows == 3 }
            #expect(Self.sheet(try await app.state()).formulasAvailable == false)
        }
    }

    // MARK: ods and xls

    @Test("an ods shows its tables; formulas show their value")
    func ods() async throws {
        let fx = try Fixture.make(try Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let s = try await Self.select(app, fx, "plan.ods")
            #expect(s.sheets == ["Budget", "Second"])
            #expect(s.firstRows == [["Item", "Cost"], ["Rent", "1250"], ["Total", "1250"]])
            #expect(s.formulasAvailable)
        }
    }

    @Test("the old binary .xls says Preview not available for this format; the pane keeps its info rows")
    func xls() async throws {
        let fx = try Fixture.make(try Self.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let s = try await Self.select(app, fx, "old.xls", state: "unsupported")
            #expect(s.json["message"].string == "Preview not available for this format.")
            let p = Self.preview(try await app.state())
            #expect(p.title == "old.xls" && p.rows["Modified"] != nil, "the information below the picture is still there")
            #expect(p.actions.contains("preview.open"), "Open is one click away")
            let els = try await app.elements()
            #expect(els.contains { $0.text == "Preview not available for this format." })
        }
    }

    // MARK: broken, hostile, huge

    @Test("a damaged workbook ends in a plain sentence, and the next file previews normally")
    func broken() async throws {
        var files = try Self.tree()
        files["truncated.xlsx"] = .data(try Self.budget().prefix(300))
        files["empty.csv"] = ""
        files["wrongsheet.xlsx"] = .data(
            try Self.workbook(sheets: [("S", "<worksheet xmlns=\"\(Self.main)\"><sheetData><row r=\"1\"><c r=\"A1\"><v>1</v></row></sheetData>")]))
        let fx = try Fixture.make(files)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            for name in ["broken.xlsx", "truncated.xlsx", "wrongsheet.xlsx"] {
                try await Self.select(app, fx, name, state: "failed")
                #expect(try await app.element(identifier: "preview.message")?.text.contains("can’t be shown") == true, "\(name) says so in words")
            }
            let s = try await Self.select(app, fx, "empty.csv")
            #expect(s.rows == 0 && s.status == "Empty sheet")
            try await Self.select(app, fx, "data.csv")
            let stats = try await app.state().feature("preview-sheet")
            #expect(stats["liveRenderers"].int == 1)
        }
    }

    @Test("a workbook that names an external entity is refused and its file is never read")
    func xxe() async throws {
        let fx = try Fixture.make(["secret.txt": "TOP-SECRET-CONTENT"])
        defer { fx.delete() }
        let strings =
            "<?xml version=\"1.0\"?><!DOCTYPE sst [<!ENTITY xxe SYSTEM \"file://\(fx.path("secret.txt"))\">]><sst xmlns=\"\(Self.main)\"><si><t>&xxe;</t></si></sst>"
        let sheet = Self.sheetXML([(1, "<c r=\"A1\" t=\"s\"><v>0</v></c><c r=\"B1\" t=\"inlineStr\"><is><t>visible</t></is></c>")])
        let data = try Self.workbook(sheets: [("S", sheet)], sharedStringsXML: strings)
        try data.write(to: URL(fileURLWithPath: fx.path("xxe.xlsx")))
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.click(identifier: Self.entry(fx, "xxe.xlsx"))
            try await app.waitUntil(timeout: 10, "the hostile workbook is answered") { ["failed", "loaded"].contains(Self.sheet($0).state) && Self.preview($0).title == "xxe.xlsx" }
            let s = Self.sheet(try await app.state())
            #expect(!s.json.description.contains("TOP-SECRET"), "the entity was never resolved")
            #expect(s.state == "failed", "a workbook with entity declarations is refused")
        }
    }

    @Test("a hundred thousand rows: the table holds them all, mounts only a screenful, and opens quickly")
    func hundredThousandRows() async throws {
        var text = "id,name,amount\n"
        text.reserveCapacity(100_000 * 26)
        for i in 1...100_000 { text += "\(i),name \(i),\(i % 977)\n" }
        let fx = try Fixture.make(["big.csv": .file(text), "small.csv": .file("a,b\n1,2\n")])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let started = Date()
            let s = try await Self.select(app, fx, "big.csv", timeout: 20)
            let elapsed = Date().timeIntervalSince(started)
            #expect(s.rows == 100_001 && s.columns == 3)
            #expect(s.status == "100,001 rows × 3 columns" || s.status.hasPrefix("100"), "status: \(s.status)")
            #expect(s.lastRow == ["100000", "name 100000", "\(100_000 % 977)"])
            #expect(s.mountedRows > 0 && s.mountedRows < 80, "only the rows on screen are views: \(s.mountedRows)")
            #expect(!s.truncated)
            #expect(elapsed < 8, "opened in \(elapsed) s")
            // the gutter has room for six digits
            #expect((s.json["gutterWidth"].double ?? 0) >= 40)
        }
    }

    @Test("a file over the cell limit shows its first rows and says how many")
    func cellLimit() async throws {
        // 600,000 rows × 2 columns > 1,000,000 cells
        let line = "123456,abcdef\n"
        let fx = try Fixture.make(["wide.csv": .file(String(repeating: line, count: 600_000))])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let s = try await Self.select(app, fx, "wide.csv", timeout: 30)
            #expect(s.truncated && s.json["truncatedRows"].bool == true)
            #expect(s.status.hasPrefix("Showing the first "), "status: \(s.status)")
            #expect(s.rows > 100_000 && s.rows <= 500_000, "rows: \(s.rows)")
        }
    }

    @Test("a 70 MB file is read only up to its limit")
    func hugeFile() async throws {
        let fx = try Fixture.make(["huge.csv": "id,name\n"])
        defer { fx.delete() }
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: fx.path("huge.csv")))
        handle.seekToEndOfFile()
        let block = Data(String(repeating: "0123456789,abcdefghijklmnopqrstuvwxyz0123456789\n", count: 20_000).utf8)  // ~1 MB
        for _ in 0..<70 { handle.write(block) }
        try handle.close()
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let started = Date()
            let s = try await Self.select(app, fx, "huge.csv", timeout: 40)
            #expect(s.truncated, "70 MB is more than the 50 MB the preview reads: \(s.status)")
            #expect(s.status.hasPrefix("Showing the first "))
            #expect(Date().timeIntervalSince(started) < 25)
        }
    }

    // MARK: arrowing past

    @Test("arrowing through workbooks faster than they open stops the reads of the ones passed")
    func fastArrowing() async throws {
        var tree: [String: Fixture.Node] = [:]
        let data = try Self.budget()
        for index in 0..<25 { tree[String(format: "book-%02d.xlsx", index)] = .data(data) }
        let fx = try Fixture.make(tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_SHEET_DELAY_MS": "300"]) { app in
            try await app.click(identifier: Self.entry(fx, "book-00.xlsx"))
            try await app.waitUntil("book-00 is shown") { Self.sheet($0).state == "loaded" }
            for _ in 1..<25 { try await app.key("down") }
            try await app.waitUntil(timeout: 15, "the last book is shown") { Self.preview($0).title == "book-24.xlsx" && Self.sheet($0).state == "loaded" }
            try await app.waitUntil("the renderers stepped past are gone") { $0.feature("preview-sheet")["liveRenderers"].int == 1 }
            let stats = try await app.state().feature("preview-sheet")
            let opened = stats["opened"].int ?? -1, requests = stats["requests"].int ?? -1, cancelled = stats["cancelled"].int ?? -1
            #expect(opened >= 2 && opened <= 6, "the first and the last book, not the ones in between: \(stats)")
            #expect(cancelled >= 15, "the books arrowed past were cancelled: \(stats)")
            #expect((stats["peakInFlight"].int ?? 9) <= 2)
            #expect(stats["inFlight"].int == 0)
            #expect(requests == opened + cancelled + (stats["tables"].int ?? 0) + (stats["failed"].int ?? 0), "every request is accounted for: \(stats)")
        }
    }

    // MARK: a file that changes under the preview, and the keyboard

    /// A click on cell A1: the grid takes the keyboard.
    static func focusGrid(_ app: SuperExplorerApp) async throws {
        try await app.click(identifier: "preview.sheet.cell:A1")
        try await app.waitUntil("the grid has the keyboard") { sheet($0).json["keyboardInGrid"].bool == true }
    }

    @Test("a file saved again while it is being read on in the pane stays scrolled where it was")
    func keepsItsPlace() async throws {
        let lines = (1...500).map { "row \($0),\($0)" }.joined(separator: "\n") + "\n"
        let fx = try Fixture.make(["long.csv": .file(lines)])
        defer { fx.delete() }
        // the delay makes the second read outlast anything that does not wait for it
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_SHEET_DELAY_MS": "300"]) { app in
            try await Self.select(app, fx, "long.csv")
            try await Self.focusGrid(app)
            try await app.key("end")
            try await app.waitUntil("scrolled to the end") { Self.sheet($0).json["visibleRowNumbers"].array.compactMap(\.int).contains(500) }
            try fx.write("long.csv", lines + "row 501,501\n")
            try await app.waitUntil(timeout: 60, "the new row is read") { Self.sheet($0).rows == 501 }  // FSEvents lags on a busy Mac
            try await Task.sleep(for: .milliseconds(500))
            let visible = Self.sheet(try await app.state()).json["visibleRowNumbers"].array.compactMap(\.int)
            #expect((visible.first ?? 0) > 400, "still at the end of the file: \(visible)")
        }
    }

    @Test("a workbook that breaks while the grid has the keyboard gives it back to the list")
    func keyboardBackFromABrokenFile() async throws {
        let fx = try Fixture.make(["a.xlsx": .data(try Self.budget()), "b.txt": "two"])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.select(app, fx, "a.xlsx")
            try await Self.focusGrid(app)
            try fx.write("a.xlsx", "this is not a zip file any more")
            try await app.waitUntil(timeout: 60, "the message") { Self.sheet($0).state == "failed" }
            try await app.key("down")
            try await app.waitUntil("↓ moves the list's selection") { Self.preview($0).title == "b.txt" }
        }
    }

    @Test("in Formulas mode another sheet's columns are as wide as its formulas")
    func formulaWidthsOnEverySheet() async throws {
        let long = "<c r=\"A1\"><f>SUM(B1:B1)+SUM(C1:C1)+SUM(D1:D1)+SUM(E1:E1)</f><v>1</v></c>"
        let xml = Self.sheetXML([(1, long)])
        let fx = try Fixture.make(["two.xlsx": .data(try Self.workbook(sheets: [("One", xml), ("Two", xml)]))])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.select(app, fx, "two.xlsx")
            try await app.click(label: "Formulas", role: "AXRadioButton")
            try await app.waitUntil("formulas shown") { Self.sheet($0).showFormulas }
            try await app.click(label: "Two", role: "AXRadioButton")
            try await app.waitUntil("Two is shown") { Self.sheet($0).activeSheetName == "Two" && Self.sheet($0).state == "loaded" }
            let s = Self.sheet(try await app.state())
            #expect(s.showFormulas)
            let width = s.json["columnWidths"].array.first?.double ?? 0
            #expect(width > 150, "the column fits the formula, not the value 1: \(width)")
        }
    }

    // MARK: the look

    @Test("light mode: the budget workbook in the pane, and a CSV")
    func lightScreenshot() async throws { try await screenshotRun(.light, suffix: "") }

    @Test("dark mode: the same, dark")
    func darkScreenshot() async throws { try await screenshotRun(.dark, suffix: "-dark") }

    private func screenshotRun(_ appearance: Appearance, suffix: String) async throws {
        let fx = try Fixture.make(try Self.tree())
        let home = try Fixture.makeHome(["Projects": .folder])
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, appearance: appearance) { app in
            try await Self.select(app, fx, "budget.xlsx")
            try await Task.sleep(for: .milliseconds(400))
            let file = try await P1_PreviewPaneTests.shoot(app, "P5-preview-sheets\(suffix)")
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
            #expect(size > 20_000, "the screenshot at \(file.path) looks empty")
            try await Self.select(app, fx, "data.csv")
            try await Task.sleep(for: .milliseconds(300))
            _ = try await P1_PreviewPaneTests.shoot(app, "P5-preview-csv\(suffix)")
            try await Self.select(app, fx, "old.xls", state: "unsupported")
            try await Task.sleep(for: .milliseconds(300))
            _ = try await P1_PreviewPaneTests.shoot(app, "P5-preview-xls\(suffix)")
        }
    }
}
