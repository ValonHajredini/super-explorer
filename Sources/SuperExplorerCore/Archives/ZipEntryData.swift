import Foundation
import zlib

/// Streams the unpacked bytes of one entry: stored or deflate, in pieces, with the size and the CRC-32 checked at the end.
/// A decompressor that produces more than the entry says (a "zip bomb" that lies about its size) is stopped at the declared size.
enum ZipEntryData {
    /// The size of one piece of output (also what a cancel and the progress count are checked at).
    static let pieceSize = 256 * 1024
    private static let inputPiece = 64 * 1024

    /// Where an entry's data starts, read from its local header (the central directory's name is the only name we trust; this header's
    /// name and extra field are skipped, only their lengths are used).
    static func dataStart(of entry: ZipEntry, in source: any ZipByteSource) throws -> UInt64 {
        let header = try source.read(at: entry.localHeaderOffset, count: 30)
        guard ZipReader.u32(header, 0) == ZipReader.localSignature else { throw ZipError.damaged("“\(entry.name)” has no data where the table of contents says") }
        let start = entry.localHeaderOffset + 30 + UInt64(ZipReader.u16(header, 26)) + UInt64(ZipReader.u16(header, 28))
        guard start <= source.size, entry.packedSize <= source.size - start else { throw ZipError.damaged("“\(entry.name)” runs past the end of the file") }
        return start
    }

    /// Call `sink` with every piece of the entry's unpacked bytes. `tracker` is told what was unpacked and may stop it (`TransferCancelled`).
    static func stream(
        _ entry: ZipEntry, from source: any ZipByteSource, tracker: TransferTracker?, sink: (UnsafeRawBufferPointer) throws -> Void
    ) throws {
        if entry.isEncrypted { throw ZipError.encrypted(entry.name) }
        let start = try dataStart(of: entry, in: source)
        var crc = crc32(0, nil, 0)
        var produced: UInt64 = 0

        func deliver(_ bytes: UnsafeRawBufferPointer) throws {
            guard !bytes.isEmpty else { return }
            produced += UInt64(bytes.count)
            guard produced <= entry.size else { throw ZipError.damaged("“\(entry.name)” holds more data than it says") }
            crc = crc32(crc, bytes.bindMemory(to: Bytef.self).baseAddress, uInt(bytes.count))
            try sink(bytes)
            tracker?.add(bytes: Int64(bytes.count))
            try tracker?.throwIfCancelled()
            if let milliseconds = tracker?.throttleMilliseconds, milliseconds > 0 { usleep(UInt32(milliseconds) * 1000) }
        }

        switch entry.method {
        case 0:
            guard entry.packedSize == entry.size else { throw ZipError.damaged("“\(entry.name)” has two different sizes") }
            var done: UInt64 = 0
            while done < entry.packedSize {
                let count = Int(min(UInt64(pieceSize), entry.packedSize - done))
                let piece = try source.read(at: start + done, count: count)
                try piece.withUnsafeBytes { try deliver($0) }
                done += UInt64(count)
            }
        case 8:
            let inflater = try Inflater()
            var output = [UInt8](repeating: 0, count: pieceSize)
            var read: UInt64 = 0
            var ended = false
            while read < entry.packedSize, !ended {
                let count = Int(min(UInt64(inputPiece), entry.packedSize - read))
                let input = try source.read(at: start + read, count: count)
                read += UInt64(count)
                ended = try inflater.feed(input, output: &output) { try deliver($0) }
            }
            if !ended, try !inflater.finish(output: &output, emit: { try deliver($0) }) {
                throw ZipError.damaged("“\(entry.name)” ends early")
            }
        default:
            throw ZipError.unsupportedMethod(method: entry.method, entry: entry.name)
        }
        guard produced == entry.size else { throw ZipError.damaged("“\(entry.name)” is shorter than it says") }
        guard UInt32(crc) == entry.crc32 else { throw ZipError.damaged("“\(entry.name)” does not match its checksum") }
    }

    /// The whole data of a small entry (a symbolic link's target), at most `limit` bytes.
    static func bytes(of entry: ZipEntry, from source: any ZipByteSource, limit: Int) throws -> [UInt8] {
        guard entry.size <= UInt64(limit) else { throw ZipError.damaged("“\(entry.name)” is too big to be a link") }
        var all: [UInt8] = []
        try stream(entry, from: source, tracker: nil) { all.append(contentsOf: $0) }
        return all
    }
}

/// A raw-deflate decompressor (zlib's `inflate`, the same code the system's own tools use), fed in pieces.
final class Inflater {
    private var stream = z_stream()

    init() throws {
        guard inflateInit2_(&stream, -15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw ZipError.damaged("the system’s decompressor could not start")
        }
    }

    deinit { inflateEnd(&stream) }

    /// Give it the next `input`; every piece of output goes to `emit`. Answers `true` once the compressed stream has ended.
    func feed(_ input: [UInt8], output: inout [UInt8], emit: (UnsafeRawBufferPointer) throws -> Void) throws -> Bool {
        var input = input
        let outputSize = output.count
        return try input.withUnsafeMutableBufferPointer { inBuffer in
            stream.next_in = inBuffer.baseAddress
            stream.avail_in = uInt(inBuffer.count)
            defer { stream.next_in = nil; stream.avail_in = 0 }
            while true {
                let (made, code) = output.withUnsafeMutableBufferPointer { out -> (Int, Int32) in
                    stream.next_out = out.baseAddress
                    stream.avail_out = uInt(outputSize)
                    let code = inflate(&stream, Z_NO_FLUSH)
                    return (outputSize - Int(stream.avail_out), code)
                }
                if made > 0 { try output.withUnsafeBytes { try emit(UnsafeRawBufferPointer(rebasing: $0[0..<made])) } }
                switch code {
                case Z_STREAM_END: return true
                case Z_OK, Z_BUF_ERROR:
                    // all input used and the output buffer not filled: it wants more input
                    if stream.avail_in == 0, made < outputSize { return false }
                    if made == 0, stream.avail_in > 0, code == Z_BUF_ERROR { throw ZipError.damaged("the compressed data does not make sense") }
                default:
                    throw ZipError.damaged("the compressed data does not make sense")
                }
            }
        }
    }

    /// No more input: flush what is left. `true` when the stream ended properly.
    func finish(output: inout [UInt8], emit: (UnsafeRawBufferPointer) throws -> Void) throws -> Bool {
        try feed([], output: &output, emit: emit)
    }
}
