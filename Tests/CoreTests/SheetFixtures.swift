import Foundation

@testable import SuperExplorerCore

/// Spreadsheet files built for the tests: an .xlsx is XML strings written to a folder and zipped with `/usr/bin/zip`.
enum SheetFixtures {
    /// A fresh folder under `/private/tmp` (removed by `remove`).
    static func folder() throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp/se-p5-core-\(UUID().uuidString.lowercased().prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }

    /// Zip `files` (path → text) into `archive`. `store` = method 0 (no compression).
    @discardableResult
    static func zip(_ files: [String: String], to archive: URL, store: Bool = false) throws -> URL {
        let staging = archive.deletingLastPathComponent().appendingPathComponent("stage-\(UUID().uuidString.lowercased().prefix(6))")
        defer { try? FileManager.default.removeItem(at: staging) }
        for (path, text) in files {
            let file = staging.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        try? FileManager.default.removeItem(at: archive)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = staging
        process.arguments = ["-X", "-q", "-D", "-r", store ? "-0" : "-6", archive.path, "."]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        return archive
    }

    // MARK: xlsx

    struct Sheet {
        var name: String
        var xml: String
        var hidden = false
    }

    static let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    static let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    /// `<c>` cells for a worksheet; `rows` is `[(row number, cells xml)]`.
    static func worksheet(_ rows: [(Int, String)], extra: String = "") -> String {
        let body = rows.map { "<row r=\"\($0.0)\">\($0.1)</row>" }.joined()
        return "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><worksheet xmlns=\"\(main)\"><sheetData>\(body)</sheetData>\(extra)</worksheet>"
    }

    /// A whole workbook: sheets, shared strings, styles (`cellXfs` number format ids + custom codes), the date system.
    static func xlsx(
        at archive: URL, sheets: [Sheet], sharedStrings: [String] = [], numFmtIDs: [Int] = [0], customFormats: [Int: String] = [:],
        date1904: Bool = false, extraFiles: [String: String] = [:], rawSharedStrings: String? = nil
    ) throws -> URL {
        var files: [String: String] = [:]
        files["[Content_Types].xml"] =
            "<?xml version=\"1.0\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"xml\" ContentType=\"application/xml\"/></Types>"
        files["_rels/.rels"] =
            "<?xml version=\"1.0\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"\(rel)/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>"
        let sheetTags = sheets.enumerated().map { i, s in
            "<sheet name=\"\(s.name)\" sheetId=\"\(i + 1)\" \(s.hidden ? "state=\"hidden\" " : "")r:id=\"rId\(i + 1)\"/>"
        }.joined()
        files["xl/workbook.xml"] =
            "<?xml version=\"1.0\"?><workbook xmlns=\"\(main)\" xmlns:r=\"\(rel)\"><workbookPr\(date1904 ? " date1904=\"1\"" : "")/><sheets>\(sheetTags)</sheets></workbook>"
        var relTags = sheets.indices.map { "<Relationship Id=\"rId\($0 + 1)\" Type=\"\(rel)/worksheet\" Target=\"worksheets/sheet\($0 + 1).xml\"/>" }
        relTags.append("<Relationship Id=\"rIdS\" Type=\"\(rel)/sharedStrings\" Target=\"sharedStrings.xml\"/>")
        relTags.append("<Relationship Id=\"rIdT\" Type=\"\(rel)/styles\" Target=\"styles.xml\"/>")
        files["xl/_rels/workbook.xml.rels"] =
            "<?xml version=\"1.0\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(relTags.joined())</Relationships>"
        for (i, sheet) in sheets.enumerated() { files["xl/worksheets/sheet\(i + 1).xml"] = sheet.xml }
        let items = sharedStrings.map { "<si><t xml:space=\"preserve\">\($0)</t></si>" }.joined()
        files["xl/sharedStrings.xml"] =
            rawSharedStrings ?? "<?xml version=\"1.0\"?><sst xmlns=\"\(main)\" count=\"\(sharedStrings.count)\" uniqueCount=\"\(sharedStrings.count)\">\(items)</sst>"
        let fmts = customFormats.sorted { $0.key < $1.key }.map { "<numFmt numFmtId=\"\($0.key)\" formatCode=\"\($0.value)\"/>" }.joined()
        let xfs = numFmtIDs.map { "<xf numFmtId=\"\($0)\"/>" }.joined()
        files["xl/styles.xml"] =
            "<?xml version=\"1.0\"?><styleSheet xmlns=\"\(main)\"><numFmts count=\"\(customFormats.count)\">\(fmts)</numFmts><cellStyleXfs count=\"1\"><xf numFmtId=\"0\"/></cellStyleXfs><cellXfs count=\"\(numFmtIDs.count)\">\(xfs)</cellXfs></styleSheet>"
        for (path, text) in extraFiles { files[path] = text }
        return try zip(files, to: archive)
    }

    /// The tutorial workbook: "Summary" with text, numbers, a formula with a cached value and a date; "Notes" with strings.
    static func budget(at archive: URL) throws -> URL {
        let summary = worksheet([
            (1, "<c r=\"A1\" t=\"s\"><v>0</v></c><c r=\"B1\" t=\"s\"><v>1</v></c><c r=\"C1\" t=\"s\"><v>2</v></c>"),
            (2, "<c r=\"A2\" t=\"s\"><v>3</v></c><c r=\"B2\" s=\"1\"><v>19.5</v></c><c r=\"C2\" s=\"2\"><v>45000</v></c>"),
            (3, "<c r=\"A3\" t=\"s\"><v>4</v></c><c r=\"B3\" s=\"1\"><v>4.25</v></c><c r=\"C3\" s=\"2\"><v>45001</v></c>"),
            (4, "<c r=\"A4\" t=\"s\"><v>5</v></c><c r=\"B4\" s=\"1\"><f>SUM(B2:B3)</f><v>23.75</v></c>"),
        ])
        let notes = worksheet([
            (1, "<c r=\"A1\" t=\"s\"><v>6</v></c>"),
            (2, "<c r=\"A2\" t=\"inlineStr\"><is><t>inline note</t></is></c><c r=\"B2\" t=\"b\"><v>1</v></c><c r=\"C2\" t=\"e\"><v>#DIV/0!</v></c>"),
        ])
        return try xlsx(
            at: archive, sheets: [Sheet(name: "2026 Summary", xml: summary), Sheet(name: "Notes", xml: notes)],
            sharedStrings: ["Item", "Monthly", "Due", "VPS hosting", "Domains", "Total", "Remember"], numFmtIDs: [0, 4, 164],
            customFormats: [164: "yyyy\\-mm\\-dd"])
    }

    static let english = Locale(identifier: "en_US_POSIX")
}
