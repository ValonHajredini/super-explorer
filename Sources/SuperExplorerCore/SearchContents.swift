import Darwin
import Foundation
import Synchronization

// Search inside files (S2, Hap's E5.3): what "the text inside a file" means, how a file is read for it and what a result says about it.
// Pure and Foundation-only. Matching folds case, accents and Unicode form exactly like a name search (`NameFolding`); a file is read off
// the main thread by the walk's own workers, never opened when it is a package, a binary, a symlink, an iCloud placeholder or too big.

/// What a search matches: the names only, or the names and the text inside files.
public enum SearchMatch: String, Sendable, Codable, CaseIterable, Hashable {
    case name, nameAndContents
}

/// The limits of reading files for their text.
public struct ContentSearchOptions: Sendable, Equatable {
    /// A file bigger than this is not read (a log of 400 MB is not what "search inside files" is for).
    public var maxFileBytes: Int64
    /// One search reads at most this much in all; after that only names are matched, and the results say so.
    public var budgetBytes: Int64

    public init(maxFileBytes: Int64 = 8_000_000, budgetBytes: Int64 = 500_000_000) {
        self.maxFileBytes = maxFileBytes
        self.budgetBytes = budgetBytes
    }
}

/// Where the text was found in one file.
public struct ContentMatch: Sendable, Equatable {
    /// How many times the query occurs in the file.
    public var count: Int
    /// The line (1-based) of the first occurrence.
    public var line: Int
    /// One line of text around the first occurrence — whitespace collapsed, cut with "…" where it was shortened.
    public var snippet: String

    public init(count: Int, line: Int, snippet: String) {
        self.count = count
        self.line = line
        self.snippet = snippet
    }
}

// MARK: is it text?

