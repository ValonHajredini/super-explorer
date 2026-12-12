import Foundation
import Testing

@testable import SuperExplorerCore

// P2 — the text preview's pure rules: which files it claims, how it reads them, the syntax tokenizer, the Markdown model.

// MARK: which files

@Suite("Text preview — which files it claims")
struct TextKindsTests {
    private func kind(_ name: String, type: String? = nil) -> TextKind? {
        TextKinds.classify(name: name, ext: Kinds.ext(of: name), contentType: type)
    }

    @Test func sourceFilesAreCodeWithTheirLanguage() {
        #expect(kind("main.swift")?.language == .swift)
        #expect(kind("App.tsx")?.language == .typescript)
        #expect(kind("index.mjs")?.language == .javascript)
        #expect(kind("setup.py")?.language == .python)
        #expect(kind("data.json")?.language == .json)
        #expect(kind("ci.yml")?.language == .yaml)
        #expect(kind("backup.sh")?.language == .shell)
        #expect(kind("style.css")?.language == .css)
        #expect(kind("main.go")?.language == .go)
        #expect(kind("lib.rs")?.language == .rust)
        #expect(kind("app.rb")?.language == .ruby)
        #expect(kind("util.h")?.language == .c)
        #expect(kind("Dockerfile")?.language == .dockerfile)
        #expect(kind("Makefile")?.language == .makefile)
        #expect(kind(".zshrc")?.language == .shell)
        #expect(kind(".env.local")?.label == "Environment file")
        #expect(kind("Main.SWIFT")?.type == .code, "extensions match without case")
    }

    @Test func markdownTextAndTheRest() {
        #expect(kind("notes.md")?.type == .markdown)
        #expect(kind("README.markdown")?.type == .markdown)
        #expect(kind("notes.txt")?.type == .text)
        #expect(kind("server.log")?.label == "Log file")
        #expect(kind("LICENSE")?.guessed == true, "no extension: it might be binary, the renderer sniffs")
        #expect(kind("photo.png") == nil)
        #expect(kind("movie.mov") == nil)
        #expect(kind("data.bin") == nil)
        #expect(TextKinds.classify(name: "Folder.d", ext: "d", isDirectory: true) == nil)
    }

    @Test func tablesAndPicturesAreSomeoneElses() {
        #expect(kind("data.csv") == nil, "P5 shows a spreadsheet as a table")
        #expect(kind("data.tsv") == nil)
        #expect(kind("logo.svg") == nil, "an image")
        #expect(kind("page.html")?.language == .html)
        #expect(TextKinds.score(name: "page.html", ext: "html") < TextKinds.score(name: "a.swift", ext: "swift"), "a real HTML renderer must beat the source view")
    }

    @Test func theSystemsTypeCoversTheRest() {
        #expect(kind("thing.weird", type: "public.plain-text")?.type == .text)
        #expect(kind("thing.weird", type: "public.swift-source")?.type == .code)
        #expect(kind("thing.weird", type: "public.data") == nil)
        #expect(kind("thing.weird") == nil)
    }

    @Test func scoresSitBetweenTheInfoCardAndTheImage() {
        #expect(TextKinds.score(name: "a.swift", ext: "swift") == 15)
        #expect(TextKinds.score(name: "a.md", ext: "md") == 15)
        #expect(TextKinds.score(name: "a.txt", ext: "txt") == 5)
        #expect(TextKinds.score(name: "a.png", ext: "png") == 0)
        #expect(TextKinds.Score.code < 20, "the image renderer scores 20")
    }

    @Test func aFencedBlockNamesItsLanguage() {
        #expect(SyntaxLanguage(fenceInfo: "swift") == .swift)
        #expect(SyntaxLanguage(fenceInfo: "ts {1,3}") == .typescript)
        #expect(SyntaxLanguage(fenceInfo: "bash") == .shell)
        #expect(SyntaxLanguage(fenceInfo: "no-such-language") == nil)
        #expect(SyntaxLanguage(fenceInfo: "") == nil)
    }
}

// MARK: reading

