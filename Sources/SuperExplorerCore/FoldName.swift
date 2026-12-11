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

    /// Does `name` start with what was typed, ignoring case, accents and Unicode form?
    /// `foldedPrefix` is `fold(typed)`, computed once per search.
    public static func hasFoldedPrefix(_ name: String, foldedPrefix: String) -> Bool {
        if foldedPrefix.isEmpty { return false }
        if isASCII(name) && isASCII(foldedPrefix) {
            // no allocation: compare bytes, lower-casing the name's on the fly
            var matched = 0
            let needle = Array(foldedPrefix.utf8)
            for byte in name.utf8 {
                if matched == needle.count { return true }
                let lower = (byte >= 0x41 && byte <= 0x5A) ? byte + 0x20 : byte
                if lower != needle[matched] { return false }
                matched += 1
            }
            return matched == needle.count
        }
        return fold(name).hasPrefix(foldedPrefix)
    }

    /// The first entry (in the order `names` gives them) that starts with `typed` — ignoring case, accents and Unicode form: "res"
    /// finds Résumé.pdf whether macOS stored it as é or as e + ◌́. A name that starts with the prefix as typed, accents and all,
    /// wins over one that only matches without them: with resume.pdf and résumé.pdf side by side "resume" picks the first and
    /// "résumé" the second.
    public static func firstMatch(count: Int, typed: String, name: (Int) -> String) -> Int? {
        let folded = fold(typed)
        if folded.isEmpty { return nil }
        let exactPrefix = typed.precomposedStringWithCanonicalMapping.lowercased()
        var loose: Int?
        for i in 0..<count {
            let candidate = name(i)
            guard hasFoldedPrefix(candidate, foldedPrefix: folded) else { continue }
            if candidate.precomposedStringWithCanonicalMapping.lowercased().hasPrefix(exactPrefix) { return i }
            if loose == nil { loose = i }
        }
        return loose
    }
}
