import Foundation

/// CSV / TSV, RFC 4180 and the habits of the files that exist in practice: quoted fields with embedded delimiters and
/// newlines, `""` for a quote inside quotes, CRLF / LF / lone CR records, a ragged last line, a trailing newline that
/// is not a record, Excel's `sep=;` first line, and a delimiter detected from the file's own first lines.
public enum SheetCSV {
    public struct Parsed: Sendable {
        public var table: SheetTable
        public var delimiter: Character
    }

    /// The characters a delimited file is split on, in the order a tie prefers them.
    static let candidates: [UInt8] = [UInt8(ascii: ","), UInt8(ascii: ";"), UInt8(ascii: "\t"), UInt8(ascii: "|")]

    private static let quote = UInt8(ascii: "\"")
    private static let lineFeed = UInt8(ascii: "\n")
    private static let carriageReturn = UInt8(ascii: "\r")

    /// Parse `text`. `delimiter` nil = detect it from the first records.
    /// - Parameter inputTruncated: `text` is the first part of a bigger file: its last record may be cut, so it is dropped and the
    ///   table says it stops early.
    public static func parse(
        text: String, name: String, delimiter: Character? = nil, limits: SheetLimits = .text, inputTruncated: Bool = false,
        cancel: SheetCancel = .never
    ) throws -> Parsed {
        var text = text
        let delimiterByte = delimiter?.asciiValue
        return try text.withUTF8 { buffer in
            try parse(bytes: buffer, name: name, delimiter: delimiterByte, limits: limits, inputTruncated: inputTruncated, cancel: cancel)
        }
    }

    static func parse(
        bytes: UnsafeBufferPointer<UInt8>, name: String, delimiter requested: UInt8?, limits: SheetLimits, inputTruncated: Bool,
        cancel: SheetCancel
    ) throws -> Parsed {
        var start = 0
        var delimiter = requested
        // Excel's "sep=;" first line names the delimiter and is not data
        if let sep = separatorDirective(bytes) {
            if delimiter == nil { delimiter = sep.delimiter }
            start = sep.length
        }
        let chosen = delimiter ?? detectDelimiter(bytes, from: start)
        var table = SheetTable(name: name)
        var rows: [[SheetCell]] = []
        var cellCount = 0
        var widest = 0
        var scratch: [UInt8] = []
        var i = start
        let n = bytes.count
        var recordsSinceCheck = 0

        records: while i < n {
            var row: [SheetCell] = []
            fields: while true {
                // one field, starting at i (which may be n: an empty field after a trailing delimiter)
                let text: String
                if i < n, bytes[i] == quote {
                    i += 1
                    scratch.removeAll(keepingCapacity: true)
                    while i < n {
                        let b = bytes[i]
                        if b == quote {
                            if i + 1 < n, bytes[i + 1] == quote {
                                scratch.append(quote)
                                i += 2
                                continue
                            }
                            i += 1
                            break
                        }
                        scratch.append(b)
                        i += 1
                    }
                    // text after the closing quote and before the delimiter: kept, as a spreadsheet would
                    while i < n, bytes[i] != chosen, bytes[i] != lineFeed, bytes[i] != carriageReturn {
                        scratch.append(bytes[i])
                        i += 1
                    }
                    text = String(decoding: scratch, as: UTF8.self)
                } else {
                    let fieldStart = i
                    while i < n, bytes[i] != chosen, bytes[i] != lineFeed, bytes[i] != carriageReturn { i += 1 }
                    text = String(decoding: UnsafeBufferPointer(rebasing: bytes[fieldStart..<i]), as: UTF8.self)
                }
                if row.count < limits.maxColumns {
                    let clipped = limits.clip(text)
                    row.append(SheetCell(text: clipped, isNumeric: looksNumeric(clipped)))
                } else {
                    table.truncation.insert(.columns)
                }
                if i < n, bytes[i] == chosen {
                    i += 1
                    continue fields
                }
                break fields
            }
            // the record ends at a line break or the end of the data
            if i < n {
                if bytes[i] == carriageReturn, i + 1 < n, bytes[i + 1] == lineFeed { i += 2 } else { i += 1 }
            } else if inputTruncated {
                // the data stopped inside this record (maybe inside a quoted field): it is not a whole record
                table.truncation.insert(.rows)
                break records
            }
            while let last = row.last, last.isEmpty { row.removeLast() }
            let nonEmpty = row.count
            rows.append(row)
            widest = max(widest, nonEmpty)
            cellCount += nonEmpty
            if rows.count >= limits.maxRows || cellCount >= limits.maxCells {
                if i < n { table.truncation.insert(.rows) }
                break records
            }
            recordsSinceCheck += 1
            if recordsSinceCheck >= 4096 {
                recordsSinceCheck = 0
                if cancel() { throw SheetError.cancelled }
            }
        }
        if inputTruncated { table.truncation.insert(.rows) }
        while let last = rows.last, last.isEmpty { rows.removeLast() }
        table.rows = rows
        table.columnCount = widest
        return Parsed(table: table, delimiter: Character(UnicodeScalar(chosen)))
    }