@Suite("Text preview — encoding, binary files, caps")
struct TextDecodingTests {
    private func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }

    @Test func utf8IsTheDefaultAndABomIsDropped() {
        let plain = TextDecoding.decode(bytes("héllo ☕"))
        #expect(plain.text == "héllo ☕")
        #expect(plain.encoding == .utf8)
        let bom = TextDecoding.decode([0xEF, 0xBB, 0xBF] + bytes("héllo"))
        #expect(bom.text == "héllo")
        #expect(bom.encoding == .utf8)
    }

    @Test func utf16NeedsItsByteOrderMark() {
        let le: [UInt8] = [0xFF, 0xFE] + "Grüße ☕\n".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
        let be: [UInt8] = [0xFE, 0xFF] + "Grüße ☕\n".utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
        #expect(TextDecoding.decode(le).text == "Grüße ☕\n")
        #expect(TextDecoding.decode(le).encoding == .utf16LE)
        #expect(TextDecoding.decode(be).text == "Grüße ☕\n")
        #expect(TextDecoding.decode(be).encoding == .utf16BE)
        #expect(!TextDecoding.looksBinary(le), "UTF-16 is full of NUL bytes and is text")
        // a read that stopped in the middle of a code unit
        #expect(TextDecoding.decode(Array(le.dropLast()), cutShort: true).text == "Grüße ☕")
    }

    @Test func latin1IsTheFallbackForBytesThatAreNotUtf8() {
        let decoded = TextDecoding.decode([0x63, 0x61, 0x66, 0xE9, 0x20, 0x93, 0x71, 0x94])  // "café “q”" in Windows Latin-1
        #expect(decoded.text == "café “q”")
        #expect(decoded.encoding == .latin1)
    }

    @Test func aCutThroughACharacterDoesNotMakeTheFileLookLikeLatin1() {
        let whole = bytes("a☕b")  // ☕ is three bytes
        let cut = Array(whole.prefix(3))  // "a" + the first two bytes of ☕
        let decoded = TextDecoding.decode(cut, cutShort: true)
        #expect(decoded.text == "a")
        #expect(decoded.encoding == .utf8)
        #expect(TextDecoding.decode(Array(whole.prefix(4)), cutShort: true).text == "a☕")
    }

    @Test func aNulByteMeansBinary() {
        #expect(TextDecoding.looksBinary([0x68, 0x69, 0x00, 0x6B]))
        #expect(TextDecoding.looksBinary([0x7F, 0x45, 0x4C, 0x46, 0x02, 0x01, 0x01, 0x00]))  // ELF
        #expect(!TextDecoding.looksBinary(bytes("plain text\twith\ttabs\r\n")))
        #expect(!TextDecoding.looksBinary(bytes("\u{1B}[31mred\u{1B}[0m")), "terminal colours in a log are text")
        #expect(TextDecoding.looksBinary(Array(repeating: 0x01, count: 200)), "mostly control bytes")
        #expect(!TextDecoding.looksBinary([]))
    }

    @Test func anEmptyFileHasItsOwnState() {
        #expect(TextDecoding.build(bytes: [], fileSize: 0).content == .empty)
        #expect(TextDecoding.build(bytes: bytes("x"), fileSize: 1).content == .text)
    }

    @Test func aBinaryFileIsNotDecoded() {
        let model = TextDecoding.build(bytes: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00], fileSize: 10)
        #expect(model.content == .binary)
        #expect(model.text.isEmpty)
    }

    @Test func linesAreCountedWhateverTheLineEnding() {
        #expect(TextDecoding.splitLines("a\nb\r\nc\rd") == ["a", "b", "c", "d"])
        #expect(TextDecoding.splitLines("a\n") == ["a"], "a trailing newline is not another line")
        #expect(TextDecoding.splitLines("a\n\n") == ["a", ""])
        #expect(TextDecoding.splitLines("").isEmpty)
        let model = TextDecoding.build(bytes: bytes("one\ntwo\nthree\n"), fileSize: 14)
        #expect(model.lineCount == 3)
        #expect(model.text == "one\ntwo\nthree")
        #expect(!model.isTruncated)
        #expect(TextDecoding.truncationNote(model) == nil)
        #expect(TextDecoding.linesLabel(model) == "3")
    }

    @Test func aFileBiggerThanWhatWasReadSaysSoAndDropsTheHalfLine() {
        let read = bytes("alpha\nbeta\ngam")
        let model = TextDecoding.build(bytes: read, fileSize: 5_000_000)
        #expect(model.byteLimited)
        #expect(model.text == "alpha\nbeta", "the last line was cut in half by the read")
        #expect(TextDecoding.truncationNote(model) == "Showing the first 1 MB")
        #expect(TextDecoding.linesLabel(model).hasSuffix("+"))
    }

    @Test func tooManyLinesAreCappedWithTheirOwnNote() {
        let text = (0..<(TextDecoding.maxLines + 50)).map { "l\($0)" }.joined(separator: "\n")
        let model = TextDecoding.build(bytes: bytes(text), fileSize: Int64(text.utf8.count))
        #expect(model.lineLimited)
        #expect(model.shownLines == TextDecoding.maxLines)
        #expect(!model.byteLimited)
        #expect(TextDecoding.truncationNote(model)?.hasPrefix("Showing the first") == true)
        #expect(TextDecoding.linesLabel(model) == model.lineCount.formatted(), "read whole, so the count is exact: no plus")
    }

    @Test func aVeryLongLineIsCut() {
        let long = String(repeating: "x", count: TextDecoding.maxLineLength + 500)
        let model = TextDecoding.build(bytes: bytes("short\n\(long)\nafter"), fileSize: Int64(long.utf8.count + 12))
        #expect(model.linesCut == 1)
        #expect(model.shownLines == 3)
        let lines = TextDecoding.splitLines(model.text)
        #expect(lines[1].count == TextDecoding.maxLineLength + 1)
        #expect(lines[1].hasSuffix("…"))
        #expect(lines[0] == "short" && lines[2] == "after")
    }
}

