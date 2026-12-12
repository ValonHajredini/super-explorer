import Foundation

// A small, safe syntax tokenizer for the preview (Hap used highlight.js; here it is ours, so there is no dependency and no regular
// expression to backtrack). One left-to-right pass over the UTF-16 units: every loop advances by at least one unit, no pattern is
// ever retried, and a file is scanned only up to `SyntaxHighlighter.limit`, so the cost is linear in a bounded size whatever the
// content. The result is a list of coloured spans in UTF-16 offsets (what `NSRange` / `NSAttributedString` use); the app maps a
// kind to a system colour. Spans never overlap and come in order; text that is in no span is plain.

public enum SyntaxKind: UInt8, Sendable, CaseIterable {
    case keyword, type, string, number, comment, function, attribute, literal, property, tag, variable
    /// Markdown source: a heading line, a link, `**bold**` / `*emphasis*`; diffs: an added / removed line; `meta` = directives, doctypes, hunk headers.
    case heading, link, emphasis, inserted, deleted, meta
}

public struct HighlightSpan: Equatable, Sendable {
    public var kind: SyntaxKind
    public var location: Int
    public var length: Int
    public init(kind: SyntaxKind, location: Int, length: Int) {
        self.kind = kind
        self.location = location
        self.length = length
    }
    public var end: Int { location + length }
}

public enum SyntaxHighlighter {
    /// Colours are computed for the first 200,000 characters (UTF-16 units; about 200 KB of source) of a file; the rest stays plain.
    public static let limit = 200_000

    /// How much of `text` `spans` looks at (in UTF-16 units).
    public static func scannedLength(of text: String, limit: Int = SyntaxHighlighter.limit) -> Int {
        min(text.utf16.count, limit)
    }

    /// The coloured spans of `text` written in `language`.
    public static func spans(in text: String, language: SyntaxLanguage, limit: Int = SyntaxHighlighter.limit) -> [HighlightSpan] {
        guard language != .plain, limit > 0 else { return [] }
        var tokenizer = Tokenizer(units: Array(text.utf16.prefix(limit)))
        tokenizer.run(language, 0..<tokenizer.u.count)
        return tokenizer.spans
    }
}

// MARK: - the tokenizer

struct Tokenizer {
    let u: [UInt16]
    var spans: [HighlightSpan] = []

    init(units: [UInt16]) { u = units }

    // character helpers (ASCII codes)
    static let tab: UInt16 = 9, lf: UInt16 = 10, cr: UInt16 = 13, space: UInt16 = 32
    static func ascii(_ s: String) -> [UInt16] { Array(s.utf16) }

    @inline(__always) static func isDigit(_ c: UInt16) -> Bool { c >= 0x30 && c <= 0x39 }
    @inline(__always) static func isLetter(_ c: UInt16) -> Bool { (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) }
    @inline(__always) static func isUpper(_ c: UInt16) -> Bool { c >= 0x41 && c <= 0x5A }
    @inline(__always) static func isLower(_ c: UInt16) -> Bool { c >= 0x61 && c <= 0x7A }
    @inline(__always) static func isNewline(_ c: UInt16) -> Bool { c == lf || c == cr }
    @inline(__always) static func isBlank(_ c: UInt16) -> Bool { c == space || c == tab }
    @inline(__always) static func isHex(_ c: UInt16) -> Bool { isDigit(c) || (c >= 0x41 && c <= 0x46) || (c >= 0x61 && c <= 0x66) }
    /// Anything outside ASCII counts as part of a word (accented letters, CJK…).
    @inline(__always) static func isWordStart(_ c: UInt16) -> Bool { isLetter(c) || c == 0x5F || c > 0x7F }
    @inline(__always) static func isWordPart(_ c: UInt16) -> Bool { isWordStart(c) || isDigit(c) }

    mutating func add(_ kind: SyntaxKind, _ from: Int, _ to: Int) {
        guard to > from else { return }
        // adjacent spans of one kind become one (fewer attribute runs for the text view)
        if let last = spans.last, last.kind == kind, last.end == from {
            spans[spans.count - 1].length += to - from
        } else {
            spans.append(HighlightSpan(kind: kind, location: from, length: to - from))
        }
    }

    func hasPrefix(_ p: [UInt16], at i: Int, end: Int) -> Bool {
        guard !p.isEmpty, i + p.count <= end else { return false }
        for k in 0..<p.count where u[i + k] != p[k] { return false }
        return true
    }

