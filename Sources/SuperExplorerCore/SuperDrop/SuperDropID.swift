import CryptoKit
import Foundation

/// RFC 4648 base32 (upper case, alphabet `A–Z 2–7`), no padding. Super Drop only ever encodes the 20 bytes of an ID (→ 32 characters),
/// but the codec is general so the rule book's wording ("RFC 4648 base32, no padding") is what the code does.
public enum SuperDropBase32 {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".utf8)

    public static func encode(_ bytes: [UInt8]) -> String {
        var out: [UInt8] = []
        var buffer: UInt32 = 0
        var bits = 0
        for byte in bytes {
            buffer = (buffer << 8) | UInt32(byte)
            bits += 8
            while bits >= 5 {
                out.append(alphabet[Int((buffer >> UInt32(bits - 5)) & 31)])
                bits -= 5
            }
            buffer &= (1 << UInt32(bits)) - 1
        }
        if bits > 0 { out.append(alphabet[Int((buffer << UInt32(5 - bits)) & 31)]) }
        return String(decoding: out, as: UTF8.self)
    }

    /// `nil` for a character outside the alphabet (upper case only) or a length that is not a whole number of bytes plus < 5 spare bits.
    public static func decode(_ text: String) -> [UInt8]? {
        var out: [UInt8] = []
        var buffer: UInt32 = 0
        var bits = 0
        for scalar in text.utf8 {
            guard let value = alphabet.firstIndex(of: scalar) else { return nil }
            buffer = (buffer << 5) | UInt32(value)
            bits += 5
            if bits >= 8 {
                out.append(UInt8((buffer >> UInt32(bits - 8)) & 0xFF))
                bits -= 8
            }
            buffer &= (1 << UInt32(bits)) - 1
        }
        return bits < 5 && buffer == 0 ? out : nil
    }
}

/// The ID of a computer (NB1, rule book §3): the first 20 bytes of the SHA-256 of its public key in X9.63 uncompressed form
/// (`04 ‖ X ‖ Y`, 65 bytes). It is shown as 32 base32 characters in four groups of eight, `7K3QM2XA-…`; the first group is the "short
/// ID" under a name. The ID is a name for a key: **it proves nothing by itself** — only the TLS handshake of NB2 proves the computer has the key.
public struct SuperDropID: Hashable, Sendable, Comparable, CustomStringConvertible {
    public static let byteCount = 20
    public static let publicKeyByteCount = 65

    public let bytes: [UInt8]

    public init?(bytes: [UInt8]) {
        guard bytes.count == Self.byteCount else { return nil }
        self.bytes = bytes
    }

    /// The ID of the key whose X9.63 form is `publicKey` (`nil` unless it is 65 bytes starting with 0x04 — and, the point being on the
    /// curve, a key CryptoKit accepts).
    public static func make(publicKeyX963 publicKey: Data) -> SuperDropID? {
        guard publicKey.count == publicKeyByteCount, publicKey.first == 0x04,
            (try? P256.Signing.PublicKey(x963Representation: publicKey)) != nil
        else { return nil }
        return SuperDropID(bytes: Array(SHA256.hash(data: publicKey).prefix(byteCount)))
    }

    /// The 32 characters, no dashes.
    public var compact: String { SuperDropBase32.encode(bytes) }

    /// `XXXXXXXX-XXXXXXXX-XXXXXXXX-XXXXXXXX`.
    public var string: String {
        let text = Array(compact)
        return stride(from: 0, to: text.count, by: 8).map { String(text[$0..<min($0 + 8, text.count)]) }.joined(separator: "-")
    }

    /// The first group: what a map shows under a computer's name.
    public var shortString: String { String(compact.prefix(8)) }

    public var description: String { string }

    public var hex: String { bytes.map { String(format: "%02x", $0) }.joined() }