// MARK: the tokenizer

@Suite("Text preview — syntax tokenizer")
struct SyntaxHighlighterTests {
    /// (text, kind) of every coloured span.
    private func tokens(_ code: String, _ language: SyntaxLanguage) -> [(String, SyntaxKind)] {
        let units = Array(code.utf16)
        return SyntaxHighlighter.spans(in: code, language: language).map {
            (String(decoding: units[$0.location..<$0.end], as: UTF16.self), $0.kind)
        }
    }

    private func has(_ tokens: [(String, SyntaxKind)], _ text: String, _ kind: SyntaxKind) -> Bool {
        tokens.contains { $0.0 == text && $0.1 == kind }
    }

    @Test func swift() {
        let t = tokens(
            """
            import Foundation
            /// A job.
            @MainActor struct Job: Codable {
                let name: String = "plan \\(1)"
                var keep = 7
                func run() -> Bool { return true }
            }
            #if DEBUG
            #endif
            """, .swift)
        #expect(has(t, "import", .keyword) && has(t, "struct", .keyword) && has(t, "let", .keyword) && has(t, "func", .keyword))
        #expect(has(t, "/// A job.", .comment))
        #expect(has(t, "@MainActor", .attribute))
        #expect(has(t, "Job", .type) && has(t, "Foundation", .type) && has(t, "Codable", .type))
        #expect(has(t, "String", .type) && has(t, "Bool", .type))
        #expect(has(t, "\"plan \\(1)\"", .string))
        #expect(has(t, "7", .number))
        #expect(has(t, "true", .literal))
        #expect(has(t, "run", .function))
        #expect(has(t, "#if", .meta))
    }

    @Test func swiftNestedBlockCommentsAndMultilineStrings() {
        let t = tokens("/* outer /* inner */ still comment */ let a = 1\nlet s = \"\"\"\nline one\nline two\n\"\"\"\nlet b = 2", .swift)
        #expect(has(t, "/* outer /* inner */ still comment */", .comment))
        #expect(has(t, "\"\"\"\nline one\nline two\n\"\"\"", .string))
        #expect(t.filter { $0.1 == .keyword }.count == 3, "three lets and nothing inside the comment or the string")
    }

    @Test func javascriptAndTypescript() {
        let t = tokens("const x = async (a) => { return `t ${a}` } // done\nclass Box extends Base { static n = 0x1F; y = null }", .javascript)
        #expect(has(t, "const", .keyword) && has(t, "async", .keyword) && has(t, "class", .keyword) && has(t, "extends", .keyword))
        #expect(has(t, "`t ${a}`", .string))
        #expect(has(t, "// done", .comment))
        #expect(has(t, "0x1F", .number))
        #expect(has(t, "null", .literal))
        #expect(has(t, "Box", .type))
        let ts = tokens("interface Job { name: string; keep?: number }", .typescript)
        #expect(has(ts, "interface", .keyword) && has(ts, "string", .type) && has(ts, "number", .type) && has(ts, "Job", .type))
    }

