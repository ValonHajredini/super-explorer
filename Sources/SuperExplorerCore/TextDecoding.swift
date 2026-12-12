import Foundation

// Reading a text file for the preview (Hap's `textFile.ts`): which bytes are text, which encoding, how many lines, and what the
// preview shows of a file that is too big. Pure: the app reads the first bytes off the main thread and hands them to `build`.

public enum TextEncoding: String, Sendable {
    case utf8 = "UTF-8"
    case utf16LE = "UTF-16 LE"
    case utf16BE = "UTF-16 BE"
    case utf32LE = "UTF-32 LE"
    case utf32BE = "UTF-32 BE"
    /// Windows' Latin-1 (it only differs from ISO Latin-1 where that has control characters — the curly quotes and the euro sign).
    case latin1 = "Latin-1"
}

public enum TextDecoding {
    /// How much of a file the preview reads (macOS' own megabyte: "Showing the first 1 MB" is literally true).
    public static let maxBytes = 1_000_000
    /// The most lines it shows (a megabyte of newlines is a million lines, which no text view should be handed).
    public static let maxLines = 20_000
    /// A line longer than this is cut and ends in "…": one 900 KB line (a minified bundle) would otherwise take a text view seconds to wrap.
    public static let maxLineLength = 4_000
    /// How much of the start the binary check looks at.
    static let sniffBytes = 8_192

    // MARK: binary or text

    /// The byte-order mark at the start, with the encoding it announces and how long it is.
    static func byteOrderMark(_ b: [UInt8]) -> (encoding: TextEncoding, length: Int)? {
        if b.count >= 4, b[0] == 0xFF, b[1] == 0xFE, b[2] == 0, b[3] == 0 { return (.utf32LE, 4) }
        if b.count >= 4, b[0] == 0, b[1] == 0, b[2] == 0xFE, b[3] == 0xFF { return (.utf32BE, 4) }
        if b.count >= 3, b[0] == 0xEF, b[1] == 0xBB, b[2] == 0xBF { return (.utf8, 3) }
        if b.count >= 2, b[0] == 0xFF, b[1] == 0xFE { return (.utf16LE, 2) }
        if b.count >= 2, b[0] == 0xFE, b[1] == 0xFF { return (.utf16BE, 2) }
        return nil
    }

    /// Is this the start of a file that is not text? A NUL byte in the first 8 KB, or a good many other control bytes, says so; a
    /// UTF-16 / UTF-32 file with its byte-order mark is full of NULs and is text.
    public static func looksBinary(_ bytes: [UInt8]) -> Bool {
        if byteOrderMark(bytes) != nil { return false }
        let sample = bytes.prefix(sniffBytes)
        guard !sample.isEmpty else { return false }
        var control = 0
        for byte in sample {
            if byte == 0 { return true }
            // tab, line feed, form feed, carriage return, escape (terminal logs) are text
            if byte < 0x20, byte != 0x09, byte != 0x0A, byte != 0x0C, byte != 0x0D, byte != 0x1B { control += 1 }
            if byte == 0x7F { control += 1 }
        }
        return control * 10 > sample.count  // more than 10 % control bytes
    }

    // MARK: decoding

    public struct Decoded: Equatable, Sendable {
        public var text: String
        public var encoding: TextEncoding
    }

    /// The bytes as text: UTF-8 (a byte-order mark is dropped), UTF-16 / UTF-32 when the file starts with their mark, and Latin-1 when
    /// the bytes are not valid UTF-8. `cutShort` = the bytes are only the start of a longer file, so a multi-byte character the cut
    /// went through is left out instead of making the whole file look like it is not UTF-8.
    public static func decode(_ bytes: [UInt8], cutShort: Bool = false) -> Decoded {
        if let mark = byteOrderMark(bytes) {
            var body = Array(bytes.dropFirst(mark.length))
            switch mark.encoding {
            case .utf16LE, .utf16BE:
                if body.count % 2 == 1 { body.removeLast() }  // a cut through a code unit
                let encoding: String.Encoding = mark.encoding == .utf16LE ? .utf16LittleEndian : .utf16BigEndian
                if let text = String(data: Data(body), encoding: encoding) { return Decoded(text: text, encoding: mark.encoding) }
                // an unpaired surrogate: lossy, but readable
                let units = stride(from: 0, to: body.count, by: 2).map { i -> UInt16 in
                    let pair = (UInt16(body[i]), UInt16(body[i + 1]))
                    return mark.encoding == .utf16LE ? pair.0 | pair.1 << 8 : pair.1 | pair.0 << 8
                }
                return Decoded(text: String(decoding: units, as: UTF16.self), encoding: mark.encoding)
            case .utf32LE, .utf32BE:
                body.removeLast(body.count % 4)
                let encoding: String.Encoding = mark.encoding == .utf32LE ? .utf32LittleEndian : .utf32BigEndian
                let text = String(data: Data(body), encoding: encoding) ?? String(decoding: body, as: UTF8.self)
                return Decoded(text: text, encoding: mark.encoding)
            default:
                body = trimmedToWholeCharacters(body, cutShort: cutShort)
                return Decoded(text: String(decoding: body, as: UTF8.self), encoding: .utf8)
            }
        }
        let body = trimmedToWholeCharacters(bytes, cutShort: cutShort)
        if let text = String(data: Data(body), encoding: .utf8) { return Decoded(text: text, encoding: .utf8) }
        // not UTF-8: what a Windows editor wrote. CP1252 leaves five bytes undefined; ISO Latin-1 has all of them.
        if let text = String(data: Data(body), encoding: .windowsCP1252) { return Decoded(text: text, encoding: .latin1) }
        return Decoded(text: String(data: Data(body), encoding: .isoLatin1) ?? "", encoding: .latin1)
    }