    // MARK: delimiter

    /// `sep=;` (any single character) alone on the first line.
    static func separatorDirective(_ bytes: UnsafeBufferPointer<UInt8>) -> (delimiter: UInt8, length: Int)? {
        guard bytes.count >= 5, bytes[0] == UInt8(ascii: "s"), bytes[1] == UInt8(ascii: "e"), bytes[2] == UInt8(ascii: "p"),
            bytes[3] == UInt8(ascii: "=")
        else { return nil }
        let delimiter = bytes[4]
        guard delimiter != lineFeed, delimiter != carriageReturn, delimiter != quote else { return nil }
        var i = 5
        if i < bytes.count, bytes[i] == carriageReturn { i += 1 }
        guard i == bytes.count || bytes[i] == lineFeed else { return nil }
        if i < bytes.count { i += 1 }
        return (delimiter, i)
    }

    /// The candidate that splits the first records into the same number of fields most often (quoted delimiters do not count);
    /// a comma when none does. `;` wins over `,` for a European export whose numbers use a decimal comma, because the comma's
    /// counts differ from line to line.
    static func detectDelimiter(_ bytes: UnsafeBufferPointer<UInt8>, from start: Int = 0) -> UInt8 {
        let sampleEnd = min(bytes.count, start + 64 * 1024)
        var counts = [[Int]](repeating: [], count: candidates.count)
        var current = [Int](repeating: 0, count: candidates.count)
        var inQuotes = false
        var atFieldStart = true
        var records = 0
        var i = start
        while i < sampleEnd, records < 40 {
            let b = bytes[i]
            if inQuotes {
                if b == quote {
                    if i + 1 < sampleEnd, bytes[i + 1] == quote { i += 1 } else { inQuotes = false }
                }
            } else if b == quote, atFieldStart {
                inQuotes = true
                atFieldStart = false
            } else if b == lineFeed || b == carriageReturn {
                if b == carriageReturn, i + 1 < sampleEnd, bytes[i + 1] == lineFeed { i += 1 }
                for c in candidates.indices {
                    counts[c].append(current[c])
                    current[c] = 0
                }
                records += 1
                atFieldStart = true
            } else if let index = candidates.firstIndex(of: b) {
                current[index] += 1
                atFieldStart = true
            } else {
                atFieldStart = false
            }
            i += 1
        }
        // a file of one line without a line break
        if records == 0 { for c in candidates.indices { counts[c].append(current[c]) } }

        var best = candidates[0]
        var bestFrequency = 0
        var bestCount = 0
        for (index, candidate) in candidates.enumerated() {
            var histogram: [Int: Int] = [:]
            for count in counts[index] where count > 0 { histogram[count, default: 0] += 1 }
            guard let top = histogram.max(by: { ($0.value, $0.key) < ($1.value, $1.key) }) else { continue }
            if top.value > bestFrequency || (top.value == bestFrequency && top.key > bestCount) {
                best = candidate
                bestFrequency = top.value
                bestCount = top.key
            }
        }
        return best
    }

    // MARK: numbers

    /// Does this field read as a number (optional sign, digits with one decimal point or comma and grouping, an exponent, a
    /// trailing percent sign)? Such cells are right-aligned.
    static func looksNumeric(_ text: String) -> Bool {
        var digits = 0
        var separators = 0
        var sawExponent = false
        var sawPercent = false
        var first = true
        var previousWasExponent = false
        var previousWasSeparator = false
        for byte in text.utf8 {
            defer { first = false }
            let isSeparator = byte == UInt8(ascii: ".") || byte == UInt8(ascii: ",")
            if isSeparator, previousWasSeparator { return false }  // "1..2"
            previousWasSeparator = isSeparator
            switch byte {
            case 48...57:
                if sawPercent { return false }
                digits += 1
                previousWasExponent = false
            case UInt8(ascii: "+"), UInt8(ascii: "-"):
                if !(first || previousWasExponent) { return false }
            case UInt8(ascii: "."), UInt8(ascii: ","):
                if sawExponent || sawPercent { return false }
                separators += 1
                previousWasExponent = false
            case UInt8(ascii: "e"), UInt8(ascii: "E"):
                if sawExponent || digits == 0 || sawPercent { return false }
                sawExponent = true
                previousWasExponent = true
            case UInt8(ascii: "%"):
                if sawPercent || digits == 0 { return false }
                sawPercent = true
            case UInt8(ascii: " "):
                return false
            default:
                return false
            }
        }
        return digits > 0 && !previousWasExponent && !previousWasSeparator
    }
}

/// Asked every few thousand rows / elements by every reader: `true` = the selection moved on, stop.
public struct SheetCancel: Sendable {
    private let check: @Sendable () -> Bool
    public init(_ check: @escaping @Sendable () -> Bool) { self.check = check }
    public func callAsFunction() -> Bool { check() }
    public static let never = SheetCancel { false }
}