    @Test func python() {
        let t = tokens("@app.route('/')\ndef plan(names: list[str]) -> None:\n    \"\"\"Doc.\"\"\"\n    # c\n    x = f\"{1}\" if True else 2.5e-3", .python)
        #expect(has(t, "@app.route", .attribute))
        #expect(has(t, "def", .keyword) && has(t, "if", .keyword) && has(t, "else", .keyword))
        #expect(has(t, "plan", .function))
        #expect(has(t, "\"\"\"Doc.\"\"\"", .string))
        #expect(has(t, "# c", .comment))
        #expect(has(t, "f\"{1}\"", .string))
        #expect(has(t, "True", .literal) && has(t, "None", .literal))
        #expect(has(t, "2.5e-3", .number))
    }

    @Test func jsonSeparatesKeysFromValues() {
        let t = tokens("{\"name\": \"hap\", \"n\": -12.5, \"ok\": true, \"list\": [null, \"x\"]}", .json)
        #expect(has(t, "\"name\"", .property) && has(t, "\"n\"", .property) && has(t, "\"list\"", .property))
        #expect(has(t, "\"hap\"", .string) && has(t, "\"x\"", .string))
        #expect(has(t, "12.5", .number))
        #expect(has(t, "true", .literal) && has(t, "null", .literal))
    }

    @Test func yaml() {
        let t = tokens("# c\nname: hap # trailing\nlist:\n  - one\n  - key-2: 'two'\nok: yes\nv: 1.2\nanchor: &a x", .yaml)
        #expect(has(t, "# c", .comment) && has(t, "# trailing", .comment))
        #expect(has(t, "name", .property) && has(t, "list", .property) && has(t, "key-2", .property) && has(t, "ok", .property))
        #expect(has(t, "'two'", .string))
        #expect(has(t, "yes", .literal))
        #expect(has(t, "1.2", .number))
        #expect(has(t, "&a", .variable))
    }

    @Test func shell() {
        let t = tokens("#!/bin/sh\nset -eu\nNAME=\"$USER\"\nif [ -f \"$1\" ]; then echo ${NAME} $(date) # hi\nfi\necho a#b $# $?", .shell)
        #expect(has(t, "#!/bin/sh", .comment))
        #expect(has(t, "if", .keyword) && has(t, "then", .keyword) && has(t, "fi", .keyword))
        #expect(has(t, "echo", .function))
        #expect(has(t, "${NAME}", .variable))
        #expect(has(t, "# hi", .comment))
        #expect(!t.contains { $0.0.contains("a#b") && $0.1 == .comment }, "a # inside a word is not a comment")
        #expect(has(t, "$#", .variable) && has(t, "$?", .variable))
    }

    @Test func htmlWithEmbeddedScriptAndStyle() {
        let t = tokens(
            "<!DOCTYPE html>\n<!-- c -->\n<a href=\"/x\" class='k'>Fish &amp; chips</a>\n<script>const a = 1</script>\n<style>p { color: #fff; margin: 0 }</style>", .html)
        #expect(has(t, "<!DOCTYPE html>", .meta))
        #expect(has(t, "<!-- c -->", .comment))
        #expect(has(t, "<a", .tag) && has(t, "</a>", .tag))
        #expect(has(t, "href", .attribute) && has(t, "class", .attribute))
        #expect(has(t, "\"/x\"", .string) && has(t, "'k'", .string))
        #expect(has(t, "&amp;", .literal))
        #expect(has(t, "const", .keyword), "the script body is JavaScript")
        #expect(has(t, "color", .property) && has(t, "#fff", .number), "the style body is CSS")
    }

    @Test func css() {
        let t = tokens("@media (min-width: 600px) { .box > a:hover { color: #1a2b3c; margin: 0 auto !important; width: calc(100% - 2px) } }\n/* c */", .css)
        #expect(has(t, "@media", .keyword))
        #expect(has(t, "min-width", .property))
        #expect(has(t, ".box", .type))
        #expect(has(t, "a", .tag))
        #expect(has(t, ":hover", .literal))
        #expect(has(t, "color", .property) && has(t, "margin", .property) && has(t, "width", .property))
        #expect(has(t, "#1a2b3c", .number))
        #expect(has(t, "calc", .function))
        #expect(has(t, "/* c */", .comment))
    }