public enum TextSniffer {
    /// Extensions never opened: pictures, sound, video, archives, documents that are zip containers, fonts, programs, databases.
    /// (Anything else is sniffed when it is read.) Text formats that merely LOOK like data — svg, json, xml, csv, plist — are not in it.
    static let binaryExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif", "tiff", "tif", "bmp", "ico", "icns", "psd", "raw", "cr2", "nef", "arw", "dng",
        "mp4", "m4v", "mov", "mkv", "avi", "webm", "wmv", "flv", "mpg", "mpeg", "3gp",
        "mp3", "m4a", "wav", "aac", "flac", "ogg", "opus", "aif", "aiff", "aifc", "caf", "wma", "mid", "midi",
        "zip", "tar", "gz", "tgz", "bz2", "xz", "zst", "rar", "7z", "dmg", "iso", "pkg", "jar", "war",
        "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "odt", "ods", "odp", "epub",
        "ttf", "otf", "woff", "woff2", "eot", "exe", "dll", "so", "dylib", "a", "o", "obj", "class", "pyc", "wasm", "bin", "dat",
        "sqlite", "sqlite3", "db", "realm", "ds_store", "car", "nib", "map",
    ]

    public static func isBinaryExtension(_ ext: String) -> Bool { binaryExtensions.contains(ext) }

    /// How much of a file's start decides "binary".
    public static let sniffBytes = 8 * 1024

    /// Leading bytes of formats that are not text (checked before anything else; some of them hold no NUL near the start).
    private static let magics: [[UInt8]] = [
        Array("%PDF-".utf8), [0x50, 0x4B, 0x03, 0x04], [0x1F, 0x8B], [0x37, 0x7A, 0xBC, 0xAF], Array("Rar!".utf8),
        [0x7F, 0x45, 0x4C, 0x46], [0xFE, 0xED, 0xFA, 0xCE], [0xFE, 0xED, 0xFA, 0xCF], [0xCE, 0xFA, 0xED, 0xFE], [0xCF, 0xFA, 0xED, 0xFE],
        [0xCA, 0xFE, 0xBA, 0xBE], [0xD0, 0xCF, 0x11, 0xE0], Array("SQLite format 3".utf8), [0x89, 0x50, 0x4E, 0x47],
        Array("GIF87a".utf8), Array("GIF89a".utf8), [0xFF, 0xD8, 0xFF],
    ] + (0x31...0x39).map { [0x42, 0x5A, 0x68, UInt8($0)] }  // bzip2: "BZh" and the block size digit
        + [0x02, 0x03, 0x04].map { [0x49, 0x44, 0x33, UInt8($0)] }  // an MP3's ID3 tag: "ID3" and the version

    /// Does the start of a file say "not text"? A NUL anywhere in the first 8 KB, one of the known binary headers, or control
    /// characters that text does not carry (more than one byte in twenty).
    public static func looksBinary(_ head: UnsafeBufferPointer<UInt8>) -> Bool {
        let n = min(head.count, sniffBytes)
        guard n > 0 else { return false }
        for magic in magics where n >= magic.count {
            var same = true
            for i in 0..<magic.count where head[i] != magic[i] {
                same = false
                break
            }
            if same { return true }
        }
        var controls = 0
        for i in 0..<n {
            let b = head[i]
            if b == 0 { return true }
            // tab, line feed, form feed, carriage return and escape (colour codes in logs) are text; the rest below a space is not
            if b < 0x20, b != 0x09, b != 0x0A, b != 0x0C, b != 0x0D, b != 0x1B { controls += 1 }
        }
        return controls * 20 > n
    }

    /// The text of a file's bytes: UTF-8 (with or without a BOM), UTF-16 with a BOM, else Latin-1 for bytes that are not valid
    /// UTF-8. `nil` = not text (binary, or empty).
    public static func decode(_ bytes: UnsafeBufferPointer<UInt8>) -> String? {
        let n = bytes.count
        guard n > 0 else { return nil }
        if n >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            return utf8OrLatin1(UnsafeBufferPointer(rebasing: bytes[3...]))
        }
        if n >= 2, bytes[0] == 0xFF, bytes[1] == 0xFE {
            if n >= 4, bytes[2] == 0, bytes[3] == 0 { return nil }  // UTF-32: not read
            return utf16(bytes, littleEndian: true)
        }
        if n >= 2, bytes[0] == 0xFE, bytes[1] == 0xFF { return utf16(bytes, littleEndian: false) }
        if looksBinary(bytes) { return nil }
        return utf8OrLatin1(bytes)
    }

    private static func utf16(_ bytes: UnsafeBufferPointer<UInt8>, littleEndian: Bool) -> String? {
        var units: [UInt16] = []
        units.reserveCapacity((bytes.count - 2) / 2)
        var i = 2
        while i + 1 < bytes.count {
            let a = UInt16(bytes[i]), b = UInt16(bytes[i + 1])
            units.append(littleEndian ? a | (b << 8) : (a << 8) | b)
            i += 2
        }
        return String(decoding: units, as: UTF16.self)
    }

    private static func utf8OrLatin1(_ bytes: UnsafeBufferPointer<UInt8>) -> String {
        if let text = String(validating: bytes, as: UTF8.self) { return text }
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count + bytes.count / 8)
        for b in bytes {
            if b < 0x80 {
                out.append(b)
            } else {
                out.append(0xC0 | (b >> 6))
                out.append(0x80 | (b & 0x3F))
            }
        }
        return String(decoding: out, as: UTF8.self)
    }
}

// MARK: looking for the text

/// Looks for one query in text, ignoring case, accents and Unicode form, and says where and how often. The query is folded once;
/// an ASCII query (nearly every query) is searched in the raw bytes of every ASCII line, and only a line with other characters
/// is decoded and folded.
public struct ContentScanner: Sendable {
    /// The query as typed (trimmed): the snippet's match is found on the original text with it.
    let query: String
    /// The folded query's UTF-8.
    let needle: [UInt8]
    let isASCII: Bool

    /// Longest stretch of one line looked at in one piece (a minified bundle is one line of megabytes).
    static let maxSegment = 16 * 1024
    /// Characters of context kept before and after the first match in a snippet.
    static let before = 28
    static let after = 90