    /// The index of the end of the line `i` is on (the newline itself is not included).
    func lineEnd(from i: Int, end: Int) -> Int {
        var j = i
        while j < end, !Tokenizer.isNewline(u[j]) { j += 1 }
        return j
    }

    func word(_ from: Int, _ to: Int) -> String { String(decoding: u[from..<to], as: UTF16.self) }

    /// Dispatches to the scanner of `language` over `range`.
    mutating func run(_ language: SyntaxLanguage, _ range: Range<Int>) {
        switch language {
        case .plain: return
        case .html, .xml: markup(range, language)
        case .css: css(range)
        case .markdown: markdown(range)
        case .diff: diff(range)
        default:
            if let spec = LanguageSpec.spec(for: language) { generic(range, spec) }
        }
    }

    // MARK: generic (C-like and script languages)

    mutating func generic(_ range: Range<Int>, _ spec: LanguageSpec) {
        var i = range.lowerBound
        let end = range.upperBound
        var lineHasContent = false
        var pending: SyntaxKind?  // the next identifier is the name of a declaration (func / class …)
        while i < end {
            let c = u[i]
            if Tokenizer.isNewline(c) { lineHasContent = false; i += 1; continue }
            if Tokenizer.isBlank(c) { i += 1; continue }
            let atLineStart = !lineHasContent
            lineHasContent = true

            // comments
            if spec.startsLineComment(at: i, in: self, end: end, atLineStart: atLineStart) {
                let e = lineEnd(from: i, end: end)
                add(.comment, i, e)
                i = e
                continue
            }
            if let block = spec.blockComments.first(where: { hasPrefix($0.open, at: i, end: end) }) {
                let e = skipBlock(from: i + block.open.count, end: end, open: block.open, close: block.close, nests: block.nests)
                add(.comment, i, e)
                i = e
                continue
            }

            // strings
            if let rule = spec.strings.first(where: { hasPrefix($0.open, at: i, end: end) && spec.opensString($0, at: i, in: self, end: end) }) {
                let e = skipString(from: i + rule.open.count, end: end, rule: rule)
                var kind = rule.kind
                if spec.stringKeys, kind == .string, nextSignificantIsColon(after: e, end: end) { kind = .property }
                add(kind, i, e)
                i = e
                pending = nil
                continue
            }

            // numbers
            if Tokenizer.isDigit(c) || (c == 0x2E && i + 1 < end && Tokenizer.isDigit(u[i + 1]) && (i == range.lowerBound || !Tokenizer.isWordPart(u[i - 1]))) {
                let e = skipNumber(from: i, end: end)
                add(.number, i, e)
                i = e
                pending = nil
                continue
            }

            // prefixed names: @attribute, $variable, #directive, :symbol
            if let handled = spec.prefixed(at: i, in: self, end: end, atLineStart: atLineStart) {
                add(handled.kind, i, handled.end)
                i = handled.end
                pending = nil
                // `#include <stdio.h>`: the header's name is a string
                if spec.includeAngles, handled.kind == .meta {
                    var j = i
                    while j < end, Tokenizer.isBlank(u[j]) { j += 1 }
                    if j < end, u[j] == 0x3C {
                        var k = j + 1
                        while k < end, u[k] != 0x3E, !Tokenizer.isNewline(u[k]) { k += 1 }
                        if k < end, u[k] == 0x3E {
                            add(.string, j, k + 1)
                            i = k + 1
                        }
                    }
                }
                continue
            }

            // words
            if Tokenizer.isWordStart(c) || (spec.identifiersMayStartWith.contains(c)) {
                var e = i + 1
                while e < end, Tokenizer.isWordPart(u[e]) || spec.identifierExtras.contains(u[e]) { e += 1 }
                // a YAML key ends before its colon; a trailing "-" is not part of a word
                while e > i + 1, spec.identifierExtras.contains(u[e - 1]), u[e - 1] == 0x2E || u[e - 1] == 0x2D { e -= 1 }
                // a string prefix (Python's f"…", r"…", b"…")
                if spec.stringPrefixes, e - i <= 2, e < end, u[e] == 0x22 || u[e] == 0x27, spec.isStringPrefix(word(i, e)) {
                    let quote = u[e]
                    if let rule = spec.strings.first(where: { hasPrefix($0.open, at: e, end: end) && $0.open[0] == quote }) {
                        let stop = skipString(from: e + rule.open.count, end: end, rule: rule)
                        add(.string, i, stop)
                        i = stop
                        continue
                    }
                }
                classifyWord(i, e, end: end, spec: spec, atLineStart: atLineStart, pending: &pending)
                i = e
                continue
            }

            // anything else (operators, brackets): plain
            if spec.sectionHeaders, atLineStart, c == 0x5B {  // [section] in an INI / TOML file
                let e = lineEnd(from: i, end: end)
                var close = e
                while close > i, u[close - 1] != 0x5D { close -= 1 }
                if close > i + 1 {
                    add(.type, i, close)
                    i = close
                    continue
                }
            }
            pending = nil
            i += 1
        }
    }

