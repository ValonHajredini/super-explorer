import Foundation

/// Where an archive's bytes come from: a file (`pread`, nothing is ever read whole) or memory (tests).
public protocol ZipByteSource: Sendable {
    var size: UInt64 { get }
    /// Exactly `count` bytes at `offset`; throws when the range is not inside the source.
    func read(at offset: UInt64, count: Int) throws -> [UInt8]
}

/// A file read with `pread(2)`: any number of reads from any thread, one descriptor, closed with the source.
public final class ZipFileSource: ZipByteSource {
    private let descriptor: Int32
    public let size: UInt64

    public init(url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)  // a pipe named "x.zip" must not hold a thread for ever
        guard fd >= 0 else { throw ZipError.unreadable(String(cString: strerror(errno))) }
        var info = stat()
        guard fstat(fd, &info) == 0 else {
            let why = String(cString: strerror(errno))
            close(fd)
            throw ZipError.unreadable(why)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            close(fd)
            throw ZipError.notAZip
        }
        descriptor = fd
        size = UInt64(max(0, info.st_size))
    }

    deinit { close(descriptor) }

    public func read(at offset: UInt64, count: Int) throws -> [UInt8] {
        guard count >= 0, offset <= size, UInt64(count) <= size - offset else { throw ZipError.damaged("a record lies beyond the end of the file") }
        guard count > 0 else { return [] }
        var done = 0
        let bytes = try [UInt8](unsafeUninitializedCapacity: count) { buffer, filled in
            while done < count {
                let n = pread(descriptor, buffer.baseAddress! + done, count - done, off_t(offset) + off_t(done))
                if n < 0 {
                    if errno == EINTR { continue }
                    throw ZipError.unreadable(String(cString: strerror(errno)))
                }
                if n == 0 { throw ZipError.damaged("the file ends early") }
                done += n
            }
            filled = done
        }
        return bytes
    }
}

public struct ZipMemorySource: ZipByteSource {
    public let bytes: [UInt8]
    public init(_ bytes: [UInt8]) { self.bytes = bytes }
    public var size: UInt64 { UInt64(bytes.count) }
    public func read(at offset: UInt64, count: Int) throws -> [UInt8] {
        guard count >= 0, offset <= size, UInt64(count) <= size - offset else { throw ZipError.damaged("a record lies beyond the end of the file") }
        return Array(bytes[Int(offset)..<Int(offset) + count])
    }
}

/// Reads an archive's table of contents — the central directory — and nothing else, in pure Swift (ZIP64 included): no entry is
/// ever opened, so nothing is unpacked however big the archive is. It reads at most the last 64 KiB to find the end record, then the
/// directory in 64 KiB blocks, and keeps only as many entries as asked for.
///
/// Why not `unzip -l` / `ditto`: a subprocess's text has to be parsed back (a name with a newline is two lines), costs a process per
/// selection, and cannot be capped or cancelled by us; the format itself is a few fixed-size records.
public enum ZipReader {
    static let endSignature: UInt32 = 0x0605_4b50
    static let zip64EndSignature: UInt32 = 0x0606_4b50
    static let zip64LocatorSignature: UInt32 = 0x0706_4b50
    static let centralSignature: UInt32 = 0x0201_4b50
    static let localSignature: UInt32 = 0x0403_4b50

    /// The most a run reads through before giving up on counting: past it the archive's own count stands in for the exact one.
    public static let scanLimit = 400_000
    /// The most entries `readAll` (the extraction) holds.
    public static let entryLimit = 2_000_000

    /// The first `limit` entries (macOS metadata not counted), and how many there are in all.
    /// `isCancelled` is asked every 1,024 entries; when it says yes the read ends with `CancellationError` (a preview that moved on).
    public static func list(_ source: any ZipByteSource, limit: Int, isCancelled: () -> Bool = { false }) throws -> ZipDirectory {
        try read(source, keep: limit, scan: scanLimit, isCancelled: isCancelled)
    }