    /// `nil` when the query is blank or nothing but accents (it would match everything).
    public init?(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let folded = NameFolding.fold(trimmed)
        guard !folded.isEmpty else { return nil }
        self.query = trimmed
        self.needle = Array(folded.utf8)
        self.isASCII = !needle.contains { $0 >= 0x80 }
    }

    /// A file's bytes → what the query does in them. `nil`: not text, or the query is not in it.
    public func scan(_ bytes: UnsafeBufferPointer<UInt8>) -> ContentMatch? {
        guard let text = TextSniffer.decode(bytes) else { return nil }
        return scan(text: text)
    }

    public func scan(text: String) -> ContentMatch? {
        var text = text
        return text.withUTF8 { scanUTF8($0) }
    }

    // MARK: lines

    private func scanUTF8(_ buf: UnsafeBufferPointer<UInt8>) -> ContentMatch? {
        let n = buf.count
        guard n > 0, let base = buf.baseAddress else { return nil }
        var count = 0
        var first: (line: Int, snippet: String)?
        var lineNumber = 0
        var lineStart = 0
        var folding = FoldCache()

        while lineStart <= n {
            var lineEnd = n
            if lineStart < n, let found = memchr(base + lineStart, 0x0A, n - lineStart) {
                lineEnd = base.distance(to: found.assumingMemoryBound(to: UInt8.self))
            }
            lineNumber += 1
            var end = lineEnd
            if end > lineStart, base[end - 1] == 0x0D { end -= 1 }

            var seg = lineStart
            while seg < end {
                var segEnd = min(end, seg + Self.maxSegment)
                if segEnd < end {  // cut between two characters, never inside one
                    while segEnd > seg, base[segEnd] & 0xC0 == 0x80 { segEnd -= 1 }
                    if segEnd == seg { segEnd = min(end, seg + Self.maxSegment) }
                }
                let hits = look(in: UnsafeBufferPointer(start: base + seg, count: segEnd - seg), wantSnippet: first == nil, folding: &folding)
                if hits.count > 0 {
                    count += hits.count
                    if first == nil, let snippet = hits.snippet { first = (lineNumber, snippet) }
                }
                seg = segEnd
            }
            if lineEnd >= n { break }
            lineStart = lineEnd + 1
        }
        guard count > 0, let first else { return nil }
        return ContentMatch(count: count, line: first.line, snippet: first.snippet)
    }

    /// One segment of a line: how many times the query occurs and, when asked, the snippet of the first.
    private func look(in segment: UnsafeBufferPointer<UInt8>, wantSnippet: Bool, folding: inout FoldCache) -> (count: Int, snippet: String?) {
        var ascii = true
        for b in segment where b >= 0x80 {
            ascii = false
            break
        }
        if ascii {
            guard isASCII, needle.count <= segment.count else { return (0, nil) }
            let (count, firstAt) = Self.occurrences(of: needle, in: segment, foldingCase: true)
            guard count > 0 else { return (0, nil) }
            return (count, wantSnippet ? Self.snippet(ofASCII: segment, at: firstAt, length: needle.count) : nil)
        }
        let text = String(decoding: segment, as: UTF8.self)
        let count = Self.occurrences(of: needle, in: folding.fold(text), foldingCase: false).count
        guard count > 0 else { return (0, nil) }
        return (count, wantSnippet ? snippet(of: text) : nil)
    }

    /// `NameFolding.fold` for the lines of one file, letter by letter, remembering the letters it met: folding one non-ASCII letter goes
    /// through Foundation (a microsecond or more), and a text in French, German or Greek repeats a few dozen of them on every line —
    /// without this a file with an accent on every line was read at a few MB per second. Same result as `NameFolding.fold` (which folds
    /// letter by letter too); ASCII letters are only lower-cased.
    struct FoldCache {
        private var known: [Character: [UInt8]] = [:]
        private var out: [UInt8] = []
        /// A text with thousands of different letters (Chinese, Japanese) folds the rarer ones each time rather than growing for ever.
        static let capacity = 8192

