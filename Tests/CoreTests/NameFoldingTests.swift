import Foundation
import Testing

@testable import SuperExplorerCore

/// Q2.6 — "resume" finds Résumé.pdf, "ubergr" finds Übergröße.txt, whatever Unicode form macOS stored the name in.
@Suite("Name folding")
struct NameFoldingTests {
    static let resumeNFD = "Résumé.pdf".decomposedStringWithCanonicalMapping
    static let resumeNFC = "Résumé.pdf".precomposedStringWithCanonicalMapping
    static let uber = "Übergröße.txt".precomposedStringWithCanonicalMapping

    @Test func foldIgnoresCaseAccentsAndUnicodeForm() {
        #expect(Array(Self.resumeNFD.utf8) != Array(Self.resumeNFC.utf8))  // the two forms really differ in bytes (String == ignores that)
        #expect(NameFolding.fold(Self.resumeNFD) == "resume.pdf")
        #expect(NameFolding.fold(Self.resumeNFC) == "resume.pdf")
        #expect(NameFolding.fold(Self.uber) == "ubergrosse.txt")
        #expect(NameFolding.fold("Straße") == "strasse")
        #expect(NameFolding.fold("Øre Æble Łódź Đạt") == "ore aeble lodz dat")
        #expect(NameFolding.fold("README.MD") == "readme.md")
        #expect(NameFolding.fold("naïve") == "naive")
    }

    @Test func foldIsIdempotent() {
        for text in [Self.resumeNFD, Self.uber, "Straße", "ΣΊΣΥΦΟΣ", "plain"] {
            #expect(NameFolding.fold(NameFolding.fold(text)) == NameFolding.fold(text))
        }
    }

    @Test func matcherFindsNamesThroughAccentsAndCase() {
        for name in [Self.resumeNFD, Self.resumeNFC] {
            #expect(NameMatcher(query: "resume").matches(name))
            #expect(NameMatcher(query: "RÉSUMÉ").matches(name))
            #expect(NameMatcher(query: "résumé.p").matches(name))
        }
        #expect(NameMatcher(query: "ubergr").matches(Self.uber))
        #expect(NameMatcher(query: "ubergröß").matches(Self.uber))
        #expect(NameMatcher(query: "strasse").matches("Straße.txt"))
        #expect(!NameMatcher(query: "resume").matches("Résumé-less.pdf".replacingOccurrences(of: "sum", with: "xxx")))
        #expect(!NameMatcher(query: "invoice").matches("Résumé.pdf"))
    }

    @Test func matcherOnRawBytesAgreesWithTheStringForm() {
        let names = [Self.resumeNFD, Self.resumeNFC, Self.uber, "Invoice-2026-11.PDF", "auth.service.ts", ".gitignore", "日本語.txt", "a"]
        for query in ["resume", "ubergr", "invoice", "AUTH", ".git", "日本", "zzz", "a"] {
            let matcher = NameMatcher(query: query)
            for name in names {
                let viaBytes = Array(name.utf8).withUnsafeBufferPointer { matcher.matches(utf8: $0) }
                #expect(viaBytes == matcher.matches(name), "\(query) in \(name)")
            }
        }
    }

    @Test func nothingTypedOrOnlyAccentsMatchesNothing() {
        #expect(NameMatcher(query: "").isEmpty)
        #expect(NameMatcher(query: "   ").isEmpty)
        let onlyAccent = NameMatcher(query: "\u{0301}")  // a pasted combining acute: folds to nothing — never "every file"
        #expect(onlyAccent.isEmpty && !onlyAccent.matches("anything"))
        #expect(!NameMatcher(query: "").matches(utf8: Array("x".utf8).withUnsafeBufferPointer { $0 }))
    }

    @Test func leadingAndTrailingBlanksAreIgnored() {
        #expect(NameMatcher(query: "  auth ").matches("auth.service.ts"))
    }

    // MARK: highlight ranges

    private func marked(_ query: String, in text: String) -> [String] {
        NameFolding.matchRanges(of: query, in: text).map { String(text[$0]) }
    }

    @Test func highlightCoversTheLettersAsWritten() {
        #expect(marked("resume", in: Self.resumeNFD) == ["Résumé".decomposedStringWithCanonicalMapping])  // all of "Résumé", accents included
        #expect(marked("resume", in: Self.resumeNFC) == ["Résumé"])
        #expect(marked("ss", in: "Straße") == ["ß"])  // two folded letters, one written one
        #expect(marked("auth", in: "Auth_author.md") == ["Auth", "auth"])
        #expect(marked("zzz", in: "Auth.md").isEmpty)
    }

    @Test func highlightRangesAreAscendingAndNeverOverlap() {
        let ranges = NameFolding.matchRanges(of: "aa", in: "aaaa")
        #expect(ranges.count == 2)
        #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound <= $1.lowerBound })
        #expect(NameFolding.matchRanges(of: "", in: "abc").isEmpty)
        #expect(NameFolding.matchRanges(of: "abc", in: "").isEmpty)
    }
}
