import Foundation
import Synchronization

/// An opened spreadsheet file: its sheets by name, and each sheet's table read when it is asked for. `open` is cheap (a CSV is read
/// whole up to its limit; an .xlsx reads only its small parts; an .ods is one pass over `content.xml`), and every call is
/// synchronous and blocking — call it from a `@concurrent` function, never the main thread, and pass a `cancel` that says when the
/// selection moved on.
public final class SheetWorkbook: Sendable {
    public let format: SheetFormat
    /// The visible sheets, in order (a CSV has one, named after the file).
    public let sheetNames: [String]
    /// A CSV / TSV's delimiter and encoding, for the info line.
    public let delimiter: Character?
    public let encoding: SheetTextEncoding?

    private let source: Source
    private let limits: SheetLimits

    private enum Source: Sendable {
        case ready([SheetTable])
        case xlsx(XLSXSource)
    }

    private final class XLSXSource: Sendable {
        let url: URL
        let layout: XLSXLayout
        let locale: Locale
        /// The indexes into `layout.sheets` of the visible sheets.
        let visible: [Int]
        let cache = Mutex<Cache>(Cache())
        struct Cache {
            var strings: [String]?
            var styles: XLSXStyles?
        }
        init(url: URL, layout: XLSXLayout, visible: [Int], locale: Locale) {
            self.locale = locale
            self.url = url
            self.layout = layout
            self.visible = visible
        }
    }

    private init(
        format: SheetFormat, sheetNames: [String], delimiter: Character? = nil, encoding: SheetTextEncoding? = nil, source: Source,
        limits: SheetLimits
    ) {
        self.format = format
        self.sheetNames = sheetNames
        self.delimiter = delimiter
        self.encoding = encoding
        self.source = source
        self.limits = limits
    }

    // MARK: opening