    /// The canonical form only: four groups of eight characters of `A–Z 2–7`, dashes between. Lower case, other groupings and
    /// whitespace are not an ID (every app must read exactly the same set of strings).
    public static func parse(_ text: String) -> SuperDropID? {
        let groups = text.split(separator: "-", omittingEmptySubsequences: false)
        guard groups.count == 4, groups.allSatisfy({ $0.utf8.count == 8 }) else { return nil }
        guard let bytes = SuperDropBase32.decode(groups.joined()), let id = SuperDropID(bytes: bytes) else { return nil }
        return id.string == text ? id : nil
    }

    public static func < (a: SuperDropID, b: SuperDropID) -> Bool { a.compact < b.compact }

    // MARK: the Bonjour instance name

    /// `SD-` + the 32 characters: stable, derived from the ID, so two computers called "OFFICE-PC" never collide (≤ 63 bytes).
    public var instanceName: String { "SD-" + compact }

    /// The ID an instance name names. A name that mDNS made unique by appending ` (2)` is read too: the suffix is dropped.
    public static func parse(instanceName name: String) -> SuperDropID? {
        guard name.hasPrefix("SD-") else { return nil }
        var rest = Substring(name.dropFirst(3))
        if let open = rest.firstIndex(of: " ") {
            let suffix = rest[open...]
            guard suffix.hasPrefix(" ("), suffix.hasSuffix(")"), suffix.count > 3,
                suffix.dropFirst(2).dropLast().allSatisfy({ $0.isASCII && $0.isNumber })
            else { return nil }
            rest = rest[..<open]
        }
        guard rest.utf8.count == 32, let bytes = SuperDropBase32.decode(String(rest)), let id = SuperDropID(bytes: bytes),
            id.compact == rest
        else { return nil }
        return id
    }
}

/// The small picture that goes with an ID (rule book §4): a 5 × 5 pattern, mirrored left to right, and one of eight system colours.
/// The mapping is exact so every app draws the same picture for the same ID.
public struct SuperDropIdenticon: Equatable, Sendable {
    /// The eight colours, by name: each app takes its own system colour of that name (no hex on the wire or in the rule book).
    public static let hueNames = ["red", "orange", "yellow", "green", "teal", "blue", "purple", "pink"]

    /// 5 rows of 5 columns; `cells[row][column]`, row 0 on top.
    public let cells: [[Bool]]
    public let hueIndex: Int
    /// NB10 (§17.6): the colour the computer chose for itself, or `nil`.
    public let chosenHueIndex: Int?

    public var hueName: String { Self.hueNames[hueIndex] }

    /// Bits 0…14 are the first 15 bits of the ID, most significant bit first (byte 0 bit 7 is bit 0). Bit `row × 3 + column` is the
    /// cell in column 0, 1 or 2 of that row; column 3 copies column 1 and column 4 copies column 0. The hue is byte 2 mod 8. A pattern
    /// with no cell set gets its centre cell (row 2, column 2) set, so a picture is never empty.
    /// The hue name for a chosen colour (ASCII case-insensitive, no spaces); `nil` when it is none of the eight.
    public static func hueName(chosen text: String) -> String? {
        let lower = asciiLowercased(text)
        return hueNames.contains(lower) ? lower : nil
    }

    /// The colour drawn: the chosen one when there is one, else the ID's.
    public var drawnHueIndex: Int { chosenHueIndex ?? hueIndex }

    public init(id: SuperDropID, chosen: String? = nil) {
        func bit(_ index: Int) -> Bool { (id.bytes[index / 8] >> UInt8(7 - index % 8)) & 1 == 1 }
        var grid = (0..<5).map { row -> [Bool] in
            let left = (0..<3).map { bit(row * 3 + $0) }
            return [left[0], left[1], left[2], left[1], left[0]]
        }
        if !grid.joined().contains(true) { grid[2][2] = true }
        cells = grid
        hueIndex = Int(id.bytes[2]) % 8
        chosenHueIndex = chosen.flatMap { Self.hueName(chosen: $0) }.flatMap { Self.hueNames.firstIndex(of: $0) }
    }

    /// `"#.#.#"` per row — the form the rule book's samples use.
    public var rows: [String] { cells.map { String($0.map { $0 ? "#" : "." }) } }
}