    /// `bytes` without a UTF-8 sequence that the end cut in half (at most three bytes).
    static func trimmedToWholeCharacters(_ bytes: [UInt8], cutShort: Bool) -> [UInt8] {
        guard cutShort, !bytes.isEmpty else { return bytes }
        // look back over at most 3 continuation bytes (10xxxxxx) for the lead byte of the last sequence
        var index = bytes.count - 1
        var continuation = 0
        while index >= 0, bytes[index] & 0xC0 == 0x80, continuation < 3 {
            index -= 1
            continuation += 1
        }
        guard index >= 0 else { return bytes }
        let lead = bytes[index]
        let needed: Int
        switch lead {
        case 0xC0...0xDF: needed = 1
        case 0xE0...0xEF: needed = 2
        case 0xF0...0xF7: needed = 3
        default: return bytes  // ASCII or a stray byte: nothing was cut
        }
        return continuation < needed ? Array(bytes[..<index]) : bytes
    }

    // MARK: the model

    /// What the preview shows of a file.
    public enum Content: Equatable, Sendable {
        case empty
        case binary
        case text
    }

    public struct Model: Equatable, Sendable {
        public var content: Content
        public var encoding: TextEncoding
        /// The text to show: the lines joined with "\n" (no trailing newline), at most `maxLines` of them, each at most `maxLineLength` long.
        public var text: String
        /// Lines in what was read (a lower bound when `byteLimited`). A shown line is never counted twice for a long line that was cut.
        public var lineCount: Int
        /// Lines in `text`.
        public var shownLines: Int
        /// The file is bigger than what was read.
        public var byteLimited: Bool
        /// More lines were read than are shown.
        public var lineLimited: Bool
        /// Lines that were longer than `maxLineLength`.
        public var linesCut: Int

        public var isTruncated: Bool { byteLimited || lineLimited }
    }

    /// The model for the first bytes of a file. `fileSize` is the whole file's size: when it is more than what was read, the last
    /// line may be cut in half and is dropped.
    public static func build(bytes: [UInt8], fileSize: Int64) -> Model {
        if bytes.isEmpty && fileSize <= 0 {
            return Model(content: .empty, encoding: .utf8, text: "", lineCount: 0, shownLines: 0, byteLimited: false, lineLimited: false, linesCut: 0)
        }
        if looksBinary(bytes) {
            return Model(content: .binary, encoding: .utf8, text: "", lineCount: 0, shownLines: 0, byteLimited: false, lineLimited: false, linesCut: 0)
        }
        let byteLimited = fileSize > Int64(bytes.count)
        let decoded = decode(bytes, cutShort: byteLimited)
        var lines = splitLines(decoded.text)
        if byteLimited, lines.count > 1 { lines.removeLast() }  // the last line is probably cut in half
        let lineLimited = lines.count > maxLines
        let shown = lineLimited ? Array(lines.prefix(maxLines)) : lines
        var cut = 0
        let capped = shown.map { line -> String in
            guard line.utf8.count > maxLineLength else { return line }  // every Character is at least one byte: short lines are short
            guard line.count > maxLineLength else { return line }
            cut += 1
            return String(line.prefix(maxLineLength)) + "…"
        }
        return Model(
            content: shown.isEmpty ? .empty : .text, encoding: decoded.encoding, text: capped.joined(separator: "\n"),
            lineCount: lines.count, shownLines: capped.count, byteLimited: byteLimited, lineLimited: lineLimited, linesCut: cut)
    }