    @Test func cAndRustAndGoAndRuby() {
        let c = tokens("#include <stdio.h>\nint main(void) { printf(\"hi\\n\"); return 0; } // x", .c)
        #expect(has(c, "#include", .meta) && has(c, "<stdio.h>", .string))
        #expect(has(c, "int", .type) && has(c, "return", .keyword) && has(c, "printf", .function) && has(c, "// x", .comment))

        let rust = tokens("#[derive(Debug)]\nfn plan<'a>(s: &'a str) -> Option<char> { let c = 'x'; println!(\"{}\", c); None }", .rust)
        #expect(has(rust, "#[derive(Debug)]", .attribute))
        #expect(has(rust, "fn", .keyword) && has(rust, "plan", .function))
        #expect(has(rust, "'x'", .string))
        #expect(!has(rust, "'a", .string), "a lifetime is not a char literal")
        #expect(has(rust, "println!", .function))

        let go = tokens("package main\nfunc (s *Server) Run() error { return nil }\nvar raw = `a\nb`", .go)
        #expect(has(go, "package", .keyword) && has(go, "func", .keyword) && has(go, "Run", .function) && has(go, "error", .type))
        #expect(has(go, "`a\nb`", .string))

        let ruby = tokens("class Job < Base\n  def run(x) = @count += :done\nend # c", .ruby)
        #expect(has(ruby, "class", .keyword) && has(ruby, "Job", .type) && has(ruby, "run", .function))
        #expect(has(ruby, "@count", .variable) && has(ruby, ":done", .literal))
        #expect(has(ruby, "# c", .comment))
    }

    @Test func markdownSource() {
        let t = tokens("# Title\n\n- [ ] item **bold** and `code`\n> quote\n\n```swift\nlet x = 1\n```\n[link](https://a.b) *em*", .markdown)
        #expect(has(t, "# Title", .heading))
        #expect(has(t, "-", .keyword))
        #expect(has(t, "**bold**", .emphasis) && has(t, "*em*", .emphasis))
        #expect(has(t, "`code`", .string))
        #expect(has(t, ">", .comment))
        #expect(has(t, "[link](https://a.b)", .link))
        #expect(has(t, "let", .keyword), "a fenced block is coloured as its language")
        #expect(has(t, "```swift", .meta))
    }

    @Test func diffs() {
        let t = tokens("diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1,2 +1,2 @@\n context\n-old\n+new", .diff)
        #expect(has(t, "-old", .deleted) && has(t, "+new", .inserted))
        #expect(has(t, "@@ -1,2 +1,2 @@", .keyword))
        #expect(has(t, "--- a/x", .meta) && has(t, "+++ b/x", .meta))
    }

    @Test func configFilesAndSql() {
        let ini = tokens("# c\n[server]\nport = 8080\nname = \"hap\"", .ini)
        #expect(has(ini, "[server]", .type) && has(ini, "port", .property) && has(ini, "8080", .number) && has(ini, "\"hap\"", .string))
        let sql = tokens("SELECT id, 'a' FROM t WHERE n > 3 -- c", .sql)
        #expect(has(sql, "SELECT", .keyword) && has(sql, "FROM", .keyword) && has(sql, "'a'", .string) && has(sql, "3", .number) && has(sql, "-- c", .comment))
        let make = tokens("CC = cc\nall: main.o\n\t$(CC) -o app $^ # link\n.PHONY: all", .makefile)
        #expect(has(make, "all", .function) && has(make, "$(CC)", .variable) && has(make, "# link", .comment))
    }

    @Test func plainAndEmptyHaveNoSpans() {
        #expect(SyntaxHighlighter.spans(in: "let x = 1", language: .plain).isEmpty)
        #expect(SyntaxHighlighter.spans(in: "", language: .swift).isEmpty)
    }

    @Test func spansAreOrderedDisjointAndInside() {
        // every language over a pile of awkward text: no span leaves the text, none overlaps the next, none is empty
        let hostile = "\"unterminated\n'x' /* open\n<a href=\" `tick \\\n#[ {{ ((( ))) \u{1F600} é ☕ 0x 1e+ .5 ..< @@ $ ${ $( [x](\n```\n"
        for language in SyntaxLanguage.allCases {
            let text = String(repeating: hostile, count: 7)
            let length = text.utf16.count
            var previousEnd = 0
            for span in SyntaxHighlighter.spans(in: text, language: language) {
                #expect(span.length > 0 && span.location >= previousEnd && span.end <= length, "\(language)")
                previousEnd = span.end
            }
        }
    }

    @Test func aHugeFileIsOnlyColouredUpToTheLimit() {
        let line = "let value = \"text\" // comment\n"
        let text = String(repeating: line, count: 20_000)  // ~600 KB
        let spans = SyntaxHighlighter.spans(in: text, language: .swift)
        #expect(!spans.isEmpty)
        #expect((spans.last?.end ?? 0) <= SyntaxHighlighter.limit)
        #expect(SyntaxHighlighter.scannedLength(of: text) == SyntaxHighlighter.limit)
        #expect(SyntaxHighlighter.scannedLength(of: "short") == 5)
    }