        mutating func fold(_ text: String) -> [UInt8] {
            out.removeAll(keepingCapacity: true)
            for ch in text {
                if ch.utf8.count == 1, let byte = ch.utf8.first {
                    out.append(byte >= 0x41 && byte <= 0x5A ? byte | 0x20 : byte)
                } else if let folded = known[ch] {
                    out += folded
                } else {
                    let folded = Array(NameFolding.foldCharacter(ch).utf8)
                    if known.count < Self.capacity { known[ch] = folded }
                    out += folded
                }
            }
            return out
        }
    }

    /// Non-overlapping occurrences of `needle` (lower-case ASCII, or already folded) in `hay`, and where the first starts.
    static func occurrences(of needle: [UInt8], in hay: UnsafeBufferPointer<UInt8>, foldingCase: Bool) -> (count: Int, firstAt: Int) {
        let m = needle.count, n = hay.count
        guard m > 0, m <= n else { return (0, -1) }
        @inline(__always) func lower(_ b: UInt8) -> UInt8 { foldingCase && b >= 0x41 && b <= 0x5A ? b | 0x20 : b }
        let head = needle[0]
        var i = 0, count = 0, firstAt = -1
        while i + m <= n {
            if lower(hay[i]) == head {
                var j = 1
                while j < m, lower(hay[i + j]) == needle[j] { j += 1 }
                if j == m {
                    count += 1
                    if firstAt < 0 { firstAt = i }
                    i += m
                    continue
                }
            }
            i += 1
        }
        return (count, firstAt)
    }

    static func occurrences(of needle: [UInt8], in hay: [UInt8], foldingCase: Bool) -> (count: Int, firstAt: Int) {
        hay.withUnsafeBufferPointer { occurrences(of: needle, in: $0, foldingCase: foldingCase) }
    }

    // MARK: snippets

    /// A snippet of an ASCII segment: the text around byte `at`.
    static func snippet(ofASCII segment: UnsafeBufferPointer<UInt8>, at: Int, length: Int) -> String {
        let from = max(0, at - before)
        let to = min(segment.count, at + length + after)
        let window = String(decoding: UnsafeBufferPointer(rebasing: segment[from..<to]), as: UTF8.self)
        let leading = segment[0..<from].contains { !isBlank($0) }
        let trailing = segment[to..<segment.count].contains { !isBlank($0) }
        return tidy(window, leading: leading, trailing: trailing)
    }

    /// A snippet of a segment with accents or other non-ASCII letters: the match is found on the ORIGINAL text.
    private func snippet(of text: String) -> String {
        guard let range = NameFolding.matchRanges(of: query, in: text).first else {
            return Self.tidy(String(text.prefix(Self.before + Self.after)), leading: false, trailing: text.count > Self.before + Self.after)
        }
        let from = text.index(range.lowerBound, offsetBy: -Self.before, limitedBy: text.startIndex) ?? text.startIndex
        let to = text.index(range.upperBound, offsetBy: Self.after, limitedBy: text.endIndex) ?? text.endIndex
        let leading = text[..<from].contains { !$0.isWhitespace }
        let trailing = text[to...].contains { !$0.isWhitespace }
        return Self.tidy(String(text[from..<to]), leading: leading, trailing: trailing)
    }

    private static func isBlank(_ b: UInt8) -> Bool { b == 0x20 || (b >= 0x09 && b <= 0x0D) }

    /// Whitespace runs (tabs, indentation) become one space, the ends are trimmed; "…" marks where the line went on.
    static func tidy(_ window: String, leading: Bool, trailing: Bool) -> String {
        var out = ""
        var pendingSpace = false
        for ch in window {
            if ch.isWhitespace || ch.isNewline || (ch.asciiValue.map { $0 < 0x20 } ?? false) {
                pendingSpace = !out.isEmpty
            } else {
                if pendingSpace { out.append(" ") }
                pendingSpace = false
                out.append(ch)
            }
        }
        return (leading ? "…" : "") + out + (trailing ? "…" : "")
    }
}

