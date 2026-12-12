import Compression
import Foundation

// A small ZIP reader for the spreadsheet preview (an .xlsx / .ods is a ZIP of XML parts). Kept to this lane on purpose — it
// reads only what the preview needs: the central directory, and one part at a time, inflated through Apple's Compression
// framework in bounded pieces. It never reads a whole file (the central directory sits at the end; a part is read from its
// own offset), and it never inflates more than the caller allows: a size check refuses a part whose declared size is beyond the
// limit BEFORE any byte is inflated, and the inflate loop itself stops at the limit whatever the stream claims (a ZIP bomb
// declares small and expands huge).

struct SheetZipEntry: Sendable {
    var name: String
    /// 0 = stored, 8 = deflate; anything else is not read.
    var method: UInt16
    var flags: UInt16
    var compressedSize: Int
    var uncompressedSize: Int
    var localHeaderOffset: Int
}

/// One part of the archive, as much of it as was allowed.
struct SheetZipPart {
    var data: Data
    /// All of the part is in `data` (false = it was cut at the limit).
    var complete: Bool
}

/// Not `Sendable`: it holds an open file. Create it, read the parts, let it go — all inside one synchronous function.
final class SheetZipArchive {
    private let handle: FileHandle
    private let fileSize: Int
    private(set) var entries: [String: SheetZipEntry] = [:]
    private var lowercasedNames: [String: String] = [:]

    /// Entries in the central directory and its size are bounded: a real spreadsheet has a few dozen parts.
    static let maxEntries = 20_000
    static let maxDirectoryBytes = 8 * 1024 * 1024
    /// The inflate loop works in pieces of this size.
    static let chunk = 64 * 1024