    mutating func classifyWord(_ from: Int, _ to: Int, end: Int, spec: LanguageSpec, atLineStart: Bool, pending: inout SyntaxKind?) {
        let length = to - from
        // a key (`name:` in YAML, `name =` in INI, a Makefile target)
        if spec.keyColon, followedByKeyColon(at: to, end: end) { add(.property, from, to); pending = nil; return }
        if spec.keyEquals, atLineStart, followedByEquals(at: to, end: end) { add(.property, from, to); pending = nil; return }
        if spec.targetColon, atLineStart, followedByTargetColon(at: to, end: end) { add(.function, from, to); pending = nil; return }

        var text = ""
        if length <= 24 {
            text = word(from, to)
            if spec.caseInsensitive { text = text.lowercased() }
        }
        let lineStartOnly = spec.keywordsOnlyAtLineStart && !atLineStart
        if !text.isEmpty {
            if !lineStartOnly, spec.keywords.contains(text) {
                add(.keyword, from, to)
                pending = spec.declaresType.contains(text) ? .type : (spec.declaresFunction.contains(text) ? .function : nil)
                return
            }
            if spec.literals.contains(text) { add(.literal, from, to); pending = nil; return }
            if spec.types.contains(text) { add(.type, from, to); pending = nil; return }
            if spec.functions.contains(text) { add(.function, from, to); pending = nil; return }
        }
        if let declared = pending {
            add(declared, from, to)
            pending = nil
            return
        }
        pending = nil
        // Rust / Swift style: `println!(…)`
        if spec.macros, to < end, u[to] == 0x21, to + 1 < end, u[to + 1] == 0x28 || u[to + 1] == 0x5B || u[to + 1] == 0x7B {
            add(.function, from, to + 1)
            return
        }
        // a call: a name directly followed by "("
        var j = to
        while j < end, Tokenizer.isBlank(u[j]) { j += 1 }
        if j < end, u[j] == 0x28 {
            if spec.capitalizedAreTypes, Tokenizer.isUpper(u[from]) { add(.type, from, to) } else { add(.function, from, to) }
            return
        }
        // Capitalised names are types in the languages that follow that convention (not SHOUTING_CONSTANTS)
        if spec.capitalizedAreTypes, Tokenizer.isUpper(u[from]) {
            var hasLower = false
            for k in from..<to where Tokenizer.isLower(u[k]) { hasLower = true; break }
            if hasLower { add(.type, from, to) }
        }
    }

    func followedByKeyColon(at i: Int, end: Int) -> Bool {
        guard i < end, u[i] == 0x3A else { return false }
        return i + 1 >= end || Tokenizer.isBlank(u[i + 1]) || Tokenizer.isNewline(u[i + 1])
    }

    func followedByEquals(at i: Int, end: Int) -> Bool {
        var j = i
        while j < end, Tokenizer.isBlank(u[j]) { j += 1 }
        return j < end && u[j] == 0x3D
    }

    /// `name:` at the start of a Makefile line, but not `name := value`.
    func followedByTargetColon(at i: Int, end: Int) -> Bool {
        var j = i
        while j < end, Tokenizer.isBlank(u[j]) { j += 1 }
        guard j < end, u[j] == 0x3A else { return false }
        return !(j + 1 < end && u[j + 1] == 0x3D)
    }

    func nextSignificantIsColon(after i: Int, end: Int) -> Bool {
        var j = i
        while j < end, Tokenizer.isBlank(u[j]) { j += 1 }
        return j < end && u[j] == 0x3A
    }

    // MARK: skipping

    /// The index after a block comment whose opener ends at `from`.
    func skipBlock(from: Int, end: Int, open: [UInt16], close: [UInt16], nests: Bool) -> Int {
        var i = from
        var depth = 1
        while i < end {
            if hasPrefix(close, at: i, end: end) {
                depth -= 1
                i += close.count
                if depth == 0 { return i }
            } else if nests, hasPrefix(open, at: i, end: end) {
                depth += 1
                i += open.count
            } else {
                i += 1
            }
        }
        return end
    }

