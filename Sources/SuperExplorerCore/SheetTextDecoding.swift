import Foundation

/// Which encoding a text spreadsheet (CSV / TSV) was read as.
public enum SheetTextEncoding: String, Sendable, Equatable {
    case utf8 = "UTF-8"
    case utf16LittleEndian = "UTF-16 LE"
    case utf16BigEndian = "UTF-16 BE"
    /// What a legacy export (an old Excel on Windows) writes: not valid UTF-8, so the single-byte Western set.
    case windows1252 = "Windows-1252"
    case latin1 = "ISO Latin 1"
}

/// Reads the bytes of a CSV / TSV as text: UTF-8 with or without a BOM, UTF-16 (BOM, or a clear zero-byte pattern),
/// and anything else as the Western single-byte set — which never fails, so a legacy file always opens.
public enum SheetTextDecoding {
    public struct Decoded: Sendable {
        public var text: String
        public var encoding: SheetTextEncoding
        /// The file began with a byte-order mark (removed from `text`).
        public var hadBOM: Bool
    }

    /// - Parameter truncated: `data` is the first part of a longer file, so it may stop in the middle of a character.
    public static func decode(_ data: Data, truncated: Bool = false) -> Decoded {
        let bytes = [UInt8](data)
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            return Decoded(text: utf8(Array(bytes[3...]), truncated: truncated) ?? lossy(Array(bytes[3...])), encoding: .utf8, hadBOM: true)
        }
        if bytes.count >= 2, bytes[0] == 0xFF, bytes[1] == 0xFE {
            return Decoded(text: utf16(Array(bytes[2...]), littleEndian: true), encoding: .utf16LittleEndian, hadBOM: true)
        }
        if bytes.count >= 2, bytes[0] == 0xFE, bytes[1] == 0xFF {
            return Decoded(text: utf16(Array(bytes[2...]), littleEndian: false), encoding: .utf16BigEndian, hadBOM: true)
        }
        // no BOM: UTF-16 text of mostly ASCII has a zero in every other byte, which valid UTF-8 text never has
        if let littleEndian = guessUTF16(bytes) {
            return Decoded(text: utf16(bytes, littleEndian: littleEndian), encoding: littleEndian ? .utf16LittleEndian : .utf16BigEndian, hadBOM: false)
        }
        if let text = utf8(bytes, truncated: truncated) { return Decoded(text: text, encoding: .utf8, hadBOM: false) }
        if let text = String(data: data, encoding: .windowsCP1252) { return Decoded(text: text, encoding: .windows1252, hadBOM: false) }
        return Decoded(text: String(data: data, encoding: .isoLatin1) ?? lossy(bytes), encoding: .latin1, hadBOM: false)
    }

    /// `bytes` as UTF-8 when it is valid; a file cut in the middle of a character (`truncated`) is valid up to that character.
    private static func utf8(_ bytes: [UInt8], truncated: Bool) -> String? {
        let end = truncated ? completeUTF8Length(bytes) : bytes.count
        return String(validating: bytes[..<end], as: UTF8.self)
    }

    private static func lossy(_ bytes: [UInt8]) -> String { String(decoding: bytes, as: UTF8.self) }

    /// The length of `bytes` without a half-written UTF-8 sequence at its end.
    static func completeUTF8Length(_ bytes: [UInt8]) -> Int {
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

    private static func utf16(_ bytes: [UInt8], littleEndian: Bool) -> String {
        let count = bytes.count / 2
        var units = [UInt16](repeating: 0, count: count)
        for i in 0..<count {
            let a = UInt16(bytes[2 * i]), b = UInt16(bytes[2 * i + 1])
            units[i] = littleEndian ? a | (b << 8) : (a << 8) | b
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// `true` = little-endian, `false` = big-endian, `nil` = not UTF-16. Looks at the first 4 KB: a zero in (nearly) every
    /// second byte and none in the others.
    private static func guessUTF16(_ bytes: [UInt8]) -> Bool? {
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