    public static func list(url: URL, limit: Int, isCancelled: () -> Bool = { false }) throws -> ZipDirectory {
        try list(ZipFileSource(url: url), limit: limit, isCancelled: isCancelled)
    }

    /// Every entry, for an extraction (metadata entries included: the extractor decides what to skip).
    public static func readAll(_ source: any ZipByteSource) throws -> [ZipEntry] {
        var all: [ZipEntry] = []
        try scan(source, scanLimit: entryLimit) { entry in
            all.append(entry)
            return true
        }
        return all
    }

    // MARK: the end record

    struct EndRecord {
        var entryCount: UInt64
        var directorySize: UInt64
        var directoryOffset: UInt64
        /// Where the directory really starts: the stored offset, plus whatever sits in front of the archive (a self-extractor's stub).
        var directoryStart: UInt64
        /// Added to every stored offset.
        var bias: UInt64
    }

    static func endRecord(of source: any ZipByteSource) throws -> EndRecord {
        let size = source.size
        guard size >= 22 else { throw ZipError.notAZip }
        let tailLength = Int(min(size, 22 + 65_535))
        let tailStart = size - UInt64(tailLength)
        let tail = try source.read(at: tailStart, count: tailLength)

        // the last signature whose comment length reaches exactly to the end of the file, else the last one that fits
        var found: Int?
        var index = tail.count - 22
        while index >= 0 {
            if u32(tail, index) == endSignature {
                let comment = Int(u16(tail, index + 20))
                if index + 22 + comment == tail.count { found = index; break }
                if found == nil, index + 22 + comment < tail.count { found = index }
            }
            index -= 1
        }
        guard let at = found else { throw ZipError.notAZip }
        let eocdPosition = tailStart + UInt64(at)

        let diskNumber = u16(tail, at + 4), directoryDisk = u16(tail, at + 6)
        var entryCount = UInt64(u16(tail, at + 10))
        var directorySize = UInt64(u32(tail, at + 12))
        var directoryOffset = UInt64(u32(tail, at + 16))
        var recordsEnd = eocdPosition  // where the directory must end: before the end record, or before the ZIP64 one

        let needsZip64 = entryCount == 0xFFFF || directorySize == 0xFFFF_FFFF || directoryOffset == 0xFFFF_FFFF
        var locator: [UInt8] = []
        if eocdPosition >= 20 { locator = try source.read(at: eocdPosition - 20, count: 20) }
        if locator.count == 20, u32(locator, 0) == zip64LocatorSignature {
            // The ZIP64 end record normally sits right before its locator; the offset the locator stores counts from the start of the
            // archive, which is wrong when something (a stub) is in front of it — so look at the fixed place first, then at the offset.
            var recordPosition: UInt64?
            var record: [UInt8] = []
            let adjacent: UInt64? = eocdPosition >= 76 ? eocdPosition - 76 : nil
            for candidate in [adjacent, u64(locator, 8)] {
                guard let candidate, candidate < eocdPosition, eocdPosition - candidate >= 56,
                    let bytes = try? source.read(at: candidate, count: 56), u32(bytes, 0) == zip64EndSignature
                else { continue }
                recordPosition = candidate
                record = bytes
                break
            }
            guard let recordPosition else { throw ZipError.damaged("the ZIP64 end record is missing") }
            guard u32(record, 16) == 0, u32(record, 20) == 0, u32(locator, 4) == 0 else { throw ZipError.multiPart }
            entryCount = u64(record, 32)
            directorySize = u64(record, 40)
            directoryOffset = u64(record, 48)
            recordsEnd = recordPosition
        } else {
            if needsZip64 { throw ZipError.damaged("the archive says it is ZIP64 but has no ZIP64 end record") }
            if diskNumber != 0 || directoryDisk != 0 { throw ZipError.multiPart }
        }

        // data in front of the archive (a self-extractor's stub) moves every offset: the directory ends where its end record starts
        guard directorySize <= recordsEnd else { throw ZipError.damaged("the table of contents lies beyond the end of the file") }
        let start = recordsEnd - directorySize
        guard start >= directoryOffset else { throw ZipError.damaged("the table of contents lies beyond the end of the file") }
        return EndRecord(entryCount: entryCount, directorySize: directorySize, directoryOffset: directoryOffset, directoryStart: start, bias: start - directoryOffset)
    }