    /// The index after a string whose opener ends at `from`. A single-line string ends at the end of its line, closed or not.
    func skipString(from: Int, end: Int, rule: StringRule) -> Int {
        var i = from
        while i < end {
            let c = u[i]
            if let escape = rule.escape, c == escape {
                i += 2
                continue
            }
            if hasPrefix(rule.close, at: i, end: end) { return i + rule.close.count }
            if !rule.multiline, Tokenizer.isNewline(c) { return i }
            i += 1
        }
        return min(i, end)
    }

    /// 0x1F, 3.14, 1_000, 0b1010, 2e-5, 10px (a number and its suffix are one word); `1..<5` stays two numbers and a range.
    func skipNumber(from: Int, end: Int) -> Int {
        var i = from
        let isHex = u[i] == 0x30 && i + 1 < end && (u[i + 1] == 0x78 || u[i + 1] == 0x58)
        while i < end {
            let c = u[i]
            if Tokenizer.isDigit(c) || c == 0x5F || (c >= 0x61 && c <= 0x7A) || (c >= 0x41 && c <= 0x5A) {
                i += 1
            } else if c == 0x2E, i + 1 < end, Tokenizer.isDigit(u[i + 1]) {
                i += 1
            } else if (c == 0x2B || c == 0x2D), !isHex, i > from, u[i - 1] == 0x65 || u[i - 1] == 0x45 {
                i += 1
            } else if c == 0x25, i > from, Tokenizer.isDigit(u[i - 1]) {  // 50%
                i += 1
                break
            } else {
                break
            }
        }
        return max(i, from + 1)
    }
}

// MARK: - language descriptions

struct StringRule {
    var open: [UInt16]
    var close: [UInt16]
    var escape: UInt16? = 0x5C
    var multiline = false
    var kind: SyntaxKind = .string
    init(_ open: String, close: String? = nil, escape: UInt16? = 0x5C, multiline: Bool = false) {
        self.open = Tokenizer.ascii(open)
        self.close = Tokenizer.ascii(close ?? open)
        self.escape = escape
        self.multiline = multiline
    }
}

struct BlockComment {
    var open: [UInt16]
    var close: [UInt16]
    var nests: Bool
    init(_ open: String, _ close: String, nests: Bool = false) {
        self.open = Tokenizer.ascii(open)
        self.close = Tokenizer.ascii(close)
        self.nests = nests
    }
}

struct LanguageSpec {
    var lineComments: [[UInt16]] = []
    /// `#` in a shell script or a YAML file only starts a comment after a blank (or at the start of the line): `$#`, `a#b`, `#fff`.
    var commentNeedsBlankBefore = false
    /// INI / TOML: `#` and `;` count at the start of a line only.
    var commentOnlyAtLineStart = false
    var blockComments: [BlockComment] = []
    var strings: [StringRule] = []
    /// A string rule that is a character literal and not a lifetime (Rust: `'a'` is a char, `'a` a lifetime).
    var rustChars = false
    var stringKeys = false
    var stringPrefixes = false
    var keywords: Set<String> = []
    var types: Set<String> = []
    var functions: Set<String> = []
    var literals: Set<String> = []
    var declaresType: Set<String> = []
    var declaresFunction: Set<String> = []
    var caseInsensitive = false
    var keywordsOnlyAtLineStart = false
    var capitalizedAreTypes = false
    var macros = false
    var keyColon = false
    var keyEquals = false
    var sectionHeaders = false
    var targetColon = false
    /// A character that starts a name besides a letter (`$` in JavaScript), and characters that may be inside one (`-` and `.` in YAML).
    var identifiersMayStartWith: Set<UInt16> = []
    var identifierExtras: Set<UInt16> = []
    /// `@name`, `$name`, `:name` … → the kind of the span.
    var prefixes: [UInt16: SyntaxKind] = [:]
    /// `#include`, `#if`: a directive. `directiveAnywhere` = Swift's `#if` / `#available` at any place, else only the first word of a line.
    var directive = false
    var directiveAnywhere = false
    /// Rust's `#[derive(Debug)]`.
    var attributeBrackets = false
    /// `$(…)` and `${…}`: the whole expression is one variable (Makefile), or just `${…}` (shell: the `$(` command is plain code inside).
    var variableParens = false
    var variableBraces = false
    var includeAngles = false

