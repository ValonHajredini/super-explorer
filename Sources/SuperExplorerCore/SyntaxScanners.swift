import Foundation

// The scanners of the languages that are not "keywords, strings and comments": markup (HTML / XML), CSS, Markdown source and diffs.
// Same rules as the generic scanner: one pass, every loop advances, nothing is retried.

extension SyntaxLanguage {
    /// The language a fenced code block names (```swift, ```js, ```sh …); `nil` for one the preview does not colour.
    public init?(fenceInfo: String) {
        let first = fenceInfo.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "{" || $0 == "," }).first.map(String.init) ?? ""
        switch first.lowercased() {
        case "swift": self = .swift
        case "js", "javascript", "jsx", "mjs", "node": self = .javascript
        case "ts", "typescript", "tsx": self = .typescript
        case "py", "python", "python3": self = .python
        case "json", "jsonc", "json5": self = .json
        case "yaml", "yml": self = .yaml
        case "sh", "bash", "zsh", "shell", "console", "fish": self = .shell
        case "html", "htm", "vue", "svelte": self = .html
        case "xml", "plist", "svg": self = .xml
        case "css", "scss", "sass", "less": self = .css
        case "md", "markdown": self = .markdown
        case "c", "h": self = .c
        case "cpp", "c++", "cc", "hpp", "cxx": self = .cpp
        case "objc", "objective-c", "objectivec", "m", "mm": self = .objc
        case "java", "scala", "groovy": self = .java
        case "kotlin", "kt": self = .kotlin
        case "cs", "csharp", "c#": self = .csharp
        case "go", "golang": self = .go
        case "rust", "rs": self = .rust
        case "ruby", "rb": self = .ruby
        case "php": self = .php
        case "lua": self = .lua
        case "sql": self = .sql
        case "toml", "ini", "conf", "properties": self = .ini
        case "diff", "patch": self = .diff
        case "dockerfile", "docker": self = .dockerfile
        case "makefile", "make": self = .makefile
        default: return nil
        }
    }
}

extension Tokenizer {
    // MARK: HTML and XML

    mutating func markup(_ range: Range<Int>, _ language: SyntaxLanguage) {
        var i = range.lowerBound
        let end = range.upperBound
        let comment = Tokenizer.ascii("<!--"), commentClose = Tokenizer.ascii("-->")
        let cdata = Tokenizer.ascii("<![CDATA["), cdataClose = Tokenizer.ascii("]]>")
        while i < end {
            let c = u[i]
            if c == 0x26 {  // &amp; &#169;
                var j = i + 1
                while j < end, j < i + 10, Tokenizer.isWordPart(u[j]) || u[j] == 0x23 { j += 1 }
                if j < end, u[j] == 0x3B, j > i + 1 {
                    add(.literal, i, j + 1)
                    i = j + 1
                } else {
                    i += 1
                }
                continue
            }
            guard c == 0x3C else { i += 1; continue }
            if hasPrefix(comment, at: i, end: end) {
                let e = find(commentClose, from: i + comment.count, end: end).map { $0 + commentClose.count } ?? end
                add(.comment, i, e)
                i = e
                continue
            }
            if hasPrefix(cdata, at: i, end: end) {
                let e = find(cdataClose, from: i + cdata.count, end: end).map { $0 + cdataClose.count } ?? end
                add(.string, i, e)
                i = e
                continue
            }
            guard i + 1 < end else { break }
            let next = u[i + 1]
            if next == 0x3F || next == 0x21 {  // <?xml … ?>   <!DOCTYPE html>
                var j = i + 2
                while j < end, u[j] != 0x3E { j += 1 }
                let e = min(end, j + 1)
                add(.meta, i, e)
                i = e
                continue
            }
            guard Tokenizer.isLetter(next) || (next == 0x2F && i + 2 < end && Tokenizer.isLetter(u[i + 2])) else { i += 1; continue }
            // a tag: `<name` or `</name`, its attributes, then `>` or `/>`
            let closing = next == 0x2F
            var nameStart = i + (closing ? 2 : 1)
            var nameEnd = nameStart
            while nameEnd < end, Tokenizer.isWordPart(u[nameEnd]) || u[nameEnd] == 0x2D || u[nameEnd] == 0x3A || u[nameEnd] == 0x2E { nameEnd += 1 }
            add(.tag, i, nameEnd)
            let name = word(nameStart, nameEnd).lowercased()
            nameStart = nameEnd
            var j = nameEnd
            var selfClosing = false
            while j < end {
                let d = u[j]
                if d == 0x3E { add(.tag, j, j + 1); j += 1; break }
                if d == 0x2F, j + 1 < end, u[j + 1] == 0x3E { selfClosing = true; add(.tag, j, j + 2); j += 2; break }
                if d == 0x22 || d == 0x27 {
                    var q = j + 1
                    while q < end, u[q] != d { q += 1 }
                    let e = min(end, q + 1)
                    add(.string, j, e)
                    j = e
                    continue
                }
                if Tokenizer.isWordStart(d) || d == 0x40 || d == 0x3A {
                    var q = j + 1
                    while q < end, Tokenizer.isWordPart(u[q]) || u[q] == 0x2D || u[q] == 0x3A || u[q] == 0x2E { q += 1 }
                    add(.attribute, j, q)
                    j = q
                    continue
                }
                j += 1
            }
            i = j
            // a script or a style element: its body is JavaScript or CSS, up to the closing tag
            if language == .html, !closing, !selfClosing, name == "script" || name == "style" {
                let close = Tokenizer.ascii("</" + name)
                let bodyEnd = findCaseInsensitive(close, from: i, end: end) ?? end
                if name == "script" { generic(i..<bodyEnd, LanguageSpec.spec(for: .javascript) ?? LanguageSpec()) } else { css(i..<bodyEnd) }
                i = bodyEnd
            }
        }
    }

