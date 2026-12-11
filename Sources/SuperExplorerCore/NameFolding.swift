import Foundation

/// Name folding: what "the same name" means when the user TYPES a name — search, type-to-select, the path bar. Case, accents
/// and Unicode form do not matter: Finder finds "Résumé.pdf" for "resume" and "Übergröße.txt" for "ubergr", whether macOS
/// stored the name decomposed (the accent as a separate character) or composed. Ported from Hap's `shared/foldName.ts`
/// (Q2.6). L1 (type-to-select) may use the same `NameFolding.fold`.
///
/// This is for FINDING things only. File-system questions ("would this name clash?") keep their own, stricter rule
/// (`FileNaming`: accents matter).
public enum NameFolding {
    /// Letters that do not decompose into base + accent but that Finder treats as plain ones.
    private static let special: [Character: String] = [
        "ß": "ss", "æ": "ae", "œ": "oe", "ø": "o", "ł": "l", "đ": "d", "ð": "d", "ς": "σ",
    ]

    /// `s` folded for comparison: no case, no accents (é → e, ü → u, ç → c), the same whatever the Unicode form, and the
    /// letters Finder treats as plain ones (ß → ss, æ → ae, œ → oe, ø → o, ł → l, đ → d). Idempotent. Compare folded strings.
    public static func fold(_ s: String) -> String {
        if isASCII(s) { return s.lowercased() }
        var out = ""
        out.reserveCapacity(s.utf8.count)
        for ch in s { out += foldCharacter(ch) }
        return out
    }

    /// One written letter (a base with its accents) folded. A `Character` is a grapheme cluster, so "e" + combining acute and
    /// the precomposed "é" are the same here.
    static func foldCharacter(_ ch: Character) -> String {
        // lower-case first: Σ / İ and friends change shape with case, the special letters only exist in lower case
        let lowered = String(ch).lowercased()
        var out = ""
        for scalar in lowered.decomposedStringWithCanonicalMapping.unicodeScalars where !isCombiningMark(scalar) {
            if let replacement = special[Character(scalar)] {
                out += replacement
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out.precomposedStringWithCanonicalMapping
    }

    /// The combining diacritical marks NFD splits off a letter (U+0300–U+036F).
    private static func isCombiningMark(_ scalar: Unicode.Scalar) -> Bool { (0x0300...0x036F).contains(scalar.value) }

    static func isASCII(_ s: String) -> Bool { s.utf8.allSatisfy { $0 < 0x80 } }

    /// Where `query` occurs in `text`, ignoring case, accents and Unicode form, as ranges of the ORIGINAL text — so a
    /// highlight covers the letters the user sees, accents included ("resume" in "Résumé" marks all of it; "ss" in "Straße"
    /// marks the ß). Ascending and never overlapping. The query is used as typed (callers trim it).
    public static func matchRanges(of query: String, in text: String) -> [Range<String.Index>] {
        guard !text.isEmpty else { return [] }
        let needle = Array(fold(query).unicodeScalars)
        guard !needle.isEmpty else { return [] }

        // the folded text letter by letter, remembering which letter of the original each folded scalar came from
        var folded: [Unicode.Scalar] = []
        var origin: [(start: String.Index, end: String.Index)] = []
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(after: index)
            for scalar in foldCharacter(text[index]).unicodeScalars {
                folded.append(scalar)
                origin.append((index, next))
            }
            index = next
        }
        guard folded.count >= needle.count else { return [] }

        var out: [Range<String.Index>] = []
        var at = 0
        while at + needle.count <= folded.count {
            if folded[at..<(at + needle.count)].elementsEqual(needle) {
                let start = origin[at].start
                let end = origin[at + needle.count - 1].end
                if let last = out.last, start < last.upperBound {
                    out[out.count - 1] = last.lowerBound..<max(last.upperBound, end)  // two halves of one letter (ß)
                } else {
                    out.append(start..<end)
                }
                at += needle.count
            } else {
                at += 1
            }
        }
        return out
    }
}

/// "Does this name contain what the user typed?" — fast. The query is folded once; an all-ASCII name (nearly every name) is
/// matched on its raw UTF-8 bytes without making a `String` of it, so a walk over a million names allocates for the matches only.
public struct NameMatcher: Sendable {
    /// The folded query. Empty when nothing was typed or the query was nothing but accents: such a matcher matches nothing
    /// (never "every file").
    public let needle: String
    private let asciiNeedle: [UInt8]?

    public init(query: String) {
        let folded = NameFolding.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        needle = folded
        asciiNeedle = (!folded.isEmpty && NameFolding.isASCII(folded)) ? Array(folded.utf8) : nil
    }

    public var isEmpty: Bool { needle.isEmpty }

    /// `name` as it is stored in the file system.
    public func matches(_ name: String) -> Bool {
        guard !needle.isEmpty else { return false }
        return NameFolding.fold(name).contains(needle)
    }

    /// The raw bytes of a name (`readdir`'s `d_name`). ASCII names with an ASCII query — the common case — never become a `String`.
    public func matches(utf8 bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        guard !needle.isEmpty else { return false }
        var ascii = true
        for byte in bytes where byte >= 0x80 {
            ascii = false
            break
        }
        if ascii, let query = asciiNeedle { return Self.containsFolding(bytes, query) }
        return matches(String(decoding: bytes, as: UTF8.self))
    }

    /// Case-insensitive substring search over ASCII bytes (`query` is already lower-case).
    private static func containsFolding(_ hay: UnsafeBufferPointer<UInt8>, _ query: [UInt8]) -> Bool {
        let n = hay.count, m = query.count
        guard m <= n else { return false }
        @inline(__always) func lower(_ b: UInt8) -> UInt8 { (b >= 0x41 && b <= 0x5A) ? b | 0x20 : b }
        let first = query[0]
        var i = 0
        while i + m <= n {
            if lower(hay[i]) == first {
                var j = 1
                while j < m, lower(hay[i + j]) == query[j] { j += 1 }
                if j == m { return true }
            }
            i += 1
        }
        return false
    }
}