    public static func open(url: URL, format: SheetFormat, locale: Locale = .current, cancel: SheetCancel = .never) throws -> SheetWorkbook {
        guard format.isReadable else { throw SheetError.unsupported }
        // only a file: opening a named pipe called "data.csv" waits for a writer that never comes (and holds one of the two
        // reading slots for good), and a device has no end
        var info = stat()
        guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw SheetError.unreadable }
        switch format {
        case .csv, .tsv: return try openText(url: url, format: format, cancel: cancel)
        case .xlsx: return try openXLSX(url: url, locale: locale, cancel: cancel)
        case .ods: return try openODS(url: url, cancel: cancel)
        case .xls: throw SheetError.unsupported
        }
    }

    private static func openText(url: URL, format: SheetFormat, cancel: SheetCancel) throws -> SheetWorkbook {
        let limits = SheetLimits.text
        let decoded = try readText(url: url, limits: limits, cancel: cancel)
        // (the file's bytes are gone by here: only the text is in memory while it is parsed)
        let name = url.deletingPathExtension().lastPathComponent
        let parsed = try SheetCSV.parse(
            text: decoded.text, name: name, delimiter: format == .tsv ? "\t" : nil, limits: limits, inputTruncated: decoded.cut, cancel: cancel)
        return SheetWorkbook(
            format: format, sheetNames: [name], delimiter: parsed.delimiter, encoding: decoded.encoding, source: .ready([parsed.table]),
            limits: limits)
    }

    /// The text of a CSV / TSV — never the whole file: at most `maxSheetBytes`, read in 4 MB pieces so a cancel is noticed.
    private static func readText(url: URL, limits: SheetLimits, cancel: SheetCancel) throws -> (text: String, encoding: SheetTextEncoding, cut: Bool) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw SheetError.unreadable }
        defer { try? handle.close() }
        var data = Data()
        var cut = false
        do {
            if let size = try? handle.seekToEnd() {
                data.reserveCapacity(Int(min(size, UInt64(limits.maxSheetBytes))))
                try handle.seek(toOffset: 0)
            }
            var ended = false
            while !ended, data.count < limits.maxSheetBytes {
                if cancel() { throw SheetError.cancelled }
                // (a piece `FileHandle` hands out is autoreleased: without a pool of its own every piece — the whole 50 MB —
                // would stay in memory until the thread's pool is emptied, some time after the table is on screen)
                try autoreleasepool {
                    guard let piece = try handle.read(upToCount: min(4 * 1024 * 1024, limits.maxSheetBytes - data.count)), !piece.isEmpty else {
                        ended = true
                        return
                    }
                    data.append(piece)
                }
            }
            if data.count >= limits.maxSheetBytes { cut = try autoreleasepool { try handle.read(upToCount: 1)?.isEmpty == false } }
        } catch let error as SheetError {
            throw error
        } catch {
            throw SheetError.unreadable
        }
        let decoded = SheetTextDecoding.decode(data, truncated: cut)
        return (decoded.text, decoded.encoding, cut)
    }

    private static func openXLSX(url: URL, locale: Locale, cancel: SheetCancel) throws -> SheetWorkbook {
        let limits = SheetLimits.xml
        let zip = try openZip(url)
        let layout = try SheetXLSX.layout(of: zip, limits: limits, cancel: cancel)
        var visible = layout.sheets.indices.filter { !layout.sheets[$0].hidden }
        if visible.isEmpty { visible = Array(layout.sheets.indices) }
        let source = XLSXSource(url: url, layout: layout, visible: visible, locale: locale)
        return SheetWorkbook(format: .xlsx, sheetNames: visible.map { layout.sheets[$0].name }, source: .xlsx(source), limits: limits)
    }

    private static func openODS(url: URL, cancel: SheetCancel) throws -> SheetWorkbook {
        let limits = SheetLimits.xml
        let zip = try openZip(url)
        let tables = try SheetODS.tables(in: zip, limits: limits, cancel: cancel)
        return SheetWorkbook(format: .ods, sheetNames: tables.map(\.name), source: .ready(tables), limits: limits)
    }

    /// A ZIP, or an old Office / encrypted container that only looks like one.
    private static func openZip(_ url: URL) throws -> SheetZipArchive {
        do { return try SheetZipArchive(url: url) } catch SheetError.damaged {
            // an Office file protected with a password is an OLE compound file, not a ZIP
            if let handle = try? FileHandle(forReadingFrom: url), let head = try? handle.read(upToCount: 8), head.starts(with: [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) {
                try? handle.close()
                throw SheetError.passwordProtected
            }
            throw SheetError.damaged
        }
    }

    // MARK: sheets

    /// The table of sheet `index` of `sheetNames`.
    public func table(at index: Int, cancel: SheetCancel = .never) throws -> SheetTable {
        guard sheetNames.indices.contains(index) else { throw SheetError.damaged }
        switch source {
        case .ready(let tables):
            return tables[index]
        case .xlsx(let xlsx):
            let zip = try Self.openZip(xlsx.url)
            let strings = try cachedStrings(xlsx, zip: zip, cancel: cancel)
            let styles = try cachedStyles(xlsx, zip: zip, cancel: cancel)
            let sheet = xlsx.layout.sheets[xlsx.visible[index]]
            return try SheetXLSX.table(
                named: sheet.name, in: zip, path: sheet.path, layout: xlsx.layout, strings: strings,
                formats: XLSXFormats(styles: styles, date1904: xlsx.layout.date1904, locale: xlsx.locale), limits: limits, cancel: cancel)
        }
    }

    private func cachedStrings(_ xlsx: XLSXSource, zip: SheetZipArchive, cancel: SheetCancel) throws -> [String] {
        if let strings = xlsx.cache.withLock({ $0.strings }) { return strings }
        let strings = try SheetXLSX.sharedStrings(in: zip, layout: xlsx.layout, limits: limits, cancel: cancel)
        xlsx.cache.withLock { $0.strings = strings }
        return strings
    }

    private func cachedStyles(_ xlsx: XLSXSource, zip: SheetZipArchive, cancel: SheetCancel) throws -> XLSXStyles {
        if let styles = xlsx.cache.withLock({ $0.styles }) { return styles }
        let styles = try SheetXLSX.styles(in: zip, layout: xlsx.layout, limits: limits, cancel: cancel)
        xlsx.cache.withLock { $0.styles = styles }
        return styles
    }
}