    func find(_ needle: [UInt16], from: Int, end: Int) -> Int? {
        guard !needle.isEmpty, from < end else { return nil }
        var i = from
        while i + needle.count <= end {
            if u[i] == needle[0], hasPrefix(needle, at: i, end: end) { return i }
            i += 1
        }
        return nil
    }

    func findCaseInsensitive(_ needle: [UInt16], from: Int, end: Int) -> Int? {
        guard !needle.isEmpty, from < end else { return nil }
        func lower(_ c: UInt16) -> UInt16 { Tokenizer.isUpper(c) ? c + 32 : c }
        var i = from
        while i + needle.count <= end {
            var matches = true
            for k in 0..<needle.count where lower(u[i + k]) != lower(needle[k]) { matches = false; break }
            if matches { return i }
            i += 1
        }
        return nil
    }

    // MARK: CSS (and Sass / Less)

    mutating func css(_ range: Range<Int>) {
        var i = range.lowerBound
        let end = range.upperBound
        var depth = 0
        var parens = 0
        var inValue = false
        let open = Tokenizer.ascii("/*"), close = Tokenizer.ascii("*/")
        let important = Tokenizer.ascii("important")
        while i < end {
            let c = u[i]
            if Tokenizer.isNewline(c) || Tokenizer.isBlank(c) { i += 1; continue }
            if hasPrefix(open, at: i, end: end) {
                let e = find(close, from: i + 2, end: end).map { $0 + 2 } ?? end
                add(.comment, i, e)
                i = e
                continue
            }
            if c == 0x2F, i + 1 < end, u[i + 1] == 0x2F, !inValue {  // Sass / Less line comment
                let e = lineEnd(from: i, end: end)
                add(.comment, i, e)
                i = e
                continue
            }
            if c == 0x22 || c == 0x27 {
                var q = i + 1
                while q < end, u[q] != c, !Tokenizer.isNewline(u[q]) {
                    if u[q] == 0x5C { q += 1 }
                    q += 1
                }
                let e = min(end, q + 1)
                add(.string, i, e)
                i = e
                continue
            }
            switch c {
            case 0x7B: depth += 1; inValue = false; i += 1; continue
            case 0x7D: depth = max(0, depth - 1); inValue = false; i += 1; continue
            case 0x3B: inValue = false; i += 1; continue
            case 0x28: parens += 1; i += 1; continue
            case 0x29: parens = max(0, parens - 1); i += 1; continue
            default: break
            }
            if c == 0x40 {  // @media, @import, @include
                var j = i + 1
                while j < end, Tokenizer.isWordPart(u[j]) || u[j] == 0x2D { j += 1 }
                add(.keyword, i, j)
                i = j
                continue
            }
            if c == 0x24 {  // Sass $variable
                var j = i + 1
                while j < end, Tokenizer.isWordPart(u[j]) || u[j] == 0x2D { j += 1 }
                add(.variable, i, j)
                i = j
                continue
            }
            if inValue {
                if Tokenizer.isDigit(c) || (c == 0x2E && i + 1 < end && Tokenizer.isDigit(u[i + 1])) {
                    let e = skipNumber(from: i, end: end)
                    add(.number, i, e)
                    i = e
                } else if c == 0x23 {  // #1a2b3c
                    var j = i + 1
                    while j < end, Tokenizer.isHex(u[j]) { j += 1 }
                    add(.number, i, j)
                    i = max(j, i + 1)
                } else if c == 0x21 {  // !important
                    var j = i + 1
                    while j < end, Tokenizer.isBlank(u[j]) { j += 1 }
                    if hasPrefix(important, at: j, end: end) { add(.keyword, i, j + important.count); i = j + important.count } else { i += 1 }
                } else if Tokenizer.isWordStart(c) || c == 0x2D {
                    var j = i + 1
                    while j < end, Tokenizer.isWordPart(u[j]) || u[j] == 0x2D { j += 1 }
                    if j < end, u[j] == 0x28 { add(.function, i, j) } else if c == 0x2D, i + 1 < end, u[i + 1] == 0x2D { add(.variable, i, j) }
                    i = j
                } else {
                    i += 1
                }
                continue
            }
            // selectors and property names
            if c == 0x2E || c == 0x23 || c == 0x3A || c == 0x26 || Tokenizer.isWordStart(c) || c == 0x2D {
                let prefix = c
                var j = i + 1
                if c == 0x3A, j < end, u[j] == 0x3A { j += 1 }
                if c == 0x26 { i += 1; continue }
                while j < end, Tokenizer.isWordPart(u[j]) || u[j] == 0x2D { j += 1 }
                if j == i + 1, prefix == 0x2E || prefix == 0x23 || prefix == 0x3A { i += 1; continue }
                // `name:` followed by a value that ends in `;` or `}` is a declaration; `a:hover {` is a selector
                var k = j
                while k < end, Tokenizer.isBlank(u[k]) { k += 1 }
                if (depth > 0 || parens > 0), prefix != 0x2E, prefix != 0x23, prefix != 0x3A, k < end, u[k] == 0x3A, parens > 0 || declarationFollows(from: k + 1, end: end) {
                    add(u[i] == 0x2D && i + 1 < end && u[i + 1] == 0x2D ? .variable : .property, i, j)
                    i = k + 1
                    if parens == 0 { inValue = true }
                    continue
                }
                switch prefix {
                case 0x2E: add(.type, i, j)
                case 0x23: add(.attribute, i, j)
                case 0x3A: add(.literal, i, j)
                default: add(.tag, i, j)
                }
                i = j
                continue
            }
            i += 1
        }
    }