    func isStringPrefix(_ word: String) -> Bool {
        word.lowercased().allSatisfy { "rbfu".contains($0) }
    }

    func startsLineComment(at i: Int, in t: Tokenizer, end: Int, atLineStart: Bool) -> Bool {
        for prefix in lineComments where t.hasPrefix(prefix, at: i, end: end) {
            if commentOnlyAtLineStart, !atLineStart { continue }
            if commentNeedsBlankBefore, i > 0, !Tokenizer.isBlank(t.u[i - 1]), !Tokenizer.isNewline(t.u[i - 1]), !";&|(".utf16.contains(t.u[i - 1]) { continue }
            return true
        }
        return false
    }

    func opensString(_ rule: StringRule, at i: Int, in t: Tokenizer, end: Int) -> Bool {
        guard rustChars, rule.open == [0x27] else { return true }
        // 'x' or '\n' or '\u{1F600}' is a char; 'a (no closing quote right behind) is a lifetime
        if i + 2 < end, t.u[i + 1] != 0x5C, t.u[i + 2] == 0x27 { return true }
        if i + 3 < end, t.u[i + 1] == 0x5C {
            var j = i + 2
            while j < end, j < i + 12, t.u[j] != 0x27, !Tokenizer.isNewline(t.u[j]) { j += 1 }
            return j < end && t.u[j] == 0x27
        }
        return false
    }

    /// A name that starts with a prefix character, as one span.
    func prefixed(at i: Int, in t: Tokenizer, end: Int, atLineStart: Bool) -> (kind: SyntaxKind, end: Int)? {
        let c = t.u[i]
        if directive, c == 0x23 {
            // Rust attributes: #[derive(Debug)] and #![allow(…)]
            if attributeBrackets, i + 1 < end, t.u[i + 1] == 0x5B || (t.u[i + 1] == 0x21 && i + 2 < end && t.u[i + 2] == 0x5B) {
                var depth = 0
                var j = i + 1
                let limit = min(end, i + 300)
                while j < limit, !Tokenizer.isNewline(t.u[j]) {
                    if t.u[j] == 0x5B { depth += 1 } else if t.u[j] == 0x5D { depth -= 1; if depth == 0 { return (.attribute, j + 1) } }
                    j += 1
                }
                return (.attribute, j)
            }
            if (atLineStart || directiveAnywhere), i + 1 < end, Tokenizer.isLetter(t.u[i + 1]) {
                var j = i + 1
                while j < end, Tokenizer.isWordPart(t.u[j]) { j += 1 }
                return (.meta, j)
            }
        }
        if variableBraces || variableParens, c == 0x24, i + 1 < end {
            let next = t.u[i + 1]
            if next == 0x7B, variableBraces || variableParens {
                var j = i + 2
                while j < end, t.u[j] != 0x7D, !Tokenizer.isNewline(t.u[j]) { j += 1 }
                return (.variable, min(end, j + 1))
            }
            if next == 0x28, variableParens {
                var j = i + 2
                var depth = 1
                while j < end, !Tokenizer.isNewline(t.u[j]) {
                    if t.u[j] == 0x28 { depth += 1 } else if t.u[j] == 0x29 { depth -= 1; if depth == 0 { break } }
                    j += 1
                }
                return (.variable, min(end, j + 1))
            }
            if next == 0x28 { return (.variable, i + 2) }  // shell `$(`: the command inside is scanned as code
            if Tokenizer.isWordStart(next) {
                var j = i + 1
                while j < end, Tokenizer.isWordPart(t.u[j]) { j += 1 }
                return (.variable, j)
            }
            if Tokenizer.isDigit(next) || "?$!@#*-".utf16.contains(next) { return (.variable, i + 2) }
        }
        guard let kind = prefixes[c], i + 1 < end else { return nil }
        if c == 0x3A, i > 0, t.u[i - 1] == 0x3A || Tokenizer.isWordPart(t.u[i - 1]) { return nil }  // Ruby's :symbol is not Foo::Bar or a ? b :c
        guard Tokenizer.isWordStart(t.u[i + 1]) || (c == 0x40 && t.u[i + 1] == 0x40) else { return nil }
        var j = i + 1
        if t.u[j] == 0x40 { j += 1 }
        while j < end, Tokenizer.isWordPart(t.u[j]) || (kind == .attribute && t.u[j] == 0x2E && j + 1 < end && Tokenizer.isWordStart(t.u[j + 1])) { j += 1 }
        return (kind, j)
    }
}