    /// Unclosed quotes, comment openers, tag openers, link and emphasis openers: text a scanner that searches ahead for a closer
    /// would search again and again. Each is scanned at 100,000 units (half the cap), which takes a linear scanner a few milliseconds;
    /// one that is slow is scanned again at 25,000: four times the text may take four times as long, a quadratic scanner takes sixteen.
    @Test func pathologicalInputIsLinear() async {
        // runs of backticks of ever different lengths: no run closes another
        var ticks = ""
        var run = 1
        while ticks.utf16.count < 100_000 {
            ticks += String(repeating: "`", count: run) + "a"
            run = run % 700 + 1
        }
        let patterns = [
            "\"", "'", "/*", "<a ", "<!--", "<script>", "[a](", "[a]", "[a](b", "`", "``a`", "*a ", "**a ", "_a ", "{a:", "(", "${", "$(", "#[", "\\",
            "a:b;", "<a href=\"", "'''", "r#\"", ticks,
        ]
        func seconds(_ pattern: String, _ length: Int, _ language: SyntaxLanguage) -> Double {
            let repeated = String(repeating: pattern, count: length / pattern.utf16.count + 1)
            let text = String(decoding: Array(repeated.utf16.prefix(length)), as: UTF16.self)
            let start = Date()
            _ = SyntaxHighlighter.spans(in: text, language: language)
            return Date().timeIntervalSince(start)
        }
        for language in SyntaxLanguage.allCases where language != .plain {
            for pattern in patterns {
                // a busy machine can stall one measurement: only a scan that is slow AND grows faster than its text three times over fails
                var superlinear = 0
                var worst = (small: 0.0, big: 0.0)
                for _ in 0..<3 {
                    let big = seconds(pattern, 100_000, language)
                    guard big > 0.2 else { break }  // (the quadratic inline scanner took 0.4 to 1.3 s here, a linear one takes 5 ms)
                    let small = seconds(pattern, 25_000, language)
                    guard big > small * 9 else { break }
                    superlinear += 1
                    worst = (small, big)
                }
                #expect(
                    superlinear < 3,
                    "\(language.rawValue) on \(pattern.prefix(12).debugDescription): \(worst.small) s for 25,000 units, \(worst.big) s for 100,000")
                await Task.yield()  // a CPU-bound test must not hold a thread of the pool the timing-sensitive suites share
            }
        }
    }

    @Test func markdownInlineSearchesAreRemembered() {
        // a search for a closer that fails is not repeated, and what comes after it is still found
        var t = tokens("*a **b** *c _d_ __e", .markdown)
        #expect(has(t, "**b**", .emphasis) && has(t, "_d_", .emphasis))
        #expect(!t.contains { $0.0.contains("*a") || $0.0.contains("*c") || $0.0.contains("__e") })
        t = tokens("[a] [b] [c](https://x.y) [d] [e](z", .markdown)
        #expect(t.filter { $0.1 == .link }.map(\.0) == ["[c](https://x.y)"])
        t = tokens("[a](b [c](d) [e](f) [g](", .markdown)
        #expect(t.filter { $0.1 == .link }.map(\.0) == ["[a](b [c](d)", "[e](f)"])
        t = tokens("`a ``b`` `c` ```d ``e``", .markdown)
        #expect(t.filter { $0.1 == .string }.map(\.0) == ["`a ``b`` `", "``e``"])
        // a run of backticks too long to be inline code opens nothing and hides nothing after it
        let long = String(repeating: "`", count: 40)
        t = tokens("x \(long)a\(long) `b` *c*", .markdown)  // (at the start of a line they would open a fence)
        #expect(t.filter { $0.1 == .string }.map(\.0) == ["`b`"] && has(t, "*c*", .emphasis))
        // each line starts afresh
        t = tokens("*a\n*b*\n[c](\n[d](e)", .markdown)
        #expect(has(t, "*b*", .emphasis) && has(t, "[d](e)", .link))
    }
}

// MARK: Markdown

@Suite("Text preview — Markdown model")
struct MarkdownDocumentTests {
    private func text(_ inlines: [MarkdownInline]) -> String { inlines.map(\.text).joined() }