    // MARK: the central directory

    private static func read(_ source: any ZipByteSource, keep: Int, scan scanLimit: Int, isCancelled: () -> Bool) throws -> ZipDirectory {
        var entries: [ZipEntry] = []
        var skipped = 0
        var visited = 0
        let end = try endRecord(of: source)
        let completed = try scanDirectory(source, end: end, scanLimit: scanLimit, isCancelled: isCancelled) { entry in
            visited += 1
            if entry.isMacMetadata {
                skipped += 1
            } else if entries.count < keep {
                entries.append(entry)
            }
            return true
        }
        let counted = visited - skipped
        let total = completed ? counted : max(counted, Int(clamping: end.entryCount) - skipped)
        return ZipDirectory(entries: entries, total: total, truncated: total > entries.count)
    }

    /// Calls `body` for each entry until it says stop or `scanLimit` is reached.
    static func scan(_ source: any ZipByteSource, scanLimit: Int, _ body: (ZipEntry) throws -> Bool) throws {
        let end = try endRecord(of: source)
        let completed = try scanDirectory(source, end: end, scanLimit: scanLimit, isCancelled: { false }, body)
        if !completed { throw ZipError.tooManyEntries(scanLimit) }
    }

    /// Walks the directory. Answers `true` when it reached the last entry (or `body` stopped it), `false` when it gave up at the limit.
    private static func scanDirectory(
        _ source: any ZipByteSource, end: EndRecord, scanLimit: Int, isCancelled: () -> Bool, _ body: (ZipEntry) throws -> Bool
    ) throws -> Bool {
        var reader = DirectoryCursor(source: source, position: end.directoryStart, end: end.directoryStart + end.directorySize)
        var index: UInt64 = 0
        while index < end.entryCount {
            if Int(clamping: index) >= scanLimit { return false }
            if index & 1023 == 0, isCancelled() { throw CancellationError() }
            let fixed = try reader.take(46)
            guard u32(fixed, 0) == centralSignature else { throw ZipError.damaged("the table of contents has a bad record") }
            let nameLength = Int(u16(fixed, 28)), extraLength = Int(u16(fixed, 30)), commentLength = Int(u16(fixed, 32))
            let name = try reader.take(nameLength)
            let extra = Array(try reader.take(extraLength))
            try reader.skip(commentLength)
            index += 1

            let flags = u16(fixed, 8)
            var uncompressed = UInt64(u32(fixed, 24)), compressed = UInt64(u32(fixed, 20)), offset = UInt64(u32(fixed, 42))
            var modified = dosDate(date: u16(fixed, 14), time: u16(fixed, 12))
            // ZIP64 extra field (0x0001): holds, in this order, only the values the fixed record left at 0xFFFFFFFF
            var cursor = 0
            while cursor + 4 <= extra.count {
                let id = u16(extra, cursor), length = Int(u16(extra, cursor + 2))
                let bodyStart = cursor + 4
                guard bodyStart + length <= extra.count else { break }
                if id == 0x0001 {
                    var at = bodyStart
                    func next() -> UInt64? {
                        guard at + 8 <= bodyStart + length else { return nil }
                        defer { at += 8 }
                        return u64(extra, at)
                    }
                    if uncompressed == 0xFFFF_FFFF, let value = next() { uncompressed = value }
                    if compressed == 0xFFFF_FFFF, let value = next() { compressed = value }
                    if offset == 0xFFFF_FFFF, let value = next() { offset = value }
                } else if id == 0x5455, length >= 5, extra[bodyStart] & 1 != 0 {
                    // "extended timestamp": the modification time in UTC (Info-ZIP, Archive Utility) — better than the DOS local time
                    modified = Date(timeIntervalSince1970: TimeInterval(Int32(bitPattern: u32(extra, bodyStart + 1))))
                }
                cursor = bodyStart + length
            }
            let madeBy = u16(fixed, 4)
            let host = madeBy >> 8
            let externalAttributes = u32(fixed, 38)
            let unixMode: UInt16? = (host == 3 || host == 19) && externalAttributes >> 16 != 0 ? UInt16(truncatingIfNeeded: externalAttributes >> 16) : nil
            let decoded = ZipNames.decode(Array(name), utf8Flag: flags & 0x800 != 0)
            var isDirectory = decoded.hasSuffix("/")
            if let unixMode, UInt32(unixMode) & UInt32(S_IFMT) == UInt32(S_IFDIR) { isDirectory = true }
            if !isDirectory, host == 0, externalAttributes & 0x10 != 0 { isDirectory = true }  // MS-DOS "directory" attribute
            let entry = ZipEntry(
                name: decoded, isDirectory: isDirectory, size: isDirectory ? 0 : uncompressed, packedSize: isDirectory ? 0 : compressed,
                modified: modified, method: u16(fixed, 10), flags: flags, crc32: u32(fixed, 16),
                localHeaderOffset: offset &+ end.bias, unixMode: unixMode)
            if !(try body(entry)) { return true }
        }
        return true
    }

