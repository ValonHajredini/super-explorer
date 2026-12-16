import Foundation
import zlib

/// Builds ZIP archives byte by byte, so a test can make exactly the archive it needs — a hostile name, a lying size, ZIP64 records,
/// a stub in front — which no archiver will write. (A real archive from `ditto` / `zip` is used next to it, to prove the reader agrees
/// with the tools.)
struct ZipBuilder {
    struct Item {
        var name: String
        var data: [UInt8] = []
        /// 0 = stored, 8 = deflate.
        var method: UInt16 = 0
        /// `st_mode` as a Unix host writes it (`0o100644`, `0o040755`, `0o120777` for a link).
        var mode: UInt32?
        var isDirectory = false
        var modified = Date(timeIntervalSince1970: 1_700_000_000)
        /// Overrides, for an archive that lies.
        var declaredSize: UInt64?
        var declaredCRC: UInt32?
        var flags: UInt16 = 0
        /// The index of an earlier item whose bytes this one claims as its own (an overlapping "zip bomb").
        var sharesDataOf: Int?
    }

    var items: [Item] = []
    var zip64 = false
    /// Bytes in front of the archive (a self-extractor's stub): every stored offset is then off by this much.
    var stub: [UInt8] = []
    var comment = ""

    mutating func file(_ name: String, _ text: String, deflate: Bool = false, mode: UInt32 = 0o100644) {
        items.append(Item(name: name, data: Array(text.utf8), method: deflate ? 8 : 0, mode: mode))
    }
    mutating func file(_ name: String, bytes: [UInt8], deflate: Bool = false, mode: UInt32 = 0o100644) {
        items.append(Item(name: name, data: bytes, method: deflate ? 8 : 0, mode: mode))
    }
    mutating func folder(_ name: String, mode: UInt32 = 0o040755) {
        items.append(Item(name: name.hasSuffix("/") ? name : name + "/", mode: mode, isDirectory: true))
    }
    mutating func link(_ name: String, to target: String) {
        items.append(Item(name: name, data: Array(target.utf8), method: 0, mode: 0o120777))
    }

    // MARK: writing

    private static func crc(_ bytes: [UInt8]) -> UInt32 {
        UInt32(bytes.withUnsafeBufferPointer { crc32(crc32(0, nil, 0), $0.baseAddress, uInt($0.count)) })
    }