    @Test func headingsParagraphsAndEmphasis() {
        let blocks = MarkdownParser.parse("# Title\n\nSome **bold**, *italic*, `code` and ~~gone~~.\n\n###### Small")
        guard blocks.count == 3, case .heading(let level, let title) = blocks[0], case .paragraph(let inlines) = blocks[1],
            case .heading(let small, _) = blocks[2]
        else {
            Issue.record("unexpected blocks: \(blocks)")
            return
        }
        #expect(level == 1 && small == 6)
        #expect(text(title) == "Title")
        #expect(inlines.first { $0.bold }?.text == "bold")
        #expect(inlines.first { $0.italic }?.text == "italic")
        #expect(inlines.first { $0.code }?.text == "code")
        #expect(inlines.first { $0.strike }?.text == "gone")
    }

    @Test func listsAndTaskLists() {
        let blocks = MarkdownParser.parse("- [ ] Finish design\n- [x] Split view\n- plain\n  - nested\n\n1. one\n2. two")
        guard blocks.count == 2, case .list(let ordered, _, let items) = blocks[0], case .list(let orderedList, let start, let numbered) = blocks[1] else {
            Issue.record("unexpected blocks: \(blocks)")
            return
        }
        #expect(!ordered && items.count == 3)
        #expect(items[0].task == false && items[1].task == true && items[2].task == nil)
        if case .paragraph(let first) = items[0].blocks[0] { #expect(text(first) == "Finish design", "the marker is taken out of the text") }
        #expect(items[2].blocks.count == 2, "the item holds its text and a nested list")
        if case .list(_, _, let nested) = items[2].blocks[1] { #expect(nested.count == 1) } else { Issue.record("no nested list") }
        #expect(orderedList && start == 1 && numbered.count == 2)
    }

    @Test func tables() {
        let blocks = MarkdownParser.parse("| Key | Action |\n| :-- | --: |\n| Space | Quick Look |\n| ⌘F | Find |")
        guard blocks.count == 1, case .table(let table) = blocks[0] else {
            Issue.record("unexpected blocks: \(blocks)")
            return
        }
        #expect(table.header.map(text) == ["Key", "Action"])
        #expect(table.rows.count == 2)
        #expect(table.rows[0].map(text) == ["Space", "Quick Look"])
        #expect(table.alignments == [.left, .right])
        #expect(table.columnCount == 2)
    }

    @Test func codeBlocksQuotesAndRules() {
        let blocks = MarkdownParser.parse("```ts\nconst a = 1\nconst b = 2\n```\n\n> quoted\n> text\n\n---\n\n    indented")
        guard blocks.count == 4 else {
            Issue.record("unexpected blocks: \(blocks)")
            return
        }
        #expect(blocks[0] == .code(language: "ts", text: "const a = 1\nconst b = 2"))
        if case .quote(let inner) = blocks[1], case .paragraph(let p) = inner[0] { #expect(text(p).contains("quoted")) } else { Issue.record("no quote") }
        #expect(blocks[2] == .rule)
        if case .code(let language, let code) = blocks[3] { #expect(language == nil && code == "indented") } else { Issue.record("no indented code") }
    }

    @Test func linksAndImagesAreDataNotActions() {
        let blocks = MarkdownParser.parse("See [the design](https://example.com/design) and ![alt text](https://example.com/tracker.png).")
        guard case .paragraph(let inlines)? = blocks.first else {
            Issue.record("unexpected blocks: \(blocks)")
            return
        }
        #expect(inlines.first { $0.link != nil }?.link == "https://example.com/design")
        let image = inlines.first { $0.image != nil }
        #expect(image?.text == "alt text", "an image is its alt text in the preview")
        #expect(image?.image == "https://example.com/tracker.png")
    }

    @Test func rawHtmlStaysText() {
        let blocks = MarkdownParser.parse("<script>window.__pwned = true</script>\n\nText <b>inline</b> here.")
        #expect(blocks.contains { if case .html(let h) = $0 { h.contains("<script>") } else { false } })
        // nothing was dropped or executed: the words are still in the document
        let all = blocks.map { block -> String in
            switch block {
            case .paragraph(let p): return p.map(\.text).joined()
            case .html(let h): return h
            default: return ""
            }
        }.joined()
        #expect(all.contains("window.__pwned") && all.contains("inline"))
    }

    @Test func emptyAndBrokenInputNeverCrash() {
        #expect(MarkdownParser.parse("").isEmpty)
        _ = MarkdownParser.parse("\u{0}\u{1}[](()](")
        _ = MarkdownParser.parse(String(repeating: "> ", count: 5_000) + "deep")
        _ = MarkdownParser.parse(String(repeating: "- ", count: 2_000) + "deep")
        _ = MarkdownParser.parse(String(repeating: "|a", count: 5_000) + "|\n" + String(repeating: "|-", count: 5_000) + "|")
    }

    @Test func aTableIsDrawnAsATableOnlyWithinItsBudget() {
        // an ordinary table: all of it, and it costs its cells (header included)
        var budget = MarkdownTableBudget()
        #expect(budget.plan(columns: 3, rows: 10) == .grid(rows: 10))
        #expect(budget.cellsLeft == MarkdownTableBudget.maxCellsPerDocument - 33)
        // a header with no rows is still a table
        #expect(budget.plan(columns: 4, rows: 0) == .grid(rows: 0))

        // a long table: its first rows, as many as the table's own budget holds beside the header
        budget = MarkdownTableBudget()
        let fits = MarkdownTableBudget.maxCellsPerTable / 3 - 1
        #expect(budget.plan(columns: 3, rows: 19_000) == .grid(rows: fits))
        #expect(budget.plan(columns: 3, rows: fits) == .grid(rows: fits), "exactly what fits is not cut")
        #expect(budget.plan(columns: MarkdownTableBudget.maxColumns, rows: 1_000) == .grid(rows: MarkdownTableBudget.maxCellsPerTable / MarkdownTableBudget.maxColumns - 1))

        // a table wider than any pane can show is text, and costs nothing
        budget = MarkdownTableBudget()
        #expect(budget.plan(columns: MarkdownTableBudget.maxColumns + 1, rows: 2) == .text)
        #expect(budget.plan(columns: 200, rows: 50) == .text)
        #expect(budget.plan(columns: 0, rows: 5) == .text)
        #expect(budget.cellsLeft == MarkdownTableBudget.maxCellsPerDocument)

        // many tables: the document's budget runs out, the last one that fits is cut to what is left, the rest are text
        budget = MarkdownTableBudget(cells: 100)
        #expect(budget.plan(columns: 5, rows: 9) == .grid(rows: 9))  // 50 cells
        #expect(budget.plan(columns: 5, rows: 20) == .grid(rows: 9))  // the 50 that are left
        #expect(budget.cellsLeft == 0)
        #expect(budget.plan(columns: 5, rows: 3) == .text)
        #expect(budget.plan(columns: 1, rows: 0) == .text, "not even a header fits")
        budget = MarkdownTableBudget(cells: 9)
        #expect(budget.plan(columns: 5, rows: 3) == .text, "a header alone is not a table of three rows")
        #expect(budget.cellsLeft == 9)

        // whatever is asked, the cells granted never pass the budgets
        budget = MarkdownTableBudget()
        var granted = 0
        for (columns, rows) in [(1, 100_000), (24, 100_000), (7, 3), (13, 999), (2, 5_000), (24, 1), (3, 100_000), (5, 100_000), (1, 1), (9, 100_000)] {
            if case .grid(let shown) = budget.plan(columns: columns, rows: rows) {
                #expect(shown <= rows && (shown + 1) * columns <= MarkdownTableBudget.maxCellsPerTable)
                granted += (shown + 1) * columns
            }
        }
        #expect(granted <= MarkdownTableBudget.maxCellsPerDocument && granted + budget.cellsLeft == MarkdownTableBudget.maxCellsPerDocument)
    }

    @Test func onlyWebAndMailLinksAreOffered() {
        #expect(MarkdownLinks.offered("https://example.com/a?b=c") != nil)
        #expect(MarkdownLinks.offered("HTTP://example.com") != nil)
        #expect(MarkdownLinks.offered("mailto:me@example.com") != nil)
        #expect(MarkdownLinks.offered("javascript:alert(1)") == nil)
        #expect(MarkdownLinks.offered("data:text/html,<script>1</script>") == nil)
        #expect(MarkdownLinks.offered("file:///etc/passwd") == nil)
        #expect(MarkdownLinks.offered("./other.md") == nil)
        #expect(MarkdownLinks.offered("#section") == nil)
        #expect(MarkdownLinks.offered("hap://anything") == nil)
        #expect(MarkdownLinks.offered("https://") == nil)
        #expect(MarkdownLinks.offered("") == nil)
        #expect(MarkdownLinks.offered("https://a.b/\nsecond") == nil)
    }
}
