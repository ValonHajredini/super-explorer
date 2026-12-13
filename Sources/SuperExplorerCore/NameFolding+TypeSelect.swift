import Foundation

/// Type-to-select on top of S1's `NameFolding` — the ONE folding the app has, so the list's type-to-select and search agree on
/// what "the same name" is (case, accents, Unicode form, ß → ss…). What is added here is only what typing a PREFIX needs: the typed
/// text folded once (`Needle`), "does this name start with it?" without folding the whole name, and a letter-by-letter fast path
/// for Latin names, because type-to-select asks it of every name of the list on every key (100,000 names in a big folder).
extension NameFolding {
    /// What was typed, folded once per search (not once per name).
    public struct Needle: Sendable {
        let folded: String
        let bytes: [UInt8]
        let isASCII: Bool
        /// Unicode scalars in the folded text: a name has been folded far enough once its folded form is this long.
        let scalarCount: Int
        /// The text as typed, composed and lower-cased: a name that starts with it spelt exactly so is the best match.
        let exact: String

        public init(_ typed: String) {
            folded = NameFolding.fold(typed)
            bytes = Array(folded.utf8)
            isASCII = bytes.allSatisfy { $0 < 0x80 }
            scalarCount = folded.unicodeScalars.count
            exact = typed.precomposedStringWithCanonicalMapping.lowercased()
        }

        public var isEmpty: Bool { folded.isEmpty }
    }

    /// Does `name` start with what was typed, ignoring case, accents and Unicode form? The same answer as
    /// `fold(name).hasPrefix(fold(typed))`, without folding all of `name`.
    public static func hasFoldedPrefix(_ name: String, needle: Needle) -> Bool {
        if needle.isEmpty { return false }
        // what was typed folds to plain ASCII (it nearly always does — "résumé" folds to "resume"): the name is folded letter by letter
        // on the way, without Foundation, as long as its letters are ASCII, Latin letters with accents or the accents NFD splits off
        if needle.isASCII, let answer = latinPrefixMatch(name, needle.bytes) { return answer }
        // a letter the table does not know (or an accented prefix that does not fold to ASCII): `fold` works letter by letter, so
        // the name is folded only until it is as long as the needle
        if isASCII(name) { return name.lowercased().hasPrefix(needle.folded) }
        var folded = ""
        var scalars = 0
        for letter in name {
            if scalars >= needle.scalarCount { break }
            let piece = foldCharacter(letter)
            folded += piece
            scalars += piece.unicodeScalars.count
        }
        return folded.hasPrefix(needle.folded)
    }

    /// Does `name` start with `foldedPrefix` (folded or not)? (One-off form of `hasFoldedPrefix(_:needle:)`.)
    public static func hasFoldedPrefix(_ name: String, foldedPrefix: String) -> Bool {
        hasFoldedPrefix(name, needle: Needle(foldedPrefix))
    }

    /// The Latin letters U+00C0–U+024F folded one by one, when the result is plain ASCII ("é" → "e", "Ü" → "u", "ß" → "ss",
    /// "Ø" → "o"); `nil` = that letter needs the full `fold`. Built from `fold` itself, so the fast path cannot disagree with it.
    static let latinFold: [[UInt8]?] = (0xC0...0x24F).map { value -> [UInt8]? in
        guard let scalar = Unicode.Scalar(UInt32(value)) else { return nil }
        let bytes = Array(fold(String(Character(scalar))).utf8)
        return !bytes.isEmpty && bytes.allSatisfy { $0 < 0x80 } ? bytes : nil
    }

    /// `name` folded letter by letter against the ASCII `needle` (type-to-select in 100,000 names asks this of every name on every
    /// key: Foundation's fold costs microseconds a name, this costs a few nanoseconds). `nil` = a letter it does not know — the
    /// caller then folds the name the slow way.
    static func latinPrefixMatch(_ name: String, _ needle: [UInt8]) -> Bool? {
        var matched = 0
        for scalar in name.unicodeScalars {
            if matched == needle.count { return true }
            let value = scalar.value
            if value < 0x80 {
                let byte = UInt8(value)
                if ((byte >= 0x41 && byte <= 0x5A) ? byte + 0x20 : byte) != needle[matched] { return false }
                matched += 1
            } else if value >= 0x300 && value <= 0x36F {
                continue  // an accent stored as its own character (NFD): fold drops it
            } else if value >= 0xC0 && value <= 0x24F, let folded = latinFold[Int(value - 0xC0)] {
                for byte in folded {
                    if matched == needle.count { return true }
                    if byte != needle[matched] { return false }
                    matched += 1
                }
            } else {
                return nil
            }
        }
        return matched == needle.count
    }

    /// The first entry (in the order `name(i)` gives them) that starts with `typed` — ignoring case, accents and Unicode form: "res"
    /// finds Résumé.pdf whether macOS stored it as é or as e + ◌́. A name that starts with the prefix as typed, accents and all,
    /// wins over one that only matches without them: with resume.pdf and résumé.pdf side by side "resume" picks the first and
    /// "résumé" the second. (Finder's type-to-select: from the top of the list each time.)
    public static func firstMatch(count: Int, typed: String, name: (Int) -> String) -> Int? {
        scanForPrefix(count: count, typed: typed, from: 0, name: name).hit
    }

    /// `firstMatch`, starting the scan at row `start` (a word that grows by a letter can only match from where the shorter word
    /// first did), and also saying where the FIRST name that starts with the text (as typed or not) is — the `start` of the next,
    /// longer word.
    static func scanForPrefix(count: Int, typed: String, from start: Int, name: (Int) -> String) -> (hit: Int?, firstStart: Int?) {
        let needle = Needle(typed)
        if needle.isEmpty { return (nil, nil) }
        var loose: Int?
        var i = max(0, start)
        while i < count {
            let candidate = name(i)
            if hasFoldedPrefix(candidate, needle: needle) {
                if candidate.precomposedStringWithCanonicalMapping.lowercased().hasPrefix(needle.exact) { return (i, loose ?? i) }
                if loose == nil { loose = i }
            }
            i += 1
        }
        return (loose, loose)
    }

    /// `firstMatch` over a list's entries, by name — here, in the optimised Core module: a 100,000-row list is scanned on every key.
    public static func firstMatch(in entries: [FileEntry], typed: String) -> Int? {
        firstMatch(count: entries.count, typed: typed) { entries[$0].name }
    }
}