    static func compress(_ bytes: [UInt8]) -> [UInt8] {
        var stream = z_stream()
        deflateInit2_(&stream, 6, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        defer { deflateEnd(&stream) }
        var input = bytes
        var output = [UInt8](repeating: 0, count: Int(deflateBound(&stream, uLong(max(1, bytes.count)))) + 64)
        let produced: Int = input.withUnsafeMutableBufferPointer { inBuffer in
            output.withUnsafeMutableBufferPointer { outBuffer in
                stream.next_in = inBuffer.baseAddress
                stream.avail_in = uInt(inBuffer.count)
                stream.next_out = outBuffer.baseAddress
                stream.avail_out = uInt(outBuffer.count)
                zlib.deflate(&stream, Z_FINISH)
                return outBuffer.count - Int(stream.avail_out)
            }
        }
        return Array(output[0..<produced])
    }

    private static func dos(_ date: Date) -> (time: UInt16, date: UInt16) {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let d = UInt16((parts.year! - 1980) << 9 | parts.month! << 5 | parts.day!)
        let t = UInt16(parts.hour! << 11 | parts.minute! << 5 | parts.second! / 2)
        return (t, d)
    }

    func build() -> [UInt8] {
        var out: [UInt8] = stub
        func u16(_ v: UInt16) { out.append(UInt8(v & 0xFF)); out.append(UInt8(v >> 8)) }
        func u32(_ v: UInt32) { u16(UInt16(v & 0xFFFF)); u16(UInt16(v >> 16)) }
        func u64(_ v: UInt64) { u32(UInt32(v & 0xFFFF_FFFF)); u32(UInt32(v >> 32)) }
        func bytes(_ b: [UInt8]) { out.append(contentsOf: b) }

        struct Placed { var item: Item; var offset: UInt64; var packed: UInt64; var size: UInt64; var crc: UInt32; var nameBytes: [UInt8]; var flags: UInt16 }
        var placed: [Placed] = []
        for item in items {
            if let shared = item.sharesDataOf {
                var copy = placed[shared]
                copy.item = item
                copy.nameBytes = Array(item.name.utf8)
                placed.append(copy)
                continue
            }
            let payload = item.method == 8 ? Self.compress(item.data) : item.data
            let nameBytes = Array(item.name.utf8)
            let nonASCII = nameBytes.contains { $0 >= 0x80 }
            let flags = item.flags | (nonASCII ? 0x800 : 0)
            let size = item.declaredSize ?? UInt64(item.data.count)
            let crc = item.declaredCRC ?? Self.crc(item.data)
            let offset = UInt64(out.count - stub.count)
            let (time, date) = Self.dos(item.modified)
            u32(0x0403_4b50); u16(20); u16(flags); u16(item.method); u16(time); u16(date)
            u32(crc); u32(UInt32(truncatingIfNeeded: payload.count)); u32(UInt32(truncatingIfNeeded: size)); u16(UInt16(nameBytes.count)); u16(0)
            bytes(nameBytes); bytes(payload)
            placed.append(Placed(item: item, offset: offset, packed: UInt64(payload.count), size: size, crc: crc, nameBytes: nameBytes, flags: flags))
        }

        let directoryStart = UInt64(out.count - stub.count)
        for p in placed {
            let (time, date) = Self.dos(p.item.modified)
            var extra: [UInt8] = []
            var csize = UInt32(truncatingIfNeeded: p.packed), usize = UInt32(truncatingIfNeeded: p.size), offset = UInt32(truncatingIfNeeded: p.offset)
            if zip64 {
                csize = 0xFFFF_FFFF; usize = 0xFFFF_FFFF; offset = 0xFFFF_FFFF
                var field: [UInt8] = []
                for value in [p.size, p.packed, p.offset] { for shift in stride(from: 0, to: 64, by: 8) { field.append(UInt8((value >> UInt64(shift)) & 0xFF)) } }
                extra = [0x01, 0x00, UInt8(field.count), 0x00] + field
            }
            let external: UInt32 = (p.item.mode ?? 0) << 16 | (p.item.isDirectory ? 0x10 : 0)
            u32(0x0201_4b50); u16(0x031E); u16(20); u16(p.flags); u16(p.item.method); u16(time); u16(date)
            u32(p.crc); u32(csize); u32(usize); u16(UInt16(p.nameBytes.count)); u16(UInt16(extra.count)); u16(0); u16(0); u16(0)
            u32(external); u32(offset); bytes(p.nameBytes); bytes(extra)
        }
        let directorySize = UInt64(out.count - stub.count) - directoryStart
        let commentBytes = Array(comment.utf8)
        if zip64 {
            let recordOffset = UInt64(out.count - stub.count)
            u32(0x0606_4b50); u64(44); u16(45); u16(45); u32(0); u32(0)
            u64(UInt64(placed.count)); u64(UInt64(placed.count)); u64(directorySize); u64(directoryStart)
            u32(0x0706_4b50); u32(0); u64(recordOffset); u32(1)
            u32(0x0605_4b50); u16(0); u16(0); u16(0xFFFF); u16(0xFFFF); u32(0xFFFF_FFFF); u32(0xFFFF_FFFF); u16(UInt16(commentBytes.count))
        } else {
            u32(0x0605_4b50); u16(0); u16(0); u16(UInt16(placed.count)); u16(UInt16(placed.count)); u32(UInt32(directorySize)); u32(UInt32(directoryStart))
            u16(UInt16(commentBytes.count))
        }
        bytes(commentBytes)
        return out
    }

    func write(to url: URL) throws { try Data(build()).write(to: url) }
}
