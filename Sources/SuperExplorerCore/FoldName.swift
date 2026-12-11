import Foundation

/// What "the same name" means when the user TYPES a name — type-to-select, search, the path field. Case, accents and Unicode
/// form do not matter: Finder finds "Résumé.pdf" for "resume" and "Übergröße.txt" for "ubergr", whether macOS stored the name
/// decomposed (the accent as a separate character — how HFS+ and many apps write it) or composed.
///
/// This is for FINDING things only. File-system questions ("would this name clash?") keep their own, stricter rule — accents
/// matter there. (Ported from Hap's `shared/foldName.ts`; the rules are the same.)
public enum FoldName {
    /// Letters that do not decompose into base + accent, folded the way Finder matches them.
    private static let special: [Unicode.Scalar: String] = [
        "ß": "ss", "æ": "ae", "œ": "oe", "ø": "o", "ł": "l", "đ": "d", "ð": "d", "ς": "σ",
    ]

    /// `s` folded for comparison: no case, no accents (é → e, ü → u, ç → c, ë → e), no difference between composed and decomposed
    /// forms, and ß → ss, æ → ae, œ → oe, ø → o, ł → l, đ → d. Idempotent. Compare folded strings with `==` / `hasPrefix`.
    public static func fold(_ s: String) -> String {
        if isASCII(s) { return asciiLowercased(s) }  // the common case: no Foundation, one pass
        var out = String.UnicodeScalarView()
        for scalar in s.decomposedStringWithCanonicalMapping.lowercased().unicodeScalars {
            if (0x0300...0x036F).contains(scalar.value) { continue }  // the accents NFD split off
            if let replacement = special[scalar] {
                out.append(contentsOf: replacement.unicodeScalars)
            } else {
                out.append(scalar)
            }
        }
        return String(out).precomposedStringWithCanonicalMapping
    }

    public static func isASCII(_ s: String) -> Bool {
        s.utf8.allSatisfy { $0 < 0x80 }
    }

    private static func asciiLowercased(_ s: String) -> String {
        var bytes = Array(s.utf8)
        for i in bytes.indices where bytes[i] >= 0x41 && bytes[i] <= 0x5A { bytes[i] += 0x20 }
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: type to select

    /// What was typed, folded once per search (not once per name).
    public struct Needle: Sendable {
        let folded: String
        let bytes: [UInt8]
        let isASCII: Bool
        /// Letters (grapheme clusters) in the folded text: the first this-many letters of a name decide whether it matches.
        let length: Int
        /// The text as typed, composed and lower-cased: a name that starts with it spelt exactly so is the best match.
        let exact: String

        public init(_ typed: String) {
            folded = FoldName.fold(typed)
            bytes = Array(folded.utf8)
            isASCII = bytes.allSatisfy { $0 < 0x80 }
            length = folded.count
            exact = typed.precomposedStringWithCanonicalMapping.lowercased()
        }

        public var isEmpty: Bool { folded.isEmpty }
    }

    /// Does `name` start with what was typed, ignoring case, accents and Unicode form?
    public static func hasFoldedPrefix(_ name: String, needle: Needle) -> Bool {
        if needle.isEmpty { return false }
        var plain = true
        var matched = 0
        var matchedAll = needle.isASCII
        if needle.isASCII {
            for byte in name.utf8 {
                if byte >= 0x80 { plain = false; break }
                if matched == needle.bytes.count { return true }
                let lower = (byte >= 0x41 && byte <= 0x5A) ? byte + 0x20 : byte
                if lower != needle.bytes[matched] { matchedAll = false; break }
                matched += 1
            }
            if plain { return matchedAll && matched == needle.bytes.count }
        }
        // an accented name (or an accented prefix typed): fold only as many letters as the prefix needs — a letter never folds to
        // fewer than one, so the first `length` letters are enough
        return fold(String(name.prefix(needle.length))).hasPrefix(needle.folded)
    }

    /// Does `name` start with the folded prefix? (One-off form of `hasFoldedPrefix(_:needle:)`.)
    public static func hasFoldedPrefix(_ name: String, foldedPrefix: String) -> Bool {
        var needle = Needle(foldedPrefix)
        if needle.folded != foldedPrefix { needle = Needle(foldedPrefix) }
        return hasFoldedPrefix(name, needle: needle)
    }

    /// The first entry (in the order `name(i)` gives them) that starts with `typed` — ignoring case, accents and Unicode form: "res"
    /// finds Résumé.pdf whether macOS stored it as é or as e + ◌́. A name that starts with the prefix as typed, accents and all,
    /// wins over one that only matches without them: with resume.pdf and résumé.pdf side by side "resume" picks the first and
    /// "résumé" the second.
    public static func firstMatch(count: Int, typed: String, name: (Int) -> String) -> Int? {
        let needle = Needle(typed)
        if needle.isEmpty { return nil }
        var loose: Int?
        for i in 0..<count {
            let candidate = name(i)
            guard hasFoldedPrefix(candidate, needle: needle) else { continue }
            if candidate.precomposedStringWithCanonicalMapping.lowercased().hasPrefix(needle.exact) { return i }
            if loose == nil { loose = i }
        }
        return loose
    }
}