    /// A forward-only reader over the directory's bytes, one 64 KiB block at a time.
    struct DirectoryCursor {
        let source: any ZipByteSource
        var position: UInt64
        let end: UInt64
        private var block: [UInt8] = []
        private var blockStart: UInt64 = 0

        init(source: any ZipByteSource, position: UInt64, end: UInt64) {
            self.source = source
            self.position = position
            self.end = end
            blockStart = position
        }

        mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
            guard count >= 0, position + UInt64(count) <= end else { throw ZipError.damaged("the table of contents ends early") }
            if count == 0 { return [] }
            if position < blockStart || position + UInt64(count) > blockStart + UInt64(block.count) {
                let want = Int(min(max(UInt64(count), 65_536), end - position))
                block = try source.read(at: position, count: want)
                blockStart = position
            }
            let from = Int(position - blockStart)
            position += UInt64(count)
            return block[from..<from + count]
        }

        mutating func skip(_ count: Int) throws {
            guard count >= 0, position + UInt64(count) <= end else { throw ZipError.damaged("the table of contents ends early") }
            position += UInt64(count)
        }
    }

    // MARK: little-endian fields

    static func u16(_ bytes: some RandomAccessCollection<UInt8>, _ at: Int) -> UInt16 {
        let i = bytes.index(bytes.startIndex, offsetBy: at)
        return UInt16(bytes[i]) | UInt16(bytes[bytes.index(after: i)]) << 8
    }

    static func u32(_ bytes: some RandomAccessCollection<UInt8>, _ at: Int) -> UInt32 {
        UInt32(u16(bytes, at)) | UInt32(u16(bytes, at + 2)) << 16
    }

    static func u64(_ bytes: some RandomAccessCollection<UInt8>, _ at: Int) -> UInt64 {
        UInt64(u32(bytes, at)) | UInt64(u32(bytes, at + 4)) << 32
    }

    /// MS-DOS date and time (local time, 2-second steps, 1980…2107). `nil` for a value no calendar has.
    static func dosDate(date: UInt16, time: UInt16) -> Date? {
        var parts = DateComponents()
        parts.year = 1980 + Int(date >> 9)
        parts.month = Int((date >> 5) & 0xF)
        parts.day = Int(date & 0x1F)
        parts.hour = Int(time >> 11)
        parts.minute = Int((time >> 5) & 0x3F)
        parts.second = Int(time & 0x1F) * 2
        guard (1...12).contains(parts.month!), (1...31).contains(parts.day!), parts.hour! < 24, parts.minute! < 60, parts.second! < 60 else { return nil }
        return Calendar(identifier: .gregorian).date(from: parts)
    }
}