    /// Lines of a text (LF, CRLF, CR); a trailing newline does not add an empty last line.
    public static func splitLines(_ text: String) -> [String] {
        if text.isEmpty { return [] }
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline }).map(String.init)
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    // MARK: the words

    /// "Showing the first 1 MB" / "Showing the first 20,000 lines" — `nil` when everything is shown.
    public static func truncationNote(_ model: Model) -> String? {
        if model.byteLimited { return String(localized: "Showing the first \(Formatting.formatSize(Int64(maxBytes)))") }
        if model.lineLimited { return String(localized: "Showing the first \(maxLines.formatted()) lines") }
        return nil
    }

    /// The value of the "Lines" row: "186", and "20,431+" when the file is longer than what was read (a file that was read whole but
    /// shows only its first 20,000 lines still knows how long it is: "30,000").
    public static func linesLabel(_ model: Model) -> String {
        model.lineCount.formatted() + (model.byteLimited ? "+" : "")
    }
}

// MARK: - reading the file

/// Reads the first bytes of a regular file. Never more than `maxBytes` (a 2 GB log is not read whole), never from something that is
/// not a regular file (a named pipe would block for ever), and a file that cannot be opened is an error, not a crash.
public enum TextFileReader {
    public struct Read: Sendable {
        public var bytes: [UInt8]
        /// The file's size on disk now (at least `bytes.count`).
        public var fileSize: Int64
    }

    public enum ReadError: Error, Sendable { case notARegularFile, unreadable }

    public static func read(_ url: URL, maxBytes: Int = TextDecoding.maxBytes) throws -> Read {
        let path = url.path
        var info = stat()
        guard stat(path, &info) == 0 else { throw ReadError.unreadable }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw ReadError.notARegularFile }
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { throw ReadError.unreadable }
        defer { close(fd) }
        var buffer = [UInt8](repeating: 0, count: min(maxBytes, max(0, Int(info.st_size))))
        var total = 0
        while total < buffer.count {
            let got = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress! + total, raw.count - total)
            }
            if got < 0 {
                if errno == EINTR { continue }
                throw ReadError.unreadable
            }
            if got == 0 { break }
            total += got
        }
        buffer.removeLast(buffer.count - total)
        return Read(bytes: buffer, fileSize: max(Int64(info.st_size), Int64(total)))
    }
}

extension TextDecoding {
    /// UTF-16 offsets of the start of every line of `text` (lines end with "\n"; the preview's text never holds another line break).
    public static func lineStartOffsets(of text: String) -> [Int] {
        var starts = [0]
        var offset = 0
        for unit in text.utf16 {
            offset += 1
            if unit == 0x0A { starts.append(offset) }
        }
        // a text that ends with "\n" has no line after it
        if starts.count > 1, starts.last == offset { starts.removeLast() }
        return starts
    }

    /// Rendered Markdown covers the first this-many characters of the text read; Source shows all of it.
    public static let maxRenderedMarkdown = 300_000

    /// `text` cut at a line break at or before `limit` characters; `nil` when it is not longer than `limit`.
    public static func markdownPrefix(_ text: String, limit: Int = maxRenderedMarkdown) -> String? {
        let units = text.utf16
        guard units.count > limit else { return nil }
        var cut = units.index(units.startIndex, offsetBy: limit)
        // back up to the start of a line so a table or a list is not cut in the middle of a row
        while cut > units.startIndex, units[units.index(before: cut)] != 0x0A { cut = units.index(before: cut) }
        if cut == units.startIndex { cut = units.index(units.startIndex, offsetBy: limit) }
        return String(text[..<(cut.samePosition(in: text) ?? text.startIndex)])
    }
}

/// What the text preview remembers between launches (settings namespace `previewtext`).
public struct PreviewTextSettings: Codable, Equatable, Sendable {
    public static let namespace = "previewtext"

    public enum MarkdownMode: String, Codable, Sendable { case rendered, source }

    /// The last choice of the Rendered / Source switch, for every Markdown file.
    public var markdownMode: MarkdownMode

    public init(markdownMode: MarkdownMode = .rendered) { self.markdownMode = markdownMode }

    // an unknown or missing value (a file written by another build) is the default, never a reset of the whole file
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        markdownMode = (try? c.decodeIfPresent(MarkdownMode.self, forKey: .markdownMode)) ?? .rendered
    }
}
