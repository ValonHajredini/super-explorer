import Foundation

/// Which encoding a text spreadsheet (CSV / TSV) was read as.
public enum SheetTextEncoding: String, Sendable, Equatable {
    case utf8 = "UTF-8"
    case utf16LittleEndian = "UTF-16 LE"
    case utf16BigEndian = "UTF-16 BE"
    /// What a legacy export (an old Excel on Windows) writes: not valid UTF-8, so the single-byte Western set.
    case windows1252 = "Windows-1252"
}

/// Reads the bytes of a CSV / TSV as text: UTF-8 with or without a BOM, UTF-16 (BOM, or a clear zero-byte pattern),
/// and anything else as the Western single-byte set (Windows-1252) — which never fails, so a legacy file always opens.
public enum SheetTextDecoding {
    public struct Decoded: Sendable {
        public var text: String
        public var encoding: SheetTextEncoding
        /// The file began with a byte-order mark (removed from `text`).
        public var hadBOM: Bool
    }

    /// - Parameter truncated: `data` is the first part of a longer file, so it may stop in the middle of a character.
    ///
    /// The text is made straight from `data`'s bytes — no array of them, no array of code units in between: the file may be
    /// 50 MB, and every copy is another 50.
    public static func decode(_ data: Data, truncated: Bool = false) -> Decoded {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Decoded in
            let bytes = raw.bindMemory(to: UInt8.self)
            func from(_ offset: Int) -> UnsafeBufferPointer<UInt8> { UnsafeBufferPointer(rebasing: bytes[offset...]) }
            if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
                let rest = from(3)
                return Decoded(text: utf8(rest, truncated: truncated) ?? String(decoding: rest, as: UTF8.self), encoding: .utf8, hadBOM: true)
            }
            if bytes.count >= 2, bytes[0] == 0xFF, bytes[1] == 0xFE {
                return Decoded(text: utf16(from(2), littleEndian: true), encoding: .utf16LittleEndian, hadBOM: true)
            }
            if bytes.count >= 2, bytes[0] == 0xFE, bytes[1] == 0xFF {
                return Decoded(text: utf16(from(2), littleEndian: false), encoding: .utf16BigEndian, hadBOM: true)
            }
            // no BOM: UTF-16 text of mostly ASCII has a zero in every other byte, which valid UTF-8 text never has
            if let littleEndian = guessUTF16(bytes) {
                return Decoded(text: utf16(bytes, littleEndian: littleEndian), encoding: littleEndian ? .utf16LittleEndian : .utf16BigEndian, hadBOM: false)
            }
            if let text = utf8(bytes, truncated: truncated) { return Decoded(text: text, encoding: .utf8, hadBOM: false) }
            return Decoded(text: windows1252(bytes), encoding: .windows1252, hadBOM: false)
        }
    }

    /// `bytes` as UTF-8 when it is valid; a file cut in the middle of a character (`truncated`) is valid up to that character.
    private static func utf8(_ bytes: UnsafeBufferPointer<UInt8>, truncated: Bool) -> String? {
        let end = truncated ? completeUTF8Length(bytes) : bytes.count
        return String(validating: UnsafeBufferPointer(rebasing: bytes[..<end]), as: UTF8.self)
    }

    /// The length of `bytes` without a half-written UTF-8 sequence at its end.
    static func completeUTF8Length(_ bytes: UnsafeBufferPointer<UInt8>) -> Int {
        var index = bytes.count
        var back = 0
        while index > 0, back < 4 {
            index -= 1
            back += 1
            let byte = bytes[index]
            if byte & 0xC0 == 0x80 { continue }  // a continuation byte: look further back for its lead
            let expected = byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : byte >= 0xC0 ? 2 : 1
            return expected > back ? index : bytes.count
        }
        return bytes.count
    }

    private static func utf16(_ bytes: UnsafeBufferPointer<UInt8>, littleEndian: Bool) -> String {
        let count = bytes.count / 2
        guard count > 0, let base = bytes.baseAddress else { return "" }
        // the bytes ARE the code units when they are in this machine's byte order (every Mac's is little-endian) and start at
        // an even address: no copy
        if littleEndian, UInt16(littleEndian: 1) == 1, Int(bitPattern: base) % MemoryLayout<UInt16>.alignment == 0 {
            return base.withMemoryRebound(to: UInt16.self, capacity: count) { String(decoding: UnsafeBufferPointer(start: $0, count: count), as: UTF16.self) }
        }
        var units = [UInt16](repeating: 0, count: count)
        for i in 0..<count {
            let a = UInt16(bytes[2 * i]), b = UInt16(bytes[2 * i + 1])
            units[i] = littleEndian ? a | (b << 8) : (a << 8) | b
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// What Windows-1252 has at 0x80…0x9F, where ISO Latin 1 has control characters (€ „ … ™ and the typographic quotes); the five
    /// bytes it leaves undefined stay the control character of the same number, as the system's own decoder has them.
    private static let windows1252High: [UInt32] = [
        0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
        0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178,
    ]

    /// Every byte is a character in Windows-1252, so this never fails. Written as UTF-8 in one go (the system's decoder goes
    /// through UTF-16: twice the memory and six times the time for a 50 MB export).
    private static func windows1252(_ bytes: UnsafeBufferPointer<UInt8>) -> String {
        let high = windows1252High
        func scalar(_ byte: UInt8) -> UInt32 { byte < 0x80 || byte >= 0xA0 ? UInt32(byte) : high[Int(byte) - 0x80] }
        var length = 0
        for byte in bytes { length += byte < 0x80 ? 1 : scalar(byte) < 0x800 ? 2 : 3 }
        return String(unsafeUninitializedCapacity: length) { out in
            var o = 0
            for byte in bytes {
                if byte < 0x80 {
                    out[o] = byte
                    o += 1
                    continue
                }
                let value = scalar(byte)
                if value < 0x800 {
                    out[o] = UInt8(0xC0 | (value >> 6))
                    out[o + 1] = UInt8(0x80 | (value & 0x3F))
                    o += 2
                } else {
                    out[o] = UInt8(0xE0 | (value >> 12))
                    out[o + 1] = UInt8(0x80 | ((value >> 6) & 0x3F))
                    out[o + 2] = UInt8(0x80 | (value & 0x3F))
                    o += 3
                }
            }
            return o
        }
    }

    /// `true` = little-endian, `false` = big-endian, `nil` = not UTF-16. Looks at the first 4 KB: a zero in (nearly) every
    /// second byte and none in the others.
    private static func guessUTF16(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool? {
        let sample = min(bytes.count, 4096) & ~1
        guard sample >= 4 else { return nil }
        var zeroEven = 0, zeroOdd = 0
        for i in stride(from: 0, to: sample, by: 2) {
            if bytes[i] == 0 { zeroEven += 1 }
            if bytes[i + 1] == 0 { zeroOdd += 1 }
        }
        let pairs = sample / 2
        if zeroOdd * 10 >= pairs * 3, zeroEven == 0 { return true }
        if zeroEven * 10 >= pairs * 3, zeroOdd == 0 { return false }
        return nil
    }
}