    /// After `name:`: is a value coming (ends in `;` or `}`) rather than a selector's block (`{`)? Looks at most 300 units ahead.
    func declarationFollows(from: Int, end: Int) -> Bool {
        var j = from
        let limit = min(end, from + 300)
        while j < limit {
            switch u[j] {
            case 0x7B: return false
            case 0x3B, 0x7D: return true
            default: j += 1
            }
        }
        return true
    }

    // MARK: Markdown source

    mutating func markdown(_ range: Range<Int>) {
        var i = range.lowerBound
        let end = range.upperBound
        var fence: (marker: UInt16, count: Int, language: SyntaxLanguage?, body: Int)?
        while i < end {
            let le = lineEnd(from: i, end: end)
            var next = le
            if next < end, u[next] == Tokenizer.cr { next += 1 }
            if next < end, u[next] == Tokenizer.lf { next += 1 }
            var j = i
            while j < le, Tokenizer.isBlank(u[j]) { j += 1 }
            let indent = j - i

            if let open = fence {
                var k = j
                while k < le, u[k] == open.marker { k += 1 }
                var rest = k
                while rest < le, Tokenizer.isBlank(u[rest]) { rest += 1 }
                if indent < 4, k - j >= open.count, rest == le {
                    highlightFence(open.language, open.body, i)
                    add(.meta, j, le)
                    fence = nil
                }
                i = next
                continue
            }
            if indent < 4, j < le, u[j] == 0x60 || u[j] == 0x7E {
                var k = j
                while k < le, u[k] == u[j] { k += 1 }
                if k - j >= 3 {
                    let info = word(k, le)
                    fence = (u[j], k - j, SyntaxLanguage(fenceInfo: info), next)
                    add(.meta, j, le)
                    i = next
                    continue
                }
            }
            if indent < 4, j < le {
                let c = u[j]
                if c == 0x23 {  // # Heading
                    var k = j
                    while k < le, u[k] == 0x23 { k += 1 }
                    if k - j <= 6, k == le || Tokenizer.isBlank(u[k]) {
                        add(.heading, j, le)
                        i = next
                        continue
                    }
                }
                if c == 0x2D || c == 0x2A || c == 0x5F || c == 0x3D {  // --- *** ___ (a rule) or a bullet
                    var k = j
                    var count = 0
                    while k < le, u[k] == c || Tokenizer.isBlank(u[k]) { if u[k] == c { count += 1 }; k += 1 }
                    if k == le, count >= 3, c != 0x3D { add(.meta, j, le); i = next; continue }
                    if c == 0x3D, k == le, count >= 1 { add(.meta, j, le); i = next; continue }  // a setext underline
                }
                var body = j
                if c == 0x3E {  // > quote
                    add(.comment, j, j + 1)
                    body = j + 1
                } else if (c == 0x2D || c == 0x2A || c == 0x2B), j + 1 < le, Tokenizer.isBlank(u[j + 1]) {  // - item
                    add(.keyword, j, j + 1)
                    body = j + 1
                } else if Tokenizer.isDigit(c) {  // 1. item
                    var k = j
                    while k < le, Tokenizer.isDigit(u[k]) { k += 1 }
                    if k < le, k - j <= 9, u[k] == 0x2E || u[k] == 0x29, k + 1 < le, Tokenizer.isBlank(u[k + 1]) {
                        add(.keyword, j, k + 1)
                        body = k + 1
                    }
                }
                inline(body, le)
            }
            i = next
        }
        if let open = fence { highlightFence(open.language, open.body, end) }
    }