    init(url: URL) throws {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw SheetError.unreadable }
        self.handle = handle
        guard let end = try? handle.seekToEnd() else { throw SheetError.unreadable }
        fileSize = Int(end)
        do { try readDirectory() } catch {
            try? handle.close()
            throw error
        }
    }

    deinit { try? handle.close() }

    // MARK: central directory

    private func read(at offset: Int, count: Int) throws -> Data {
        guard offset >= 0, count >= 0, offset + count <= fileSize else { throw SheetError.damaged }
        do {
            // (in a pool of its own: what `FileHandle` hands out is autoreleased, and an inflate asks for thousands of pieces)
            return try autoreleasepool {
                try handle.seek(toOffset: UInt64(offset))
                guard let data = try handle.read(upToCount: count), data.count == count else { throw SheetError.damaged }
                return data
            }
        } catch let error as SheetError {
            throw error
        } catch {
            throw SheetError.unreadable
        }
    }

    private func readDirectory() throws {
        guard fileSize >= 22 else { throw SheetError.damaged }
        // the end-of-central-directory record is in the last 22 + 65,535 bytes (a comment may follow it)
        let tailLength = min(fileSize, 22 + 65_535)
        let tail = try read(at: fileSize - tailLength, count: tailLength)
        let bytes = [UInt8](tail)
        var eocd: Int?
        var i = bytes.count - 22
        while i >= 0 {
            if bytes[i] == 0x50, bytes[i + 1] == 0x4B, bytes[i + 2] == 0x05, bytes[i + 3] == 0x06 {
                let commentLength = Int(le16(bytes, i + 20))
                if i + 22 + commentLength <= bytes.count { eocd = i; break }
            }
            i -= 1
        }
        guard let eocd else { throw SheetError.damaged }
        let total = Int(le16(bytes, eocd + 10))
        let size = Int(le32(bytes, eocd + 12))
        let offset = Int(le32(bytes, eocd + 16))
        // 0xFFFF / 0xFFFFFFFF = ZIP64: bigger than any spreadsheet the preview would read
        if total == 0xFFFF || size == 0xFFFF_FFFF || offset == 0xFFFF_FFFF { throw SheetError.tooLarge }
        guard size <= Self.maxDirectoryBytes, offset + size <= fileSize, total <= Self.maxEntries else { throw SheetError.tooLarge }

        let directory = [UInt8](try read(at: offset, count: size))
        var position = 0
        for _ in 0..<total {
            guard position + 46 <= directory.count, le32(directory, position) == 0x0201_4B50 else { throw SheetError.damaged }
            let flags = le16(directory, position + 8)
            let method = le16(directory, position + 10)
            let compressed = Int(le32(directory, position + 20))
            let uncompressed = Int(le32(directory, position + 24))
            let nameLength = Int(le16(directory, position + 28))
            let extraLength = Int(le16(directory, position + 30))
            let commentLength = Int(le16(directory, position + 32))
            let localOffset = Int(le32(directory, position + 42))
            let nameStart = position + 46
            guard nameStart + nameLength + extraLength + commentLength <= directory.count else { throw SheetError.damaged }
            if compressed == 0xFFFF_FFFF || uncompressed == 0xFFFF_FFFF || localOffset == 0xFFFF_FFFF { throw SheetError.tooLarge }
            let name = String(decoding: directory[nameStart..<nameStart + nameLength], as: UTF8.self)
            let entry = SheetZipEntry(
                name: name, method: method, flags: flags, compressedSize: compressed, uncompressedSize: uncompressed,
                localHeaderOffset: localOffset)
            if entries[name] == nil {
                entries[name] = entry
                lowercasedNames[name.lowercased()] = name
            }
            position = nameStart + nameLength + extraLength + commentLength
        }
    }

    /// The entry called `name` (a part name; a leading slash is ignored, and a different case is found too).
    func entry(named name: String) -> SheetZipEntry? {
        let clean = name.hasPrefix("/") ? String(name.dropFirst()) : name
        if let found = entries[clean] { return found }
        if let actual = lowercasedNames[clean.lowercased()] { return entries[actual] }
        return nil
    }

    func contains(_ name: String) -> Bool { entry(named: name) != nil }

    // MARK: parts

    /// Part `name`, at most `maxBytes` of it.
    /// - Parameter allowPartial: `true` = a part bigger than `maxBytes` is cut there (a sheet's XML: the first rows are shown);
    ///   `false` = a part whose declared size is over the limit is refused (`tooLarge`) before anything is inflated.
    func part(named name: String, maxBytes: Int, allowPartial: Bool, cancel: SheetCancel) throws -> SheetZipPart {
        guard let entry = entry(named: name) else { throw SheetError.damaged }
        guard entry.flags & 1 == 0 else { throw SheetError.passwordProtected }
        if !allowPartial, entry.uncompressedSize > maxBytes { throw SheetError.tooLarge }
        // where the data starts: the local header has its own name / extra lengths
        let header = [UInt8](try read(at: entry.localHeaderOffset, count: 30))
        guard le32(header, 0) == 0x0403_4B50 else { throw SheetError.damaged }
        let dataStart = entry.localHeaderOffset + 30 + Int(le16(header, 26)) + Int(le16(header, 28))
        guard dataStart + entry.compressedSize <= fileSize else { throw SheetError.damaged }

        switch entry.method {
        case 0:
            let wanted = min(entry.uncompressedSize, maxBytes)
            guard entry.compressedSize == entry.uncompressedSize else { throw SheetError.damaged }
            let data = try read(at: dataStart, count: wanted)
            return SheetZipPart(data: data, complete: wanted == entry.uncompressedSize)
        case 8:
            let part = try inflate(at: dataStart, compressedSize: entry.compressedSize, maxOutput: maxBytes, cancel: cancel)
            if !allowPartial, !part.complete { throw SheetError.tooLarge }  // it declared small and expanded past the limit
            return part
        default:
            throw SheetError.damaged
        }
    }

    /// Raw DEFLATE (a ZIP entry has no zlib header) through `compression_stream`, 64 KB in and out at a time; stops at `maxOutput`.
    private func inflate(at start: Int, compressedSize: Int, maxOutput: Int, cancel: SheetCancel) throws -> SheetZipPart {
        let placeholder = UnsafeMutablePointer<UInt8>(bitPattern: 1)!
        var stream = compression_stream(dst_ptr: placeholder, dst_size: 0, src_ptr: UnsafePointer(placeholder), src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw SheetError.damaged
        }
        defer { compression_stream_destroy(&stream) }

        var output = Data()
        var outBuffer = [UInt8](repeating: 0, count: Self.chunk)
        var offset = start
        var remaining = compressedSize
        var finished = false
        var idleCalls = 0

        while !finished {
            if cancel() { throw SheetError.cancelled }
            let take = min(remaining, Self.chunk)
            let input = take > 0 ? try read(at: offset, count: take) : Data()
            offset += take
            remaining -= take
            let finalize = remaining == 0
            let flags = finalize ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0

            var failure: SheetError?
            var reachedLimit = false
            input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                stream.src_ptr = raw.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(placeholder)
                stream.src_size = raw.count
                repeat {
                    var produced = 0
                    let pending = stream.src_size
                    let status: compression_status = outBuffer.withUnsafeMutableBufferPointer { out in
                        stream.dst_ptr = out.baseAddress!
                        stream.dst_size = out.count
                        let status = compression_stream_process(&stream, flags)
                        produced = out.count - stream.dst_size
                        if produced > 0 { output.append(out.baseAddress!, count: produced) }
                        return status
                    }
                    if output.count >= maxOutput {
                        if output.count > maxOutput { output.removeSubrange(maxOutput...) }
                        reachedLimit = true
                        return
                    }
                    if status == COMPRESSION_STATUS_ERROR {
                        failure = .damaged
                        return
                    }
                    if status == COMPRESSION_STATUS_END {
                        finished = true
                        return
                    }
                    if produced == 0, stream.src_size == 0 || stream.src_size == pending {
                        // nothing came out, and either nothing is left to read or nothing was read: a decoder that makes no
                        // progress must not keep this loop going
                        idleCalls += 1
                        if idleCalls > 2 {
                            if stream.src_size > 0 { failure = .damaged }
                            break
                        }
                    } else {
                        idleCalls = 0
                    }
                } while stream.src_size > 0 || stream.dst_size == 0 || (finalize && idleCalls <= 2)
            }
            if let failure { throw failure }
            if reachedLimit {
                // exactly `maxOutput` bytes and no more in the stream is still complete; we cannot tell, so say it was cut
                return SheetZipPart(data: output, complete: false)
            }
            if !finished, finalize {
                // all the input was given and the stream did not end: it is cut short
                throw SheetError.damaged
            }
        }
        return SheetZipPart(data: output, complete: true)
    }
}

// MARK: little-endian fields

@inline(__always) private func le16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
    UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
}

@inline(__always) private func le32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
}