// MARK: reading files

/// Opens files for their text for one walk: applies the limits (size, one search's budget), keeps count of what it left unread,
/// and reads in pieces so a cancelled search lets go of a big file at once. Thread-safe — the walk's workers share one.
public final class ContentReader: Sendable {
    private let scanner: ContentScanner
    private let options: ContentSearchOptions
    private struct Counters {
        var bytesRead: Int64 = 0
        var tooLarge = 0
        var limited = false
    }
    private let state = Mutex(Counters())

    /// `nil` when the query cannot match anything (blank, or nothing but accents).
    public init?(query: String, options: ContentSearchOptions = ContentSearchOptions()) {
        guard let scanner = ContentScanner(query: query) else { return nil }
        self.scanner = scanner
        self.options = options
    }

    /// Files left unread because they were bigger than the limit, and whether the search ran out of its reading budget.
    public var skipped: (tooLarge: Int, limited: Bool) { state.withLock { ($0.tooLarge, $0.limited) } }

    /// Is the text of the file `path` (name `name`) a match? The cheap tests come first, none of them opens the file: a binary
    /// extension, an extension the Kind filter refuses, then ONE `lstat` — only a regular file, not an iCloud placeholder (reading
    /// it would download it), not refused by the Size / Date filters, not over the size limit.
    public func probe(path: String, name: String, filters: SearchFilterSet) -> ContentMatch? {
        if Task.isCancelled { return nil }
        let ext = Kinds.ext(of: name)
        if TextSniffer.isBinaryExtension(ext) || filters.rejects(fileExtension: ext) { return nil }
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size > 0 else { return nil }
        if st.st_flags & Self.dataless != 0 { return nil }
        let modified = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1e9)
        if filters.rejects(size: Int64(st.st_size), modified: modified) { return nil }
        return read(path: path, size: Int64(st.st_size))
    }

    /// `SF_DATALESS`: the file's data is in iCloud, not on this Mac.
    private static let dataless: UInt32 = 0x4000_0000

    /// Reads a regular file of `size` bytes and looks for the query in it.
    public func read(path: String, size: Int64) -> ContentMatch? {
        guard size > 0 else { return nil }
        if size > options.maxFileBytes {
            state.withLock { $0.tooLarge += 1 }
            return nil
        }
        let withinBudget = state.withLock { s -> Bool in
            if s.bytesRead >= options.budgetBytes {
                s.limited = true
                return false
            }
            return true
        }
        guard withinBudget else { return nil }

        // a file swapped for a symlink since the walk listed it is not followed; one swapped for a FIFO or a device must not block the
        // worker in `open` (a FIFO waits for a writer) or in `read`: open without waiting, and read only what is still a regular file
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
        let capacity = Int(size)
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: capacity, alignment: 16)
        defer { buffer.deallocate() }
        guard let base = buffer.baseAddress else { return nil }

        var got = 0
        var sniffed = false
        defer { state.withLock { $0.bytesRead += Int64(got) } }
        while got < capacity {
            if Task.isCancelled { return nil }
            let n = Darwin.read(fd, base + got, min(256 * 1024, capacity - got))
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { break }
            got += n
            if !sniffed {  // a big binary is let go of after its first piece
                sniffed = true
                let head = UnsafeBufferPointer(start: base.assumingMemoryBound(to: UInt8.self), count: min(got, TextSniffer.sniffBytes))
                if !Self.hasTextBOM(head), TextSniffer.looksBinary(head) { return nil }
            }
        }
        guard got > 0 else { return nil }
        return scanner.scan(UnsafeBufferPointer(start: base.assumingMemoryBound(to: UInt8.self), count: got))
    }

    /// UTF-16 text carries NULs; its BOM says so.
    private static func hasTextBOM(_ head: UnsafeBufferPointer<UInt8>) -> Bool {
        head.count >= 2 && ((head[0] == 0xFF && head[1] == 0xFE) || (head[0] == 0xFE && head[1] == 0xFF))
    }
}