    /// The body of a fenced block: coloured as its language when the fence names one we know, else as a string.
    mutating func highlightFence(_ language: SyntaxLanguage?, _ from: Int, _ to: Int) {
        guard to > from else { return }
        if let language, language != .markdown { run(language, from..<to) } else { add(.string, from, to) }
    }

    /// The longest run of backticks that can open inline code. (A longer run opens nothing: with no bound, a line made of runs of
    /// ever different lengths would be searched once per length.)
    static let maxCodeTicks = 16

    /// `code`, [links](url), **strong**, *emphasis* and <tags> inside one line.
    ///
    /// Linear in the line's length: every search for a closer either consumes what it searched (the closer was found) or is
    /// remembered, so the rest of the line is never searched twice for the same thing. A closer is defined by where it is alone
    /// (a `]`, a `)`, a run of exactly n backticks or stars), never by where the search started, which is what makes the memory valid.
    mutating func inline(_ from: Int, _ to: Int) {
        var i = from
        // the first `]` at or after the last place it was looked for from, and the same for `)` (`to` = there is none)
        var closeBracket = from - 1
        var closeParen = from - 1
        // run lengths (bit n) of backticks, stars and underscores that have no closer in the rest of the line
        var deadTicks: UInt32 = 0
        var deadStars: UInt8 = 0
        var deadUnderscores: UInt8 = 0
        while i < to {
            let c = u[i]
            switch c {
            case 0x60:  // `code` — closed by a run of backticks as long as the opening one
                var n = 0
                while i + n < to, u[i + n] == 0x60 { n += 1 }
                guard n <= Tokenizer.maxCodeTicks, deadTicks & (1 << UInt32(n)) == 0 else { i += n; continue }
                var j = i + n
                var closed: Int?
                while j < to {
                    if u[j] == 0x60 {
                        var m = 0
                        while j + m < to, u[j + m] == 0x60 { m += 1 }
                        if m == n { closed = j + m; break }
                        j += m
                    } else {
                        j += 1
                    }
                }
                if let closed {
                    add(.string, i, closed)
                    i = closed
                } else {
                    deadTicks |= 1 << UInt32(n)
                    i += n
                }
            case 0x5B:  // [text](url)
                if closeBracket <= i {
                    var j = i + 1
                    while j < to, u[j] != 0x5D { j += 1 }
                    closeBracket = j
                }
                let j = closeBracket
                if j + 1 < to, u[j + 1] == 0x28 {
                    if closeParen < j + 2 {
                        var k = j + 2
                        while k < to, u[k] != 0x29 { k += 1 }
                        closeParen = k
                    }
                    let k = closeParen
                    if k < to {
                        add(.link, i, k + 1)
                        i = k + 1
                        continue
                    }
                }
                i += 1
            case 0x2A, 0x5F:  // **strong**, *emphasis*, __strong__, _emphasis_
                var n = 0
                while i + n < to, u[i + n] == c { n += 1 }
                let intraWord = c == 0x5F && i > from && Tokenizer.isWordPart(u[i - 1])
                let dead = c == 0x2A ? deadStars : deadUnderscores
                if n <= 3, dead & (1 << UInt8(n)) == 0, !intraWord, i + n < to, !Tokenizer.isBlank(u[i + n]) {
                    var j = i + n
                    var closed: Int?
                    while j < to {
                        if u[j] == c {
                            var m = 0
                            while j + m < to, u[j + m] == c { m += 1 }
                            if m == n, !Tokenizer.isBlank(u[j - 1]) { closed = j + m; break }
                            j += m
                        } else {
                            j += 1
                        }
                    }
                    if let closed { add(.emphasis, i, closed); i = closed; continue }
                    if c == 0x2A { deadStars |= 1 << UInt8(n) } else { deadUnderscores |= 1 << UInt8(n) }
                }
                i += max(n, 1)
            case 0x3C:  // <a href…> / <https://…>
                var j = i + 1
                while j < to, u[j] != 0x3E, u[j] != 0x3C { j += 1 }
                if j < to, u[j] == 0x3E, j > i + 1, Tokenizer.isLetter(u[i + 1]) || u[i + 1] == 0x2F || u[i + 1] == 0x21 {
                    add(.tag, i, j + 1)
                    i = j + 1
                } else {
                    i += 1
                }
            default:
                i += 1
            }
        }
    }

    // MARK: diffs

    mutating func diff(_ range: Range<Int>) {
        var i = range.lowerBound
        let end = range.upperBound
        while i < end {
            let le = lineEnd(from: i, end: end)
            if le > i {
                let c = u[i]
                let line = word(i, min(le, i + 12))
                if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff ") || line.hasPrefix("index ") || line.hasPrefix("new file") || line.hasPrefix("deleted file") || line.hasPrefix("similarity") || line.hasPrefix("rename ") {
                    add(.meta, i, le)
                } else if c == 0x40, le > i + 1, u[i + 1] == 0x40 {
                    add(.keyword, i, le)
                } else if c == 0x2B {
                    add(.inserted, i, le)
                } else if c == 0x2D {
                    add(.deleted, i, le)
                }
            }
            var next = le
            if next < end, u[next] == Tokenizer.cr { next += 1 }
            if next < end, u[next] == Tokenizer.lf { next += 1 }
            i = max(next, i + 1)
        }
    }
}
