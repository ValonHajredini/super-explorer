import Darwin
import Foundation
import Testing

@testable import SuperExplorerCore

/// S2 — searching inside files: what is text, what a match says, how files are read, and the walk with contents on real files.
@Suite("Search contents")
struct SearchContentsTests {
    // MARK: helpers

    static func scanner(_ query: String) -> ContentScanner { ContentScanner(query: query)! }

    static func scan(_ text: String, _ query: String) -> ContentMatch? { scanner(query).scan(text: text) }

    static func bytes(_ values: [UInt8]) -> [UInt8] { values }

    static func decode(_ values: [UInt8]) -> String? { values.withUnsafeBufferPointer { TextSniffer.decode($0) } }

    /// A fresh folder with files (`String` = text, `Data` = bytes) under a temp root; returns the root.
    static func makeTree(_ files: [String: Any]) throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("se-contents-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (path, content) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let text = content as? String { try text.write(to: url, atomically: false, encoding: .utf8) }
            if let data = content as? Data { try data.write(to: url) }
        }
        return root.fileNormalized
    }

    static func search(_ root: URL, _ query: String, filters: [SearchFilter] = [], contents: ContentSearchOptions? = ContentSearchOptions(), scope: SearchScope = .subfolders)
        async -> SearchEngineTests.Outcome
    {
        await SearchEngineTests.search(root, query, scope: scope) {
            $0.contents = contents
            $0.filters = filters
        }
    }

    // MARK: the text rules

    @Test func findsTheQueryAndSaysWhereAndHowOften() throws {
        let text = "first line\nship Quick Look next week\nand quick look again, QUICK LOOK once more\n"
        let match = try #require(Self.scan(text, "quick look"))
        #expect(match.count == 3 && match.line == 2)
        #expect(match.snippet == "ship Quick Look next week")
    }

    @Test func accentsCaseAndUnicodeFormAreIgnoredLikeInAName() throws {
        #expect(Self.scan("Mein Résumé liegt hier", "resume")?.count == 1)
        #expect(Self.scan("RÉSUMÉ", "résumé")?.count == 1)
        #expect(Self.scan("re\u{0301}sume\u{0301}", "RESUME")?.count == 1, "decomposed text")
        #expect(Self.scan("resume", "Résumé")?.count == 1, "accents on the query only")
        #expect(Self.scan("Straße", "strasse")?.count == 1)
        #expect(Self.scan("Übergröße", "ubergro")?.count == 1)
        #expect(Self.scan("日本語のテキスト", "本語")?.count == 1)
        #expect(Self.scan("naïve", "naive")?.line == 1)
        #expect(Self.scan("nothing here", "resume") == nil)
    }

    @Test func aBlankOrAccentOnlyQueryMatchesNothing() {
        #expect(ContentScanner(query: "   ") == nil)
        #expect(ContentScanner(query: "\u{0301}") == nil, "a lone accent folds to nothing: never 'every file'")
    }

    @Test func linesAreCountedWhateverTheLineEnding() throws {
        #expect(try #require(Self.scan("a\r\nb\r\nneedle\r\n", "needle")).line == 3)
        #expect(try #require(Self.scan("a\nb\nneedle", "needle")).line == 3, "no newline at the end")
        #expect(try #require(Self.scan("needle", "needle")).line == 1)
        #expect(Self.scan("a\n\n\nneedle\n", "needle")?.line == 4)
        // CRLF never leaves a stray "\r" in the snippet
        #expect(Self.scan("hello needle\r\n", "needle")?.snippet == "hello needle")
    }

    @Test func aSnippetIsOneTidyLineCutWithEllipses() throws {
        let long = String(repeating: "lorem ipsum ", count: 20) + "NEEDLE" + String(repeating: " dolor sit", count: 20)
        let snippet = try #require(Self.scan("x\n\(long)\ny", "needle")).snippet
        #expect(snippet.hasPrefix("…") && snippet.hasSuffix("…") && snippet.contains("NEEDLE"))
        #expect(snippet.count <= ContentScanner.before + "needle".count + ContentScanner.after + 2, "\(snippet.count)")
        #expect(!snippet.contains("\n") && !snippet.contains("  "))
        // indentation and tabs collapse; the ends are trimmed; no ellipsis when nothing was cut
        #expect(Self.scan("\t\t   if needle  {\t}  ", "needle")?.snippet == "if needle {" + " }")
        #expect(Self.scan("   needle   ", "needle")?.snippet == "needle")
        // a snippet near the start of a long line has an ellipsis only at its end
        let early = try #require(Self.scan("needle " + String(repeating: "word ", count: 80), "needle")).snippet
        #expect(!early.hasPrefix("…") && early.hasSuffix("…"))
    }

    @Test func aSnippetOfAccentedTextMarksTheOriginalLetters() throws {
        let snippet = try #require(Self.scan("Das ist mein Lebenslauf und mein Résumé für die Bewerbung", "resume")).snippet
        #expect(snippet.contains("Résumé"))
    }

    @Test func aLineOfMegabytesIsLookedAtInPieces() throws {
        let giant = String(repeating: "x", count: 3_000_000) + " needle " + String(repeating: "y", count: 3_000_000)
        let match = try #require(Self.scan(giant, "needle"))
        #expect(match.count == 1 && match.snippet.hasPrefix("…") && match.snippet.count < 200)
        // a long line with accents is cut between characters, never inside one
        let accented = String(repeating: "é", count: 40_000) + " needle"
        #expect(Self.scan(accented, "needle")?.count == 1)
    }

    @Test func textWithAnAccentOnEveryLineIsFoldedLikeANameAndQuickly() throws {
        var cache = ContentScanner.FoldCache()
        for text in ["Résumé für Straße", "re\u{0301}sume\u{0301}", "ÆØÅ æøå Œuvre", "ΣΊΣΥΦΟΣ Σίσυφος", "日本語のテキスト", "İstanbul", "a\r\nb", "😀 emoji 👍🏽", "MiXeD CaSe 123"] {
            #expect(String(decoding: cache.fold(text), as: UTF8.self) == NameFolding.fold(text), Comment(rawValue: text))
        }
        // ~6 MB of French / German prose: every line goes the non-ASCII way. Folding each letter through Foundation read this at
        // ~3 MB/s (2 s and more); remembering the letters of the file reads it at ~80 MB/s on a debug build.
        let line = "Le café de la gare, un résumé naïf — Übergröße im Büro, ça va\n"
        let text = String(repeating: line, count: 100_000) + "the needle\n"
        let started = ContinuousClock.now
        let match = try #require(Self.scan(text, "needle"))
        let took = ContinuousClock.now - started
        #expect(match.line == 100_001 && match.count == 1)
        #expect(Self.scan(text, "resume")?.count == 100_000)
        #expect(took < .seconds(1), "\(took)")
    }

    // MARK: what is text

    @Test func decodesUTF8WithOrWithoutABOM() {
        #expect(Self.decode(Array("héllo wörld".utf8)) == "héllo wörld")
        #expect(Self.decode([0xEF, 0xBB, 0xBF] + Array("bom".utf8)) == "bom")
    }

    @Test func decodesUTF16OnlyWithABOM() {
        func utf16(_ s: String, littleEndian: Bool) -> [UInt8] {
            var out: [UInt8] = littleEndian ? [0xFF, 0xFE] : [0xFE, 0xFF]
            for unit in s.utf16 { out += littleEndian ? [UInt8(unit & 0xFF), UInt8(unit >> 8)] : [UInt8(unit >> 8), UInt8(unit & 0xFF)] }
            return out
        }
        #expect(Self.decode(utf16("Résumé 日本", littleEndian: true)) == "Résumé 日本")
        #expect(Self.decode(utf16("Résumé 日本", littleEndian: false)) == "Résumé 日本")
        // without a BOM the NULs make it binary
        #expect(Self.decode(Array("abc".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })) == nil)
        // and it is found like any text
        let file = utf16("meeting notes: Résumé", littleEndian: true)
        #expect(file.withUnsafeBufferPointer { Self.scanner("resume").scan($0) }?.count == 1)
    }

    @Test func fallsBackToLatin1ForBytesThatAreNotUTF8() {
        #expect(Self.decode([0x63, 0x61, 0x66, 0xE9]) == "café", "é as one Latin-1 byte")
        #expect(Self.decode([0x4D, 0xFC, 0x6C, 0x6C, 0x65, 0x72]) == "Müller")
        let latin = Array("Das Résumé".unicodeScalars.map { UInt8($0.value) })
        #expect(latin.withUnsafeBufferPointer { Self.scanner("resume").scan($0) }?.count == 1)
    }

    @Test func binariesAreNotText() {
        #expect(Self.decode([0x00, 0x01, 0x02]) == nil)
        #expect(Self.decode(Array("text".utf8) + [0x00] + Array("more".utf8)) == nil, "a NUL anywhere in the start")
        #expect(Self.decode(Array("%PDF-1.7\n%âãÏÓ\nstream".utf8)) == nil, "a PDF header")
        #expect(Self.decode([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00]) == nil)
        #expect(Self.decode([0x7F, 0x45, 0x4C, 0x46, 0x02]) == nil)
        #expect(Self.decode([0xCF, 0xFA, 0xED, 0xFE, 0x07]) == nil, "Mach-O")
        #expect(Self.decode(Array("SQLite format 3".utf8)) == nil)
        #expect(Self.decode([0x1F, 0x8B, 0x08]) == nil)
        #expect(Self.decode([UInt8](repeating: 0x07, count: 200)) == nil, "control characters text never carries")
        #expect(Self.decode([]) == nil)
        #expect(Self.decode(Array("a\tb\r\nc\u{1B}[0m".utf8)) != nil, "tabs, line ends and colour escapes are text")
    }

    @Test func knownBinaryExtensionsAreNeverOpened() {
        for ext in ["png", "jpg", "mp4", "mp3", "zip", "pdf", "docx", "xlsx", "ttf", "dylib", "sqlite", "dmg"] { #expect(TextSniffer.isBinaryExtension(ext), Comment(rawValue: ext)) }
        for ext in ["txt", "md", "swift", "json", "svg", "xml", "csv", "html", "log", "rtf", "plist", ""] { #expect(!TextSniffer.isBinaryExtension(ext), Comment(rawValue: ext)) }
    }

    // MARK: the reader

    @Test func readerFindsTextAndSkipsWhatItMust() throws {
        let root = try Self.makeTree([
            "a.txt": "meeting about auth tomorrow", "big.txt": String(repeating: "auth\n", count: 3000), "photo.png": "auth in a png name only",
            "binary.dat": Data([0, 1, 2, 3]), "noext": "auth", "empty.txt": "",
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.txt"), withDestinationURL: root.appendingPathComponent("a.txt"))
        let reader = try #require(ContentReader(query: "auth", options: ContentSearchOptions(maxFileBytes: 10_000, budgetBytes: 1_000_000)))
        func probe(_ name: String) -> ContentMatch? { reader.probe(path: root.appendingPathComponent(name).path, name: name, filters: SearchFilterSet([])) }
        #expect(probe("a.txt")?.count == 1)
        #expect(probe("noext")?.count == 1)
        #expect(probe("photo.png") == nil, "a binary extension is never opened")
        #expect(probe("binary.dat") == nil)
        #expect(probe("empty.txt") == nil)
        #expect(probe("link.txt") == nil, "a symlink is never followed")
        #expect(probe("missing.txt") == nil)
        #expect(probe("big.txt") == nil, "15,000 bytes is over the limit of this reader")
        // a file swapped for a FIFO between the walk's lstat and the read: never opened for good (a FIFO would block the worker until
        // something writes to it), never read
        let fifo = root.appendingPathComponent("pipe.txt").path
        #expect(mkfifo(fifo, 0o600) == 0)
        #expect(probe("pipe.txt") == nil)
        #expect(reader.read(path: fifo, size: 100) == nil)
    }

    @Test func aFileOverTheSizeLimitIsLeftUnreadAndCounted() throws {
        let root = try Self.makeTree(["huge.txt": String(repeating: "auth ", count: 4000), "small.txt": "auth"])
        defer { try? FileManager.default.removeItem(at: root) }
        let reader = try #require(ContentReader(query: "auth", options: ContentSearchOptions(maxFileBytes: 1000, budgetBytes: 1_000_000)))
        let none = SearchFilterSet([])
        #expect(reader.probe(path: root.appendingPathComponent("huge.txt").path, name: "huge.txt", filters: none) == nil)
        #expect(reader.probe(path: root.appendingPathComponent("small.txt").path, name: "small.txt", filters: none)?.count == 1)
        #expect(reader.skipped.tooLarge == 1 && !reader.skipped.limited)
    }

    @Test func theReadingBudgetStopsReadingAndSaysSo() throws {
        let root = try Self.makeTree(["a.txt": String(repeating: "auth ", count: 400), "b.txt": "auth", "c.txt": "auth"])
        defer { try? FileManager.default.removeItem(at: root) }
        let reader = try #require(ContentReader(query: "auth", options: ContentSearchOptions(maxFileBytes: 100_000, budgetBytes: 1500)))
        let none = SearchFilterSet([])
        func probe(_ name: String) -> ContentMatch? { reader.probe(path: root.appendingPathComponent(name).path, name: name, filters: none) }
        #expect(probe("a.txt")?.count == 400, "reads 2,000 bytes: the budget is spent")
        #expect(probe("b.txt") == nil && probe("c.txt") == nil)
        #expect(reader.skipped.limited)
    }

    @Test func theFiltersDecideBeforeAFileIsOpened() throws {
        let root = try Self.makeTree(["a.txt": "auth", "b.swift": "auth"])
        defer { try? FileManager.default.removeItem(at: root) }
        let reader = try #require(ContentReader(query: "auth"))
        let code = SearchFilterSet([.kind(.code)])
        #expect(reader.probe(path: root.appendingPathComponent("a.txt").path, name: "a.txt", filters: code) == nil)
        #expect(reader.probe(path: root.appendingPathComponent("b.swift").path, name: "b.swift", filters: code)?.count == 1)
        let big = SearchFilterSet([.size(.largerThan, amount: 1, unit: .kilobytes)])
        #expect(reader.probe(path: root.appendingPathComponent("b.swift").path, name: "b.swift", filters: big) == nil)
        let old = SearchFilterSet([.modified(.custom(from: Date(timeIntervalSince1970: 0), to: Date(timeIntervalSince1970: 86_400)))])
        #expect(reader.probe(path: root.appendingPathComponent("b.swift").path, name: "b.swift", filters: old) == nil)
    }

    // MARK: the walk

    static func tree() -> [String: Any] { [
        "notes/standup.md": "# Standup\nWe will ship Quick Look next week, after the release.\nAlso: quick look at the bug list.\n",
        "notes/auth-plan.txt": "the auth plan\nrefresh auth tokens daily\nrotate the auth secret\n",
        "src/auth.swift": "struct Auth {}\n",
        "src/main.swift": "print(\"hello\")\n// uses Auth for login\n",
        "src/Résumé.txt": "unrelated",
        "docs/résumé.md": "Mein Lebenslauf (résumé) ist aktuell.\n",
        "docs/binary.bin": Data([0, 159, 146, 150, 0, 1]),
        "docs/photo.png": Data([0x89, 0x50, 0x4E, 0x47, 0, 0, 0, 0]),
        "node_modules/pkg/index.js": "auth auth auth",
        ".hidden/secret.txt": "auth",
        "Tools.app/Contents/Info.plist": "auth",
        "empty/": "",
    ] }

    @Test func aContentSearchFindsFilesByTheirTextAndSaysWhere() async throws {
        let root = try Self.makeTree(Self.tree())
        defer { try? FileManager.default.removeItem(at: root) }
        let result = await Self.search(root, "quick look")
        #expect(result.relative == ["notes/standup.md"])
        let hit = try #require(result.hits.first)
        #expect(hit.note == "We will ship Quick Look next week, after the release." && hit.matchCount == 2 && hit.matchLine == 2)
        #expect(hit.relativeFolder == "notes")
    }

    @Test func namesAndContentsBothCountAndANameMatchStillGetsItsSnippet() async throws {
        let root = try Self.makeTree(Self.tree())
        defer { try? FileManager.default.removeItem(at: root) }
        let names = await Self.search(root, "auth", contents: nil)
        #expect(names.relative == ["notes/auth-plan.txt", "src/auth.swift"])
        #expect(names.hits.allSatisfy { $0.note == nil && $0.matchCount == nil })

        let both = await Self.search(root, "auth")
        // the walk never looks into node_modules, hidden folders or packages; main.swift matches by its text only
        #expect(both.relative == ["notes/auth-plan.txt", "src/auth.swift", "src/main.swift"])
        let plan = try #require(both.hits.first { $0.entry.name == "auth-plan.txt" })
        #expect(plan.matchCount == 3 && plan.matchLine == 1 && plan.note == "the auth plan")
        let main = try #require(both.hits.first { $0.entry.name == "main.swift" })
        #expect(main.note == "// uses Auth for login" && main.matchLine == 2)
        let authSwift = try #require(both.hits.first { $0.entry.name == "auth.swift" })
        #expect(authSwift.matchCount == 1, "struct Auth in its text too")
    }

    @Test func contentsIgnoreAccentsAndCaseLikeNames() async throws {
        let root = try Self.makeTree(Self.tree())
        defer { try? FileManager.default.removeItem(at: root) }
        for query in ["resume", "RÉSUMÉ", "résumé"] {
            let result = await Self.search(root, query)
            #expect(result.relative == ["docs/résumé.md", "src/Résumé.txt"].sorted() || result.relative == ["docs/résumé.md", "src/Résumé.txt"], "\(query): \(result.relative)")
        }
    }

    @Test func binariesAndPackagesAreNeverSearchedInside() async throws {
        let root = try Self.makeTree(Self.tree().merging(["docs/binary-notes.dat": Data([0x61, 0x75, 0x74, 0x68, 0x00, 0x61, 0x75, 0x74, 0x68])]) { $1 })
        defer { try? FileManager.default.removeItem(at: root) }
        let result = await Self.search(root, "auth", contents: ContentSearchOptions())
        #expect(!result.relative.contains { $0.hasPrefix("Tools.app/") || $0.hasPrefix("docs/") || $0.hasPrefix("node_modules/") || $0.hasPrefix(".hidden") })
        // hidden things come in when asked for
        let withHidden = await SearchEngineTests.search(root, "auth") {
            $0.contents = ContentSearchOptions()
            $0.includeHidden = true
        }
        #expect(withHidden.relative.contains(".hidden/secret.txt"))
        #expect(!withHidden.relative.contains { $0.hasPrefix("Tools.app/") }, "still never into a package")
    }

    @Test func linksAreNeverFollowedSoALoopOfFoldersEndsAndAFileIsReadOnce() async throws {
        let root = try Self.makeTree(["a/notes.txt": "the needle is here\n", "a/b/deep.txt": "another needle\n"])
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        // a folder that links back to its own parent, one that links to the root, and a link to a file that holds the text
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("a/b/up").path, withDestinationPath: "..")
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("a/root").path, withDestinationPath: root.path)
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("a/alias.txt").path, withDestinationPath: "notes.txt")
        let result = await Self.search(root, "needle")
        #expect(result.relative == ["a/b/deep.txt", "a/notes.txt"], "each file once, the links' targets never read: \(result.relative)")
        #expect(!result.summary.cancelled && result.summary.foldersScanned == 3, "root, a, a/b — and nothing behind a link: \(result.summary.foldersScanned)")
    }

    @Test func filtersApplyToNameAndContentHitsAndTheCapCountsWhatPasses() async throws {
        var files: [String: Any] = [:]
        for i in 0..<30 { files["notes/note-\(i).txt"] = "auth \(i)" }
        for i in 0..<30 { files["code/file-\(i).swift"] = "auth \(i)" }
        let root = try Self.makeTree(files)
        defer { try? FileManager.default.removeItem(at: root) }
        let all = await Self.search(root, "auth")
        #expect(all.hits.count == 60)
        let code = await Self.search(root, "auth", filters: [.kind(.code)])
        #expect(code.hits.count == 30 && code.hits.allSatisfy { $0.entry.ext == "swift" })
        // 40 results asked for: the cap counts the hits that pass the filter, so all 30 code files fit
        let capped = await SearchEngineTests.search(root, "auth") {
            $0.contents = ContentSearchOptions()
            $0.filters = [.kind(.code)]
            $0.maxResults = 40
        }
        #expect(capped.hits.count == 30 && !capped.summary.truncated)
        let tight = await SearchEngineTests.search(root, "auth") {
            $0.contents = ContentSearchOptions()
            $0.filters = [.kind(.code)]
            $0.maxResults = 10
        }
        #expect(tight.hits.count == 10 && tight.summary.truncated)
        // by-name hits obey the filter too
        let namesOnly = await Self.search(root, "note-1", filters: [.kind(.code)], contents: nil)
        #expect(namesOnly.hits.isEmpty)
    }

    @Test func aFilterWithNoTextStillNeedsTheTextToMatch() async throws {
        let root = try Self.makeTree(["a.txt": "x", "b.png": Data([1])])
        defer { try? FileManager.default.removeItem(at: root) }
        let result = await Self.search(root, "   ", filters: [.kind(.image)])
        #expect(result.hits.isEmpty)
    }

    @Test func theSummaryTellsWhatWasNotRead() async throws {
        let root = try Self.makeTree(["big.txt": String(repeating: "auth ", count: 2000), "small.txt": "auth"])
        defer { try? FileManager.default.removeItem(at: root) }
        let result = await Self.search(root, "auth", contents: ContentSearchOptions(maxFileBytes: 1000, budgetBytes: 1_000_000))
        #expect(result.relative == ["small.txt"])
        #expect(result.summary.contentTooLarge == 1 && !result.summary.contentLimited)
        #expect(SearchLabels.contentsNote(tooLarge: 1, limited: false, options: ContentSearchOptions(maxFileBytes: 8_000_000), locale: Locale(identifier: "en_US")) == "1 file over 8 MB was not searched inside.")
        #expect(SearchLabels.contentsNote(tooLarge: 3, limited: true, options: ContentSearchOptions(maxFileBytes: 8_000_000, budgetBytes: 500_000_000), locale: Locale(identifier: "en_US")) == "3 files over 8 MB were not searched inside. Searching inside files stopped after 500 MB; the rest were matched by name only.")
        #expect(SearchLabels.contentsNote(tooLarge: 0, limited: false) == nil)
    }

    @Test func thisFolderOnlyReadsOnlyItsOwnFiles() async throws {
        let root = try Self.makeTree(["top.txt": "needle", "sub/deep.txt": "needle"])
        defer { try? FileManager.default.removeItem(at: root) }
        let result = await Self.search(root, "needle", scope: .folder)
        #expect(result.relative == ["top.txt"])
    }
}
